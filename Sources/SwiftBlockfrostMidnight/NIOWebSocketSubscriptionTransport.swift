import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOWebSocket
import NIOSSL

/// A ``GraphQLSubscriptionTransport`` backed by `swift-nio` + `swift-nio-ssl`.
///
/// Each call to ``subscribe(url:projectId:operation:)`` opens a fresh
/// WebSocket connection (we do not multiplex), performs the
/// `graphql-transport-ws` handshake, sends the `subscribe`, and yields each
/// `next` payload as it arrives. Cancelling the returned stream tears the
/// connection down cleanly with a `complete` from the client side.
public final class NIOWebSocketSubscriptionTransport: GraphQLSubscriptionTransport {
    private let eventLoopGroup: EventLoopGroup
    private let ownsEventLoopGroup: Bool

    /// Creates a new transport.
    ///
    /// - Parameter eventLoopGroup: The NIO event loop group to use. When
    ///   `nil` the transport creates and owns a `MultiThreadedEventLoopGroup`
    ///   sized to one thread, which it will gracefully shut down on
    ///   ``shutdown()``.
    public init(eventLoopGroup: EventLoopGroup? = nil) {
        if let eventLoopGroup {
            self.eventLoopGroup = eventLoopGroup
            self.ownsEventLoopGroup = false
        } else {
            self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            self.ownsEventLoopGroup = true
        }
    }

    /// Synchronously shuts down the owned event loop group, if any.
    ///
    /// Safe to call multiple times — calls beyond the first are no-ops on a
    /// non-owned group.
    public func shutdown() throws {
        if ownsEventLoopGroup {
            try eventLoopGroup.syncShutdownGracefully()
        }
    }

    public func subscribe(
        url: URL,
        projectId: String,
        operation: GraphQLOperation
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let session = WebSocketSubscriptionSession(
                eventLoopGroup: eventLoopGroup,
                url: url,
                projectId: projectId,
                operation: operation,
                continuation: continuation
            )
            continuation.onTermination = { _ in
                session.close()
            }
            session.start()
        }
    }
}

/// One subscription run: one connection, one operation, one stream.
///
/// This type owns the `Channel` for its lifetime and feeds data into a stream
/// continuation. It is not reusable.
private final class WebSocketSubscriptionSession: @unchecked Sendable {
    private let eventLoopGroup: EventLoopGroup
    private let url: URL
    private let projectId: String
    private let operation: GraphQLOperation
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let operationId: String
    private let lock = LockingBox()
    private var channel: Channel?
    private var closed = false

    init(
        eventLoopGroup: EventLoopGroup,
        url: URL,
        projectId: String,
        operation: GraphQLOperation,
        continuation: AsyncThrowingStream<Data, Error>.Continuation
    ) {
        self.eventLoopGroup = eventLoopGroup
        self.url = url
        self.projectId = projectId
        self.operation = operation
        self.continuation = continuation
        self.operationId = UUID().uuidString
    }

