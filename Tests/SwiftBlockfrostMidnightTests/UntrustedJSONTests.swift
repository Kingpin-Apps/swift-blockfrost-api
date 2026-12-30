import Foundation
import Testing
@testable import SwiftBlockfrostMidnight

@Suite("Untrusted Midnight JSON")
struct UntrustedJSONTests {
    private static let types = ["connection_init", "connection_ack", "ping", "pong", "subscribe", "next", "error"]

    @Test("A payload of the wrong kind throws in every message type", arguments: types)
    func wrongPayload(type: String) {
        for payload in ["\"text\"", "1", "1.5", "true"] {
            #expect(throws: MidnightError.self) {
                try GraphQLTransportWSMessage.decode(Data(#"{"type":"\#(type)","id":"1","payload":\#(payload)}"#.utf8))
            }
        }
    }

    @Test("A null payload counts as none where the payload is optional")
    func nullPayload() throws {
        #expect(try GraphQLTransportWSMessage.decode(Data(#"{"type":"ping","payload":null}"#.utf8)) == .ping(payload: nil))
    }

    private static func nested(_ depth: Int, _ open: String, _ close: String) -> Data {
        Data((String(repeating: open, count: depth) + "1" + String(repeating: close, count: depth)).utf8)
    }

    /// Runs on a task's thread, whose stack is about 512 KiB on Apple systems.
    @Test("Deep nesting throws instead of exhausting the stack", arguments: [("[", "]"), (#"{"a":"#, "}")])
    func depth(open: String, close: String) async throws {
        try await Task.detached {
            _ = try JSONDecoder().decode(GraphQLValue.self, from: Self.nested(128, open, close))
            for depth in [129, 200, 300, 400, 500] {
                #expect(throws: DecodingError.self) {
                    try JSONDecoder().decode(GraphQLValue.self, from: Self.nested(depth, open, close))
                }
                #expect(throws: MidnightError.self) {
                    try GraphQLTransportWSMessage.decode(Self.nested(depth, open, close))
                }
            }
        }.value
    }
}
