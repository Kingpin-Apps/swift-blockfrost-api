import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket

/// A ``GraphQLSubscriptionTransport`` backed by `swift-nio` + `swift-nio-ssl`.
///
/// Each call to ``subscribe(url:projectId:operation:)`` opens a fresh
/// WebSocket connection (we do not multiplex), performs the
/// `graphql-transport-ws` handshake, sends the `subscribe`, and yields each
/// `next` payload as it arrives.
///
/// The stream finishes normally only when the server sends `complete`. A refused
/// upgrade throws ``MidnightError/httpStatus(code:body:)``. A lost connection, a
/// close frame from the server, a handshake that takes too long or a message over
/// the size limit throws ``MidnightError/webSocket(_:)``.
///
/// Cancelling the task that reads the stream, or releasing the stream, closes the
/// connection, with a `complete` first if the operation had started.
///
/// When the consumer is slower than the server, the transport stops reading from
/// the connection after 256 unread payloads or 1 MiB of them, and goes on as they
/// are read. It does not answer pings while it is stopped, so a server may close
/// the connection of a consumer that pauses for long.
public final class NIOWebSocketSubscriptionTransport: GraphQLSubscriptionTransport {
    let eventLoopGroup: EventLoopGroup
    private let maximumMessageSize: Int
    private let handshakeTimeout: TimeAmount
    private let tlsConfiguration: TLSConfiguration

    /// Creates a new transport.
    ///
    /// - Parameters:
    ///   - eventLoopGroup: The NIO event loop group to use. `nil` uses NIO's
    ///     shared group, which lives as long as the process. A group you pass in
    ///     stays yours to shut down.
    ///   - maximumMessageSize: The largest message to accept, in bytes, whether it
    ///     arrives in one frame or several. A larger one ends the stream with an
    ///     error. Defaults to 16 MiB.
    ///   - handshakeTimeout: How long the server may take, once connected, to
    ///     finish TLS, the WebSocket upgrade and `connection_ack`. Defaults to 30
    ///     seconds.
    public convenience init(
        eventLoopGroup: EventLoopGroup? = nil,
        maximumMessageSize: Int = 16 * 1024 * 1024,
        handshakeTimeout: TimeAmount = .seconds(30)
    ) {
        self.init(
            eventLoopGroup: eventLoopGroup,
            maximumMessageSize: maximumMessageSize,
            handshakeTimeout: handshakeTimeout,
            tlsConfiguration: .makeClientConfiguration()
        )
    }

    /// Lets tests trust their own certificate.
    init(
        eventLoopGroup: EventLoopGroup? = nil,
        maximumMessageSize: Int = 16 * 1024 * 1024,
        handshakeTimeout: TimeAmount = .seconds(30),
        tlsConfiguration: TLSConfiguration
    ) {
        self.eventLoopGroup = eventLoopGroup ?? MultiThreadedEventLoopGroup.singleton
        // NIO's frame decoder takes at most UInt32.max and needs room for a frame.
        self.maximumMessageSize = min(max(maximumMessageSize, 1), Int(Int32.max))
        self.handshakeTimeout = handshakeTimeout
        self.tlsConfiguration = tlsConfiguration
    }

    /// Does nothing. The transport no longer owns an event loop group, so there is
    /// nothing to shut down. It is kept so existing callers still compile.
    public func shutdown() throws {}

    public func subscribe(
        url: URL,
        projectId: String,
        operation: GraphQLOperation
    ) -> AsyncThrowingStream<Data, Error> {
        let session = SubscriptionSession(
            url: url,
            projectId: projectId,
            operation: operation,
            maximumMessageSize: maximumMessageSize,
            handshakeTimeout: handshakeTimeout
        )
        session.start(on: eventLoopGroup, tlsConfiguration: tlsConfiguration)
        let consumer = SubscriptionConsumer(session: session)
        return AsyncThrowingStream { try await consumer.next() }
    }
}

/// The stream's hold on a subscription. When the stream is released, so is this,
/// which ends the subscription.
private final class SubscriptionConsumer: Sendable {
    private let session: SubscriptionSession

    init(session: SubscriptionSession) { self.session = session }
    deinit { session.cancel() }

    func next() async throws -> Data? { try await session.payloads.next() }
}

/// One subscription run: one connection, one operation, one stream.
///
/// The protocol state lives in the channel handlers, on the event loop. The
/// session only connects them, the consumer and the channel.
private final class SubscriptionSession: Sendable {
    let payloads = PayloadQueue()

    private let url: URL
    private let projectId: String
    private let operation: GraphQLOperation
    private let maximumMessageSize: Int
    private let handshakeTimeout: TimeAmount

