import Foundation
import Testing
@testable import SwiftBlockfrostMidnight

@Suite("Midnight redirects", .timeLimit(.minutes(1)))
struct MidnightRedirectTests {
    private let key = "dummy-key-for-tests"

    private func send(to url: String) async throws -> Data {
        try await URLSessionGraphQLHTTPTransport().send(
            operation: GraphQLOperation(query: "{ block { height } }"), to: #require(URL(string: url)), projectId: key)
    }

    @Test("The project ID does not follow a redirect to another server", arguments: ["301 Moved", "302 Found", "307 Temporary Redirect", "308 Permanent Redirect"])
    func crossOrigin(status: String) async throws {
        let other = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        let target = other.url
        let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response(status, headers: ["Location: \(target)/stolen"]) }
        await #expect(throws: MidnightError.self) { try await send(to: server.url) }
        #expect(server.requests.first?.contains(key) == true)
        #expect(other.requests.isEmpty)
    }

    @Test("A redirect on the same server is followed")
    func sameOrigin() async throws {
        let server = try LoopbackHTTPServer { request in
            request.contains("/moved")
                ? LoopbackHTTPServer.response(body: #"{"data":1}"#)
                : LoopbackHTTPServer.response("307 Temporary Redirect", headers: ["Location: /moved"])
        }
        #expect(try await send(to: server.url) == Data(#"{"data":1}"#.utf8))
        #expect(server.requests.count == 2)
    }
}
