import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import SwiftBlockfrostAPI

@Suite("Untrusted servers and values", .timeLimit(.minutes(1)))
struct GuardedTransportTests {
    private static let key = "dummy-key-for-tests"

    /// Calls the default client, the way an app would. `value` goes into the path if the API has one.
    private func call(_ url: String, value: String = "abc") async throws {
        let api = try Blockfrost(network: .preview, projectId: Self.key, basePath: url)
        _ = try await api.client.getTxsHash(path: .init(hash: value))
    }

    // MARK: Redirects

    @Test("A redirect to another server is not followed", arguments: ["301 Moved", "302 Found", "307 Temporary Redirect", "308 Permanent Redirect"])
    func crossOriginRedirect(status: String) async throws {
        let other = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        let target = other.url
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(status, headers: ["Location: \(target)/stolen"])
        }
        try? await call(server.url)
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.contains(Self.key) == true)
        #expect(other.requests.isEmpty)
    }

    @Test("A redirect on the same server is followed")
    func sameOriginRedirect() async throws {
        let server = try LoopbackHTTPServer { request in
            request.contains("/moved")
                ? LoopbackHTTPServer.response()
                : LoopbackHTTPServer.response("307 Temporary Redirect", headers: ["Location: /moved"])
        }
        try? await call(server.url)
        #expect(server.requests.count == 2)
        #expect(server.requests.last?.contains("/moved") == true)
    }

    @Test("Answers are not cached")
    func noCache() async throws {
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(headers: ["Content-Type: application/json", "Cache-Control: max-age=600"])
        }
        try? await call(server.url)
        try? await call(server.url)
        #expect(server.requests.count == 2)
    }

    // MARK: Content-Type

    @Test("A repeated Content-Type parameter does not stop the process", arguments: [
        "application/json; charset=utf-8; Charset=utf-8",
        "application/json;charset=a;CHARSET=b;charset=c",
        "application/json; =Charset=utf-8; charset=utf-8",
    ])
    func repeatedParameter(contentType: String) async throws {
        let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response(headers: ["Content-Type: \(contentType)"]) }
        // The empty object may not decode as this operation's answer. Coming back at all is the point.
        try? await call(server.url)
        #expect(server.requests.count == 1)
    }

    @Test("Only repeated parameters are removed")
    func cleaning() {
        let clean = GuardedTransport.removingRepeatedParameters
        #expect(clean("application/json;charset=utf-8;Charset=x") == "application/json;charset=utf-8")
        #expect(clean("application/json; charset=utf-8; Charset=x; v=1") == "application/json; charset=utf-8; v=1")
        for unchanged in [
            "application/json;charset=utf-8", "application/json; charset=utf-8", "application/json ;v=1;  Charset=UTF-8;",
            "application/json", "",
        ] {
            #expect(clean(unchanged) == unchanged)
        }
    }

    // MARK: Paths

    @Test("A path with a dot segment is refused before it is sent", arguments: [
        "/a/./b", "/a/../b", "/a/..", "/.", "/a/%2e%2E/b", "/a/.%2e?x=1",
    ])
    func dotSegments(path: String) async throws {
        let transport = GuardedTransport(wrapping: FixedAnswer(body: "{}"))
        await #expect(throws: GuardedTransport.Failure.unsafePath(path)) {
            _ = try await transport.send(
                HTTPRequest(method: .get, scheme: nil, authority: nil, path: path), body: nil,
                baseURL: URL(string: "http://127.0.0.1")!, operationID: "x")
        }
    }

    @Test("Other dots in a path are fine", arguments: ["/a/b.c", "/a/...", "/a/.b", "/a?q=../b", "/a/%252e", "/"])
    func otherDots(path: String) { #expect(!GuardedTransport.hasDotSegment(path)) }

    @Test("The client sends nothing for a path value of '.' or '..'", arguments: [".", ".."])
    func dotValue(value: String) async throws {
        let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        await #expect(throws: ClientError.self) { try await call(server.url, value: value) }
        #expect(server.requests.isEmpty)
    }

    // MARK: Nesting

    private func body(answering json: String, contentType: String? = "application/json") async throws -> String {
        let transport = GuardedTransport(wrapping: FixedAnswer(body: json, contentType: contentType))
        let (_, body) = try await transport.send(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/"), body: nil,
            baseURL: URL(string: "http://127.0.0.1")!, operationID: "x")
        return try await String(collecting: try #require(body), upTo: 1 << 20)
    }

    private static func nested(_ depth: Int, _ open: String = "[", _ close: String = "]") -> String {
        String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth)
    }

    @Test("JSON nested past the limit throws, whatever the chunks", arguments: [("[", "]"), (#"{"a":"#, "}")])
    func nesting(open: String, close: String) async throws {
        let limit = GuardedTransport.maximumJSONDepth
        #expect(try await body(answering: Self.nested(limit, open, close)) == Self.nested(limit, open, close))
        for contentType in ["application/json", "Application/JSON;charset=utf-8", nil] {
            await #expect(throws: GuardedTransport.Failure.jsonNestedTooDeeply(limit: limit)) {
                try await body(answering: Self.nested(limit + 1, open, close), contentType: contentType)
            }
        }
    }

    @Test("Brackets in strings, siblings and other content types do not count")
    func notNesting() async throws {
        let text = String(repeating: "[", count: 500)
        for json in [#"["\#(text)"]"#, #"["\\\"\#(text)"]"#, "[" + String(repeating: "[],", count: 500) + "1]"] {
            #expect(try await body(answering: json) == json)
        }
        #expect(try await body(answering: text, contentType: "application/cbor") == text)
    }

    @Test("A deeply nested answer makes the call throw", arguments: [200, 300, 500, 5000])
    func nestedAnswer(depth: Int) async throws {
        for (open, close) in [("[", "]"), (#"{"a":"#, "}")] {
            let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response(body: Self.nested(depth, open, close)) }
            await #expect(throws: (any Error).self) { try await call(server.url) }
            #expect(server.requests.count == 1)
        }
    }

    /// A task's thread has a stack of about 512 KiB on Apple systems.
    @Test("The deepest accepted JSON decodes on a task's thread")
    func deepestAccepted() async throws {
        try await Task.detached {
            let limit = GuardedTransport.maximumJSONDepth
            _ = try JSONDecoder().decode(OpenAPIValueContainer.self, from: Data(Self.nested(limit).utf8))
            _ = try JSONDecoder().decode(OpenAPIValueContainer.self, from: Data(Self.nested(limit, #"{"a":"#, "}").utf8))
        }.value
    }

    // MARK: LedgerJSON

    @Test("LedgerJSON throws past its nesting limit", arguments: [("[", "]"), (#"{"a":"#, "}")])
    func ledgerNesting(open: String, close: String) async throws {
        try await Task.detached {
            let limit = LedgerJSON.maximumDepth
            _ = try JSONDecoder().decode(LedgerJSON.self, from: Data(Self.nested(limit, open, close).utf8))
            for depth in [limit + 1, 200, 300, 400, 500] {
                #expect(throws: DecodingError.self) {
                    try JSONDecoder().decode(LedgerJSON.self, from: Data(Self.nested(depth, open, close).utf8))
                }
            }
        }.value
    }

    @Test("An integer LedgerJSON can hold stays exact", arguments: [
        "0", "-1", "9223372036854775809", "18446744073709551615", "-18446744073709551616",
        "99999999999999999999999999999999999999",
        "340282366920938463463374607431768211455", "-340282366920938463463374607431768211455",
    ])
    func exactInteger(text: String) throws {
        let value = try JSONDecoder().decode(LedgerJSON.self, from: Data(#"{"int":\#(text)}"#.utf8))
        guard case .number(let number)? = value["int"] else { return #expect(Bool(false), "\(value)") }
        #expect("\(number)" == text)
        #expect(String(decoding: try JSONEncoder().encode(value), as: UTF8.self) == #"{"int":\#(text)}"#)
    }

    @Test("A longer integer is marked inexact and is not written back", arguments: [
        "340282366920938463463374607431768211456", "-340282366920938463463374607431768211456",
        "340282366920938463463374607431768211461",
        "57896044618658097711785492504343953926634992332820282019728792003956564819967",
        "1" + String(repeating: "7", count: 200), "1" + String(repeating: "7", count: 5000),
    ])
    func inexactInteger(text: String) throws {
        let value = try JSONDecoder().decode(LedgerJSON.self, from: Data(#"[{"int":\#(text)},{"int":1}]"#.utf8))
        guard case .array(let items) = value, case .inexactNumber(let number)? = items[0]["int"] else {
            return #expect(Bool(false), "\(value)")
        }
        #expect(abs(number) >= 3.4e38)
        #expect(items[1]["int"] == .number(1))
        #expect(throws: EncodingError.self) { try JSONEncoder().encode(value) }
    }
}

/// Answers every request with the same body, in chunks of seven bytes.
private struct FixedAnswer: ClientTransport {
    let body: String
    var contentType: String? = "application/json"

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = contentType
        let bytes = Array(self.body.utf8)
        let chunks = AsyncStream<ArraySlice<UInt8>> { stream in
            for start in stride(from: 0, to: bytes.count, by: 7) {
                stream.yield(bytes[start..<min(start + 7, bytes.count)])
            }
            stream.finish()
        }
        return (response, HTTPBody(chunks, length: .known(Int64(bytes.count))))
    }
}