    init(
        url: URL,
        projectId: String,
        operation: GraphQLOperation,
        maximumMessageSize: Int,
        handshakeTimeout: TimeAmount
    ) {
        self.url = url
        self.projectId = projectId
        self.operation = operation
        self.maximumMessageSize = maximumMessageSize
        self.handshakeTimeout = handshakeTimeout
    }

    /// Ends the subscription because nobody reads it any more.
    func cancel() { payloads.cancel() }

    func start(on group: EventLoopGroup, tlsConfiguration: TLSConfiguration) {
        guard let host = url.host, !host.isEmpty else {
            return payloads.finish(throwing: MidnightError.invalidResponse("WebSocket URL has no host: \(url)"))
        }
        let useTLS: Bool
        switch url.scheme?.lowercased() {
        case "wss": useTLS = true
        case "ws": useTLS = false
        default:
            return payloads.finish(throwing: MidnightError.invalidResponse(
                "Unsupported WebSocket scheme: \(url.scheme ?? "nil")"
            ))
        }
        let port = url.port ?? (useTLS ? 443 : 80)

        ClientBootstrap(group: group)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try self.configure(channel, host: host, tls: useTLS ? tlsConfiguration : nil)
                }
            }
            .connect(host: host, port: port)
            .whenComplete { result in
                switch result {
                case .success(let channel): self.connected(channel, host: host, port: port)
                case .failure(let error):
                    self.payloads.finish(throwing: MidnightError.webSocket("Connect failed: \(error)"))
                }
            }
    }

    /// Builds the pipeline. TLS goes in first, next to the socket.
    private func configure(_ channel: Channel, host: String, tls: TLSConfiguration?) throws {
        let pipeline = channel.pipeline.syncOperations
        if let tls {
            try pipeline.addHandler(
                NIOSSLClientHandler(context: NIOSSLContext(configuration: tls), serverHostname: host)
            )
        }

        let payloads = payloads
        let upgradeFailure = UpgradeFailureHandler(payloads: payloads)
        let messages = SubscriptionHandler(
            projectId: projectId,
            operation: operation,
            maximumMessageSize: maximumMessageSize,
            payloads: payloads
        )
        let boundFailure = NIOLoopBound(upgradeFailure, eventLoop: channel.eventLoop)
        let boundMessages = NIOLoopBound(messages, eventLoop: channel.eventLoop)
        let upgrader = NIOWebSocketClientUpgrader(
            requestKey: Self.randomRequestKey(),
            maxFrameSize: maximumMessageSize,
            // NIO's own error handler would close the connection before the
            // error reached the stream.
            automaticErrorHandling: false,
            upgradePipelineHandler: { channel, _ in
                do {
                    try channel.pipeline.syncOperations.addHandler(boundMessages.value)
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
                return channel.pipeline.syncOperations.removeHandler(boundFailure.value)
            }
        )
        try pipeline.addHTTPClientHandlers(
            leftOverBytesStrategy: .forwardBytes,
            withClientUpgrade: (upgraders: [upgrader], completionHandler: { _ in })
        )
        try pipeline.addHandler(upgradeFailure)
    }

    /// Asks for the upgrade, unless the consumer has gone in the meantime.
    private func connected(_ channel: Channel, host: String, port: Int) {
        guard payloads.attach(channel) else {
            channel.close(promise: nil)
            return
        }

        let payloads = payloads
        let deadline = channel.eventLoop.scheduleTask(in: handshakeTimeout) {
            guard !payloads.isAcknowledged else { return }
            payloads.finish(throwing: MidnightError.webSocket("The server did not finish the handshake in time."))
        }
        channel.closeFuture.whenComplete { _ in
            deadline.cancel()
            // Only `complete` ends a subscription normally. This does nothing if
            // the stream has ended already.
            payloads.finish(throwing: MidnightError.webSocket(
                "The connection closed before the subscription completed."
            ))
        }

        var head = HTTPRequestHead(version: .http1_1, method: .GET, uri: requestTarget)
        head.headers.add(name: "Host", value: "\(host):\(port)")
        head.headers.add(name: "Sec-WebSocket-Protocol", value: "graphql-transport-ws")
        channel.write(HTTPClientRequestPart.head(head), promise: nil)
        channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
    }

    private var requestTarget: String {
        let path = url.path.isEmpty ? "/" : url.path
        guard let query = url.query, !query.isEmpty else { return path }
        return "\(path)?\(query)"
    }

    private static func randomRequestKey() -> String {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
    }
}