    func start() {
        guard let host = url.host else {
            finish(throwing: MidnightError.invalidResponse("WebSocket URL has no host: \(url)"))
            return
        }
        let useTLS: Bool
        let port: Int
        switch url.scheme?.lowercased() {
        case "wss":
            useTLS = true
            port = url.port ?? 443
        case "ws":
            useTLS = false
            port = url.port ?? 80
        default:
            finish(throwing: MidnightError.invalidResponse(
                "Unsupported WebSocket scheme: \(url.scheme ?? "nil")"
            ))
            return
        }

        let path: String = {
            let raw = url.path.isEmpty ? "/" : url.path
            if let query = url.query, !query.isEmpty { return "\(raw)?\(query)" }
            return raw
        }()

        let messageHandler = WebSocketMessageHandler(
            projectId: projectId,
            operation: operation,
            operationId: operationId,
            onPayload: { [weak self] data in self?.continuation.yield(data) },
            onComplete: { [weak self] in self?.finish() },
            onError: { [weak self] error in self?.finish(throwing: error) }
        )

        let upgrader = NIOWebSocketClientUpgrader(
            requestKey: Self.randomRequestKey(),
            upgradePipelineHandler: { channel, _ in
                channel.pipeline.addHandler(messageHandler)
            }
        )

        let extraHTTPHeaders = HTTPHeaders([
            ("Sec-WebSocket-Protocol", "graphql-transport-ws")
        ])

        let bootstrap = ClientBootstrap(group: eventLoopGroup)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { channel in
                let upgradeConfig: NIOHTTPClientUpgradeConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { _ in
                        // The upgrade handler removes itself from the pipeline.
                    }
                )

                let configureHTTP = channel.pipeline.addHTTPClientHandlers(
                    leftOverBytesStrategy: .forwardBytes,
                    withClientUpgrade: upgradeConfig
                )

                if useTLS {
                    do {
                        let tlsConfiguration = TLSConfiguration.makeClientConfiguration()
                        let sslContext = try NIOSSLContext(configuration: tlsConfiguration)
                        let tlsHandler = try NIOSSLClientHandler(
                            context: sslContext,
                            serverHostname: host
                        )
                        return channel.pipeline.addHandler(tlsHandler).flatMap {
                            configureHTTP
                        }
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                } else {
                    return configureHTTP
                }
            }

        let connectFuture = bootstrap.connect(host: host, port: port)
        connectFuture.whenSuccess { channel in
            self.lock.withLock { self.channel = channel }
            // Send the HTTP upgrade request. NIOHTTPClientUpgradeHandler
            // observes responses and fires the upgrader on 101 Switching
            // Protocols.
            var head = HTTPRequestHead(
                version: .http1_1,
                method: .GET,
                uri: path
            )
            var headers = HTTPHeaders()
            headers.add(name: "Host", value: "\(host):\(port)")
            for (name, value) in extraHTTPHeaders {
                headers.add(name: name, value: value)
            }
            head.headers = headers
            channel.writeAndFlush(HTTPClientRequestPart.head(head), promise: nil)
            channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)

            channel.closeFuture.whenComplete { _ in
                self.finish()
            }
        }
        connectFuture.whenFailure { error in
            self.finish(throwing: MidnightError.webSocket("Connect failed: \(error)"))
        }
    }

    func close() {
        let channelToClose: Channel? = lock.withLock { () -> Channel? in
            guard !closed else { return nil }
            closed = true
            return channel
        }
        guard let channelToClose else { return }

        // Try to send a `complete` frame so the server tears the operation down cleanly.
        if channelToClose.isActive {
            do {
                let completeData = try GraphQLTransportWSMessage.complete(id: operationId).encode()
                let buffer = channelToClose.allocator.buffer(bytes: completeData)
                let frame = WebSocketFrame(fin: true, opcode: .text, data: buffer)
                channelToClose.writeAndFlush(frame, promise: nil)
            } catch {
                // Best-effort; we're tearing down anyway.
            }
        }
        channelToClose.close(promise: nil)
    }

    private func finish(throwing error: Error? = nil) {
        let shouldFinish: Bool = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldFinish else { return }
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
        let storedChannel: Channel? = lock.withLock { () -> Channel? in self.channel }
        if let storedChannel {
            storedChannel.close(promise: nil)
        }
    }

    private static func randomRequestKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<bytes.count {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return Data(bytes).base64EncodedString()
    }
}

