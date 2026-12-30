import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
@testable import SwiftBlockfrostMidnight

/// A scripted `graphql-transport-ws` server on 127.0.0.1.
final class LoopbackWebSocketServer: Sendable {
    /// What the server does with an upgrade request.
    enum Handshake: Sendable {
        case accept
        case refuse(HTTPResponseStatus)
        case stayUnanswered
    }

    struct Frame: Sendable, Equatable {
        let opcode: WebSocketOpcode
        let isMasked: Bool
        let text: String
    }

    /// One client connection, as the script sees it.
    struct Connection: Sendable {
        let channel: Channel

        @discardableResult
        func send(_ text: String, opcode: WebSocketOpcode = .text, fin: Bool = true) -> EventLoopFuture<Void> {
            channel.writeAndFlush(WebSocketFrame(fin: fin, opcode: opcode, data: ByteBuffer(string: text)))
        }
        func next(_ id: String, _ payload: String) { send(#"{"type":"next","id":"\#(id)","payload":\#(payload)}"#) }
        func complete(_ id: String) { send(#"{"type":"complete","id":"\#(id)"}"#) }
        func close(code: UInt16?, reason: String = "") {
            var data = ByteBuffer()
            if let code { data.writeInteger(code) }
            data.writeString(reason)
            channel.writeAndFlush(WebSocketFrame(fin: true, opcode: .connectionClose, data: data), promise: nil)
        }
    }

    /// Runs once the client has subscribed, with the operation's id.
    typealias Script = @Sendable (Connection, String) -> Void

    private struct State {
        var frames: [Frame] = []
        var upgradeRequests = 0
        var open = 0
        var accepted = 0
    }

    private let state = NIOLockedBox(State())
    private let channel: Channel
    let scheme: String

    var url: URL { URL(string: "\(scheme)://localhost:\(channel.localAddress!.port!)/ws")! }
    var frames: [Frame] { state.with { $0.frames } }
    var upgradeRequests: Int { state.with { $0.upgradeRequests } }
    var acceptedConnections: Int { state.with { $0.accepted } }
    var openConnections: Int { state.with { $0.open } }

    init(
        _ handshake: Handshake = .accept,
        acknowledges: Bool = true,
        tls: NIOSSLContext? = nil,
        script: @escaping Script = { _, _ in }
    ) async throws {
        scheme = tls == nil ? "ws" : "wss"
        let state = state
        channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                state.with { $0.open += 1; $0.accepted += 1 }
                channel.closeFuture.whenComplete { _ in state.with { $0.open -= 1 } }
                return channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    if let tls { try pipeline.addHandler(NIOSSLServerHandler(context: tls)) }
                    guard case .accept = handshake else {
                        // The pipelining handler would stop reading, and so miss the
                        // client's disconnect, while a request is unanswered.
                        try pipeline.configureHTTPServerPipeline(withPipeliningAssistance: false)
                        try pipeline.addHandler(Refuser(handshake: handshake, state: state))
                        return
                    }
                    let upgrader = NIOWebSocketServerUpgrader(
                        maxFrameSize: 1 << 24,
                        shouldUpgrade: { channel, _ in
                            state.with { $0.upgradeRequests += 1 }
                            return channel.eventLoop.makeSucceededFuture(HTTPHeaders())
                        },
                        upgradePipelineHandler: { channel, _ in
                            channel.pipeline.addHandler(
                                Responder(state: state, acknowledges: acknowledges, script: script))
                        }
                    )
                    try pipeline.configureHTTPServerPipeline(
                        withServerUpgrade: (upgraders: [upgrader], completionHandler: { _ in }))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
    }

    deinit { channel.close(promise: nil) }

    /// Waits up to five seconds for `condition`.
    func waits(for condition: @Sendable (LoopbackWebSocketServer) -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if condition(self) { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    private final class Responder: ChannelInboundHandler, Sendable {
        typealias InboundIn = WebSocketFrame
        let state: NIOLockedBox<State>
        let acknowledges: Bool
        let script: Script

        init(state: NIOLockedBox<State>, acknowledges: Bool, script: @escaping Script) {
            self.state = state
            self.acknowledges = acknowledges
            self.script = script
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = unwrapInboundIn(data)
            let text = String(buffer: frame.unmaskedData)
            state.with { $0.frames.append(Frame(opcode: frame.opcode, isMasked: frame.maskKey != nil, text: text)) }
            let connection = Connection(channel: context.channel)
            switch try? GraphQLTransportWSMessage.decode(Data(text.utf8)) {
            case .connectionInit where acknowledges: connection.send(#"{"type":"connection_ack"}"#)
            case .subscribe(let id, _): script(connection, id)
            default: break
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
    }

    private final class Refuser: ChannelInboundHandler, Sendable {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        let handshake: Handshake
        let state: NIOLockedBox<State>

        init(handshake: Handshake, state: NIOLockedBox<State>) {
            self.handshake = handshake
            self.state = state
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard case .end = unwrapInboundIn(data) else { return }
            state.with { $0.upgradeRequests += 1 }
            guard case .refuse(let status) = handshake else { return }
            // The connection stays open, as with a keep-alive server.
            let head = HTTPResponseHead(version: .http1_1, status: status, headers: ["Content-Length": "0"])
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
    }
}

/// A value behind a lock.
final class NIOLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func with<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}