/// Reports a server that answers the upgrade request with anything but an upgrade.
/// It leaves the pipeline once the upgrade is done.
private final class UpgradeFailureHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart

    private let payloads: PayloadQueue

    init(payloads: PayloadQueue) { self.payloads = payloads }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .head(let head) = unwrapInboundIn(data) else { return }
        payloads.finish(throwing: MidnightError.httpStatus(code: Int(head.status.code), body: Data()))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        payloads.finish(throwing: MidnightError.webSocket(String(describing: error)))
    }
}

/// What ``PayloadQueue`` asks of ``SubscriptionHandler``, sent down the pipeline.
private enum SubscriptionRequest: Sendable {
    /// Tell the server the operation is over, if it had started.
    case end
    /// Read from the connection again.
    case resumeReading
}

/// Drives the `graphql-transport-ws` state machine on top of WebSocket frames.
private final class SubscriptionHandler: ChannelDuplexHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private enum State {
        case awaitingAck
        case subscribed
        case finished
    }

    private let projectId: String
    private let operation: GraphQLOperation
    private let operationId = UUID().uuidString
    private let maximumMessageSize: Int
    private let payloads: PayloadQueue

    private var state: State = .awaitingAck
    /// The message received so far, while its last fragment is still to come.
    private var fragments: ByteBuffer?
    private var isPaused = false
    private var readIsPending = false

    init(projectId: String, operation: GraphQLOperation, maximumMessageSize: Int, payloads: PayloadQueue) {
        self.projectId = projectId
        self.operation = operation
        self.maximumMessageSize = maximumMessageSize
        self.payloads = payloads
    }

    // MARK: Channel events

    func handlerAdded(context: ChannelHandlerContext) {
        // This handler is added once the upgrade is done.
        send(.connectionInit(payload: ["Project_id": .string(projectId)]), context: context)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fail(error as? MidnightError ?? .webSocket(String(describing: error)))
    }

    func read(context: ChannelHandlerContext) {
        if isPaused {
            readIsPending = true
        } else {
            context.read()
        }
    }

    func triggerUserOutboundEvent(context: ChannelHandlerContext, event: Any, promise: EventLoopPromise<Void>?) {
        switch event as? SubscriptionRequest {
        case .end:
            if state == .subscribed {
                send(.complete(id: operationId), context: context)
            }
            state = .finished
            promise?.succeed(())
        case .resumeReading:
            isPaused = false
            if readIsPending {
                readIsPending = false
                context.read()
            }
            promise?.succeed(())
        case nil:
            context.triggerUserOutboundEvent(event, promise: promise)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard state != .finished else { return }
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .connectionClose:
            receiveClose(frame)
        case .ping:
            send(.pong, frame.unmaskedData, context: context)
        case .text, .binary, .continuation:
            receiveData(frame, context: context)
        default:
            break
        }
    }

    // MARK: Receiving

    private func receiveClose(_ frame: WebSocketFrame) {
        var data = frame.unmaskedData
        let code = data.readInteger(as: UInt16.self).map(String.init) ?? "none"
        let reason = data.readString(length: data.readableBytes) ?? ""
        fail(.webSocket("The server closed the connection (code \(code))\(reason.isEmpty ? "." : ": \(reason)")"))
    }

    private func receiveData(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        guard (frame.opcode == .continuation) == (fragments != nil) else {
            return fail(.webSocket("The server sent message fragments out of order."))
        }
        var data = frame.unmaskedData
        var message = fragments ?? ByteBuffer()
        fragments = nil
        guard data.readableBytes <= maximumMessageSize - message.readableBytes else {
            return fail(.webSocket("The server sent a message over \(maximumMessageSize) bytes."))
        }
        message.writeBuffer(&data)
        guard frame.fin else {
            fragments = message
            return
        }
        do {
            receive(try GraphQLTransportWSMessage.decode(Data(message.readableBytesView)), context: context)
        } catch {
            errorCaught(context: context, error: error)
        }
    }

    private func receive(_ message: GraphQLTransportWSMessage, context: ChannelHandlerContext) {
        switch (state, message) {
        case (_, .ping):
            send(.pong(payload: nil), context: context)
        case (.awaitingAck, .connectionAck):
            state = .subscribed
            payloads.acknowledge()
            send(.subscribe(id: operationId, payload: operation), context: context)
        case (.subscribed, .next(let id, let payload)) where id == operationId:
            isPaused = !payloads.append(payload)
        case (.subscribed, .complete(let id)) where id == operationId:
            state = .finished
            payloads.finish()
        case (.subscribed, .error(let id, let errors)) where id == operationId:
            fail(.graphQLErrors(errors: errors, data: nil))
        default:
            // Pongs, and stray messages for other operation ids.
            break
        }
    }

    private func fail(_ error: MidnightError) {
        guard state != .finished else { return }
        state = .finished
        payloads.finish(throwing: error)
    }

    // MARK: Sending

    private func send(_ message: GraphQLTransportWSMessage, context: ChannelHandlerContext) {
        do {
            send(.text, ByteBuffer(bytes: try message.encode()), context: context)
        } catch {
            errorCaught(context: context, error: error)
        }
    }

    /// Every frame goes out through here. RFC 6455 requires a client to mask them all.
    private func send(_ opcode: WebSocketOpcode, _ data: ByteBuffer, context: ChannelHandlerContext) {
        let frame = WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: data)
        context.writeAndFlush(wrapOutboundOut(frame), promise: nil)
    }
}

