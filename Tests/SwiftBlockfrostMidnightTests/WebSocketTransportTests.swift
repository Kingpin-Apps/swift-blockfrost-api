import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import NIOWebSocket
import Testing
@testable import SwiftBlockfrostMidnight

@Suite("NIOWebSocketSubscriptionTransport", .timeLimit(.minutes(1)))
struct WebSocketTransportTests {
    private static let operation = GraphQLOperation(query: "subscription { block { height } }")

    private func open(
        _ server: LoopbackWebSocketServer,
        _ transport: NIOWebSocketSubscriptionTransport = .init()
    ) -> AsyncThrowingStream<Data, Error> {
        transport.subscribe(url: server.url, projectId: "midnight_fake", operation: Self.operation)
    }

    /// Reads to the end. Returns the payloads and the error the stream threw.
    private func drain(_ stream: AsyncThrowingStream<Data, Error>) async -> ([String], MidnightError?) {
        var payloads: [String] = []
        do {
            for try await payload in stream { payloads.append(String(decoding: payload, as: UTF8.self)) }
            return (payloads, nil)
        } catch {
            return (payloads, error as? MidnightError ?? .invalidResponse("unexpected \(error)"))
        }
    }

    // MARK: Normal use

    @Test("Delivers payloads in order and finishes on complete, with every frame masked")
    func delivers() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in
            connection.send("hi", opcode: .ping)
            connection.next("someone-else", #"{"data":0}"#)
            for n in 1...3 { connection.next(id, #"{"data":\#(n)}"#) }
            connection.complete(id)
        }
        let (payloads, error) = await drain(open(server))
        #expect(payloads == [#"{"data":1}"#, #"{"data":2}"#, #"{"data":3}"#])
        #expect(error == nil)
        #expect(try await server.waits { $0.openConnections == 0 })
        #expect(server.frames.contains { $0.opcode == .pong && $0.text == "hi" })
        #expect(server.frames.count == 3)
        #expect(!server.frames.contains { !$0.isMasked })
        #expect(server.frames.first?.text.contains("midnight_fake") == true)
    }

    @Test("Reassembles fragments, with a ping in between")
    func fragments() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in
            connection.send(#"{"type":"next","id":"\#(id)","#, fin: false)
            connection.send("", opcode: .ping)
            connection.send(#""payload":{"data":1}}"#, opcode: .continuation)
            connection.complete(id)
        }
        let (payloads, error) = await drain(open(server))
        #expect(payloads == [#"{"data":1}"#])
        #expect(error == nil)
    }

    @Test("The default uses NIO's shared event loop group")
    func sharedGroup() throws {
        #expect(NIOWebSocketSubscriptionTransport().eventLoopGroup === MultiThreadedEventLoopGroup.singleton)
        try NIOWebSocketSubscriptionTransport().shutdown()
    }

    // MARK: TLS

    #if os(macOS) || os(Linux)
    @Test("Completes a subscription over wss", .enabled(if: TestCertificate.isAvailable))
    func overTLS() async throws {
        let certificate = try TestCertificate()
        let server = try await LoopbackWebSocketServer(tls: certificate.serverContext) { connection, id in
            connection.next(id, #"{"data":1}"#)
            connection.complete(id)
        }
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates([certificate.certificate])
        let (payloads, error) = await drain(open(server, .init(tlsConfiguration: configuration)))
        #expect(payloads == [#"{"data":1}"#])
        #expect(error == nil)
    }

    @Test("Throws when the server's certificate is not trusted", .enabled(if: TestCertificate.isAvailable))
    func untrustedCertificate() async throws {
        let server = try await LoopbackWebSocketServer(tls: TestCertificate().serverContext)
        let (_, error) = await drain(open(server))
        guard case .webSocket = error else { return #expect(Bool(false), "got \(String(describing: error))") }
        #expect(server.upgradeRequests == 0)
    }
    #endif

    // MARK: Ends that are not completions

    @Test("A close frame throws, with its code", arguments: [
        (UInt16(1000), ""), (4401, ""), (4401, "Unauthorized"), (nil, ""),
    ] as [(UInt16?, String)])
    func closeFrame(code: UInt16?, reason: String) async throws {
        let server = try await LoopbackWebSocketServer { connection, id in
            connection.next(id, #"{"data":1}"#)
            connection.close(code: code, reason: reason)
        }
        let (payloads, error) = await drain(open(server))
        #expect(payloads.count == 1)
        guard case .webSocket(let message) = error else {
            return #expect(Bool(false), "got \(String(describing: error))")
        }
        let codeText = code.map { String($0) } ?? "none"
        #expect(message.contains("code \(codeText)"))
        #expect(message.hasSuffix(reason.isEmpty ? "." : reason))
    }

    @Test("A dropped connection throws")
    func droppedConnection() async throws {
        let server = try await LoopbackWebSocketServer { connection, _ in connection.channel.close(promise: nil) }
        let (_, error) = await drain(open(server))
        guard case .webSocket = error else { return #expect(Bool(false), "got \(String(describing: error))") }
    }

    @Test("A refused upgrade throws its status while the connection stays open", arguments: [401, 429, 503])
    func refusedUpgrade(status: Int) async throws {
        let server = try await LoopbackWebSocketServer(.refuse(.init(statusCode: status)))
        let (_, error) = await drain(open(server))
        guard case .httpStatus(status, _) = error else {
            return #expect(Bool(false), "got \(String(describing: error))")
        }
        #expect(try await server.waits { $0.openConnections == 0 })
    }

    @Test("A handshake that never finishes throws")
    func handshakeTimeout() async throws {
        for server in [
            try await LoopbackWebSocketServer(.stayUnanswered),
            try await LoopbackWebSocketServer(acknowledges: false),
        ] {
            let (_, error) = await drain(open(server, .init(handshakeTimeout: .milliseconds(200))))
            guard case .webSocket(let message) = error else {
                return #expect(Bool(false), "got \(String(describing: error))")
            }
            #expect(message.contains("in time"))
        }
    }

    @Test("The handshake limit does not end a running subscription")
    func timeoutOnlyCoversHandshake() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in
            connection.channel.eventLoop.scheduleTask(in: .milliseconds(600)) {
                connection.next(id, #"{"data":1}"#)
                connection.complete(id)
            }
        }
        let (payloads, error) = await drain(open(server, .init(handshakeTimeout: .milliseconds(300))))
        #expect(payloads.count == 1)
        #expect(error == nil)
    }

    @Test("A payload that is not an object throws", arguments: ["\"text\"", "1", "true", "null", "[]"])
    func scalarPayload(payload: String) async throws {
        let server = try await LoopbackWebSocketServer { connection, id in connection.next(id, payload) }
        let (payloads, error) = await drain(open(server))
        #expect(payloads.isEmpty)
        guard case .invalidResponse = error else { return #expect(Bool(false), "got \(String(describing: error))") }
    }

    // MARK: Cancelling

    @Test("Cancelling a running subscription sends complete and disconnects")
    func cancelWhileSubscribed() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in connection.next(id, #"{"data":1}"#) }
        let stream = open(server)
        let task = Task { await drain(stream) }
        #expect(try await server.waits { $0.frames.count == 2 })
        task.cancel()
        #expect(await task.value.1 == nil)
        #expect(try await server.waits { $0.openConnections == 0 })
        #expect(server.frames.last?.text.contains("complete") == true)
        #expect(server.frames.last?.isMasked == true)
    }

    @Test("Releasing the stream without cancelling disconnects")
    func releaseWhileSubscribed() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in connection.next(id, #"{"data":1}"#) }
        func readOne() async throws {
            for try await _ in open(server) { break }
        }
        try await readOne()
        #expect(try await server.waits { $0.openConnections == 0 })
        #expect(server.frames.last?.text.contains("complete") == true)
    }

    @Test("Cancelling before the upgrade is answered disconnects", arguments: [true, false])
    func cancelBeforeUpgrade(answersUpgrade: Bool) async throws {
        // Either no answer to the upgrade, or an upgrade without connection_ack.
        let server = answersUpgrade
            ? try await LoopbackWebSocketServer(acknowledges: false)
            : try await LoopbackWebSocketServer(.stayUnanswered)
        let stream = open(server)
        let task = Task { await drain(stream) }
        #expect(try await server.waits { $0.upgradeRequests == 1 })
        task.cancel()
        #expect(await task.value.1 == nil)
        #expect(try await server.waits { $0.openConnections == 0 })
        #expect(!server.frames.contains { $0.text.contains("complete") })
    }

    @Test("Cancelling before the connection opens sends nothing")
    func cancelBeforeConnect() async throws {
        let server = try await LoopbackWebSocketServer()
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        // Hold the client's only event loop, so the connection cannot complete yet.
        let gate = DispatchSemaphore(value: 0)
        group.next().execute { gate.wait() }
        do { _ = open(server, .init(eventLoopGroup: group)) }
        gate.signal()
        #expect(try await server.waits { $0.acceptedConnections == 1 && $0.openConnections == 0 })
        #expect(server.upgradeRequests == 0)
        #expect(server.frames.isEmpty)
        try await group.shutdownGracefully()
    }

    // MARK: Limits

    /// A `next` message of exactly `size` bytes.
    private static func message(_ id: String, size: Int) -> String {
        let empty = #"{"type":"next","id":"\#(id)","payload":{"data":""}}"#
        return empty.replacingOccurrences(
            of: #""data":"""#, with: #""data":"\#(String(repeating: "x", count: size - empty.utf8.count))""#)
    }

    @Test("Accepts a 100 kB frame by default")
    func largeFrame() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in
            connection.send(Self.message(id, size: 100_000))
            connection.complete(id)
        }
        let (payloads, error) = await drain(open(server))
        #expect(payloads.count == 1)
        #expect(error == nil)
    }

    @Test("Accepts a message at the limit and throws one byte over it", arguments: [true, false])
    func sizeLimit(fragmented: Bool) async throws {
        for (size, isAccepted) in [(1000, true), (1001, false)] {
            let server = try await LoopbackWebSocketServer { connection, id in
                let text = Self.message(id, size: size)
                if fragmented {
                    connection.send(String(text.prefix(600)), fin: false)
                    connection.send(String(text.dropFirst(600)), opcode: .continuation)
                } else {
                    connection.send(text)
                }
                connection.complete(id)
            }
            let (payloads, error) = await drain(open(server, .init(maximumMessageSize: 1000)))
            #expect(payloads.count == (isAccepted ? 1 : 0))
            #expect((error == nil) == isAccepted)
            if let error, case .webSocket = error {} else { #expect(isAccepted) }
        }
    }

    private struct Numbered: Decodable { let n: Int }

    @Test("Stops a slow consumer's server, then delivers everything")
    func backPressure() async throws {
        let total = 6000
        let written = NIOLockedBox(0)
        let filler = String(repeating: "x", count: 8000)
        let server = try await LoopbackWebSocketServer { connection, id in
            @Sendable func write(_ n: Int) {
                guard n < total else { return connection.complete(id) }
                connection.send(#"{"type":"next","id":"\#(id)","payload":{"n":\#(n),"filler":"\#(filler)"}}"#)
                    .whenSuccess {
                        written.with { $0 += 1 }
                        write(n + 1)
                    }
            }
            write(0)
        }
        var iterator = open(server).makeAsyncIterator()
        #expect(try await iterator.next() != nil)

        // Wait until the server has made no progress for half a second.
        var last = -1
        while last != written.with({ $0 }) {
            last = written.with { $0 }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        #expect(last < total, "the server was never held back")

        var expected = 1
        while let payload = try await iterator.next() {
            #expect(String(decoding: payload, as: UTF8.self).contains(#""n":\#(expected),"#)
                || String(decoding: payload, as: UTF8.self).hasSuffix(#""n":\#(expected)}"#))
            expected += 1
        }
        #expect(expected == total)
    }

    // MARK: Through Midnight

    @Test("Midnight closes the connection when a result does not decode")
    func undecodableResult() async throws {
        let server = try await LoopbackWebSocketServer { connection, id in connection.next(id, #"{"data":"text"}"#) }
        let url = server.url
        struct Redirected: GraphQLSubscriptionTransport {
            let target: URL
            func subscribe(
                url: URL, projectId: String, operation: GraphQLOperation
            ) -> AsyncThrowingStream<Data, Error> {
                NIOWebSocketSubscriptionTransport().subscribe(
                    url: target, projectId: projectId, operation: operation)
            }
        }
        let midnight = try Midnight(
            network: .preview, projectId: "midnight_fake", subscriptionTransport: Redirected(target: url))
        let stream = midnight.subscribe("subscription { block }", as: Int.self)
        await #expect(throws: DecodingError.self) { for try await _ in stream {} }
        #expect(try await server.waits { $0.openConnections == 0 })
    }
}

#if os(macOS) || os(Linux)
/// A self-signed certificate for `localhost`, made when a test runs.
private struct TestCertificate {
    private static let openssl = ["/usr/bin/openssl", "/opt/homebrew/bin/openssl", "/usr/local/bin/openssl"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    static var isAvailable: Bool { openssl != nil }

    let certificate: NIOSSLCertificate
    let serverContext: NIOSSLContext

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("midnight-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appendingPathComponent("key.pem").path
        let cert = folder.appendingPathComponent("cert.pem").path
        let config = folder.appendingPathComponent("openssl.cnf")
        try """
        [req]
        distinguished_name = name
        x509_extensions = ext
        prompt = no
        [name]
        CN = localhost
        [ext]
        subjectAltName = DNS:localhost
        """.write(to: config, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.openssl!)
        process.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-config", config.path, "-keyout", key, "-out", cert,
        ]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        certificate = try NIOSSLCertificate.fromPEMFile(cert)[0]
        serverContext = try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(certificate)],
            privateKey: .privateKey(NIOSSLPrivateKey(file: key, format: .pem))
        ))
    }
}
#endif