/// Per-connection ChannelHandler. Drives the graphql-transport-ws state
/// machine on top of WebSocket frames.
private final class WebSocketMessageHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let projectId: String
    private let operation: GraphQLOperation
    private let operationId: String
    private let onPayload: @Sendable (Data) -> Void
    private let onComplete: @Sendable () -> Void
    private let onError: @Sendable (Error) -> Void

    private var state: State = .awaitingAck
    private var fragmentBuffer = ByteBuffer()

    private enum State {
        case awaitingAck
        case subscribed
        case finished
    }

    init(
        projectId: String,
        operation: GraphQLOperation,
        operationId: String,
        onPayload: @Sendable @escaping (Data) -> Void,
        onComplete: @Sendable @escaping () -> Void,
        onError: @Sendable @escaping (Error) -> Void
    ) {
        self.projectId = projectId
        self.operation = operation
        self.operationId = operationId
        self.onPayload = onPayload
        self.onComplete = onComplete
        self.onError = onError
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // The upgrade has already happened by the time this handler is in the
        // pipeline (we're added by upgradePipelineHandler). Send connection_init.
        sendConnectionInit(context: context)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if state != .finished {
            state = .finished
            onComplete()
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        guard state != .finished else { return }
        state = .finished
        onError(MidnightError.webSocket(String(describing: error)))
        context.close(promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = self.unwrapInboundIn(data)
        switch frame.opcode {
        case .connectionClose:
            handleClose(context: context, frame: frame)
        case .ping:
            sendPong(context: context, frame: frame)
        case .text, .binary, .continuation:
            handleData(context: context, frame: frame)
        case .pong:
            break  // ignore
        default:
            break
        }
    }

    private func handleClose(context: ChannelHandlerContext, frame: WebSocketFrame) {
        guard state != .finished else { return }
        state = .finished
        var data = frame.unmaskedData
        let closeDataLength = data.readableBytes
        if closeDataLength == 0 {
            onComplete()
        } else if let _ = data.readInteger(as: UInt16.self) {
            let reason = data.readString(length: data.readableBytes) ?? ""
            if reason.isEmpty {
                onComplete()
            } else {
                onError(MidnightError.webSocket("Server closed: \(reason)"))
            }
        } else {
            onComplete()
        }
        context.close(promise: nil)
    }

    private func sendPong(context: ChannelHandlerContext, frame: WebSocketFrame) {
        let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
        context.writeAndFlush(self.wrapOutboundOut(pong), promise: nil)
    }

    private func handleData(context: ChannelHandlerContext, frame: WebSocketFrame) {
        var unmasked = frame.unmaskedData
        if frame.opcode == .continuation {
            fragmentBuffer.writeBuffer(&unmasked)
        } else {
            fragmentBuffer = unmasked
        }
        guard frame.fin else { return }
        let bytes = fragmentBuffer.readableBytesView
        let messageData = Data(bytes)
        fragmentBuffer.clear()
        do {
            let message = try GraphQLTransportWSMessage.decode(messageData)
            handleMessage(context: context, message: message)
        } catch {
            errorCaught(context: context, error: error)
        }
    }

    private func handleMessage(context: ChannelHandlerContext, message: GraphQLTransportWSMessage) {
        switch (state, message) {
        case (.awaitingAck, .connectionAck):
            state = .subscribed
            sendSubscribe(context: context)
        case (.awaitingAck, .ping):
            sendTransportPong(context: context)
        case (.subscribed, .next(let id, let payload)) where id == operationId:
            onPayload(payload)
        case (.subscribed, .complete(let id)) where id == operationId:
            state = .finished
            onComplete()
            context.close(promise: nil)
        case (.subscribed, .error(let id, let errors)) where id == operationId:
            state = .finished
            onError(MidnightError.graphQLErrors(errors: errors, data: nil))
            context.close(promise: nil)
        case (_, .ping):
            sendTransportPong(context: context)
        case (_, .pong):
            break
        default:
            // Stray messages for other operation ids — ignore.
            break
        }
    }

    private func sendConnectionInit(context: ChannelHandlerContext) {
        let payload: [String: GraphQLValue] = ["Project_id": .string(projectId)]
        sendText(context: context, message: .connectionInit(payload: payload))
    }

    private func sendSubscribe(context: ChannelHandlerContext) {
        sendText(context: context, message: .subscribe(id: operationId, payload: operation))
    }

    private func sendTransportPong(context: ChannelHandlerContext) {
        sendText(context: context, message: .pong(payload: nil))
    }

    private func sendText(context: ChannelHandlerContext, message: GraphQLTransportWSMessage) {
        do {
            let data = try message.encode()
            var buffer = context.channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            // Client frames must be masked per RFC 6455.
            let frame = WebSocketFrame(
                fin: true,
                opcode: .text,
                maskKey: WebSocketMaskingKey.random(),
                data: buffer
            )
            context.writeAndFlush(self.wrapOutboundOut(frame), promise: nil)
        } catch {
            errorCaught(context: context, error: error)
        }
    }
}

/// Tiny `NSLock`-backed helper exposing a `withLock { … }` method on every
/// platform we target, including Linux's swift-corelibs-foundation where
/// `NSLock.withLock(_:)` isn't always available.
private final class LockingBox: @unchecked Sendable {
    private let nsLock = NSLock()

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        nsLock.lock()
        defer { nsLock.unlock() }
        return try body()
    }
}

extension WebSocketMaskingKey {
    static func random() -> WebSocketMaskingKey {
        let bytes: [UInt8] = [
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255),
            UInt8.random(in: 0...255)
        ]
        return WebSocketMaskingKey(bytes)!
    }
}