/// The payloads the consumer has not read yet, and how the subscription ended.
///
/// It links the event loop, which appends, with the consumer's task, which reads.
/// `@unchecked Sendable`: `lock` guards every stored property.
private final class PayloadQueue: @unchecked Sendable {
    private static let maximumCount = 256
    private static let maximumBytes = 1024 * 1024

    private enum End {
        case completed
        case failed(Error)
    }

    private let lock = NSLock()
    private var payloads = CircularBuffer<Data>()
    private var byteCount = 0
    private var waiters: [CheckedContinuation<Data?, Error>] = []
    private var end: End?
    private var isPaused = false
    private var acknowledged = false
    private var channel: Channel?

    // MARK: Event loop side

    /// Remembers the connection. Returns `false` if the subscription is over already.
    func attach(_ channel: Channel) -> Bool {
        locked {
            guard end == nil else { return false }
            self.channel = channel
            return true
        }
    }

    /// Whether the server has accepted the connection.
    var isAcknowledged: Bool { locked { acknowledged } }

    func acknowledge() { locked { acknowledged = true } }

    /// Hands over a payload. Returns `false` when the event loop should stop reading.
    func append(_ payload: Data) -> Bool {
        let (waiter, mayContinue) = locked { () -> (CheckedContinuation<Data?, Error>?, Bool) in
            guard end == nil else { return (nil, true) }
            if !waiters.isEmpty { return (waiters.removeFirst(), true) }
            payloads.append(payload)
            byteCount += payload.count
            if payloads.count >= Self.maximumCount || byteCount >= Self.maximumBytes { isPaused = true }
            return (nil, !isPaused)
        }
        waiter?.resume(returning: payload)
        return mayContinue
    }

    /// Ends the subscription, unless it has ended already, and closes the
    /// connection. The consumer still gets the payloads that arrived before.
    func finish(throwing error: Error? = nil) {
        end(error.map(End.failed) ?? .completed, discardingPayloads: false)
    }

    // MARK: Consumer side

    /// The next payload, or `nil` at the end.
    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let (result, resume) = locked { () -> (Result<Data?, Error>?, Channel?) in
                    if let payload = payloads.popFirst() {
                        byteCount -= payload.count
                        guard isPaused, end == nil,
                              payloads.count <= Self.maximumCount / 2, byteCount <= Self.maximumBytes / 2
                        else { return (.success(payload), nil) }
                        isPaused = false
                        return (.success(payload), channel)
                    }
                    switch end {
                    case .failed(let error):
                        end = .completed  // Report the error once.
                        return (.failure(error), nil)
                    case .completed:
                        return (.success(nil), nil)
                    case nil:
                        waiters.append(continuation)
                        return (nil, nil)
                    }
                }
                resume?.triggerUserOutboundEvent(SubscriptionRequest.resumeReading, promise: nil)
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            cancel()
        }
    }

    /// Ends the subscription because the consumer is gone.
    func cancel() { end(.completed, discardingPayloads: true) }

    // MARK: -

    private func end(_ newEnd: End, discardingPayloads: Bool) {
        let (waiting, channel) = locked { () -> ([CheckedContinuation<Data?, Error>], Channel?) in
            if discardingPayloads {
                payloads.removeAll()
                byteCount = 0
            }
            guard end == nil else { return ([], nil) }
            defer {
                waiters = []
                self.channel = nil
            }
            // The first waiter gets the error, if there is one.
            end = waiters.isEmpty ? newEnd : .completed
            return (waiters, self.channel)
        }
        if let first = waiting.first {
            switch newEnd {
            case .completed: first.resume(returning: nil)
            case .failed(let error): first.resume(throwing: error)
            }
            for waiter in waiting.dropFirst() { waiter.resume(returning: nil) }
        }
        if let channel {
            channel.triggerUserOutboundEvent(SubscriptionRequest.end, promise: nil)
            channel.close(promise: nil)
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

extension WebSocketMaskingKey {
    static func random() -> WebSocketMaskingKey {
        WebSocketMaskingKey((0..<4).map { _ in UInt8.random(in: .min ... .max) })!
    }
}
