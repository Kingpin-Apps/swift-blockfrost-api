import Testing
import Foundation
@testable import SwiftBlockfrostMidnight

@Suite("Midnight subscribe()")
struct MidnightSubscribeTests {
    private struct BlockUpdate: Decodable, Sendable, Equatable {
        let height: Int
        let hash: String
    }
    private struct BlockUpdateData: Decodable, Sendable, Equatable {
        let block: BlockUpdate
    }

    private func makeMidnight(
        transport: GraphQLSubscriptionTransport
    ) throws -> Midnight {
        try Midnight(
            network: .preview,
            projectId: "midnight_fake",
            httpTransport: ClosureGraphQLHTTPTransport { _, _, _ in Data() },
            subscriptionTransport: transport
        )
    }

    @Test("Yields each next payload decoded")
    func yieldsEachNextPayload() async throws {
        let transport = ClosureGraphQLSubscriptionTransport { _, _, _, continuation in
            continuation.yield(#"{"data":{"block":{"height":1,"hash":"a"}}}"#.data(using: .utf8)!)
            continuation.yield(#"{"data":{"block":{"height":2,"hash":"b"}}}"#.data(using: .utf8)!)
            continuation.finish()
        }
        let midnight = try makeMidnight(transport: transport)
        var received: [BlockUpdate] = []
        for try await frame in midnight.subscribe(
            "subscription { block { height hash } }",
            as: BlockUpdateData.self
        ) {
            received.append(frame.block)
        }
        #expect(received == [
            BlockUpdate(height: 1, hash: "a"),
            BlockUpdate(height: 2, hash: "b")
        ])
    }

    @Test("Forwards URL, project ID, and operation to transport")
    func forwardsArguments() async throws {
        // Capture from inside the @Sendable handler requires an actor.
        actor Capture {
            var url: URL?
            var projectId: String?
            var operation: GraphQLOperation?
            func record(url: URL, projectId: String, operation: GraphQLOperation) {
                self.url = url
                self.projectId = projectId
                self.operation = operation
            }
        }
        let capture = Capture()
        let transport = ClosureGraphQLSubscriptionTransport { url, projectId, operation, continuation in
            Task {
                await capture.record(url: url, projectId: projectId, operation: operation)
                continuation.finish()
            }
        }
        let midnight = try makeMidnight(transport: transport)
        for try await _ in midnight.subscribe(
            "subscription Foo($n: Int!) { block(n: $n) { height hash } }",
            variables: ["n": 5],
            operationName: "Foo",
            as: BlockUpdateData.self
        ) {}

        let url = await capture.url
        let projectId = await capture.projectId
        let operation = await capture.operation
        #expect(url == MidnightNetwork.preview.indexerWebSocketURL)
        #expect(projectId == "midnight_fake")
        #expect(operation?.operationName == "Foo")
        #expect(operation?.variables == ["n": .int(5)])
    }

    @Test("GraphQL errors in a frame surface as graphQLErrors")
    func graphqlErrorsSurface() async throws {
        let transport = ClosureGraphQLSubscriptionTransport { _, _, _, continuation in
            continuation.yield(#"{"errors":[{"message":"bad"}]}"#.data(using: .utf8)!)
            continuation.finish()
        }
        let midnight = try makeMidnight(transport: transport)
        await #expect(throws: MidnightError.self) {
            for try await _ in midnight.subscribe(
                "subscription { block { height hash } }",
                as: BlockUpdateData.self
            ) {}
        }
    }

    @Test("Transport throwing finishes the stream with that error")
    func transportThrowsPropagates() async throws {
        struct Boom: Error {}
        let transport = ClosureGraphQLSubscriptionTransport { _, _, _, continuation in
            continuation.finish(throwing: Boom())
        }
        let midnight = try makeMidnight(transport: transport)
        await #expect(throws: Error.self) {
            for try await _ in midnight.subscribe(
                "subscription { block { height hash } }",
                as: BlockUpdateData.self
            ) {}
        }
    }

    @Test("Empty next payload (no data, no errors) is rejected")
    func emptyNextPayloadRejected() async throws {
        let transport = ClosureGraphQLSubscriptionTransport { _, _, _, continuation in
            continuation.yield(Data("{}".utf8))
            continuation.finish()
        }
        let midnight = try makeMidnight(transport: transport)
        await #expect(throws: MidnightError.self) {
            for try await _ in midnight.subscribe(
                "subscription { block { height hash } }",
                as: BlockUpdateData.self
            ) {}
        }
    }
}

@Suite("graphql-transport-ws message round-trip")
struct GraphQLTransportWSMessageTests {
    @Test("connection_init with payload round-trips")
    func connectionInitRoundTrips() throws {
        let original = GraphQLTransportWSMessage.connectionInit(
            payload: ["Project_id": "abc"]
        )
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        #expect(decoded == original)
    }

    @Test("connection_ack with no payload round-trips")
    func connectionAckRoundTrips() throws {
        let original = GraphQLTransportWSMessage.connectionAck(payload: nil)
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        #expect(decoded == original)
    }

    @Test("subscribe with operation round-trips")
    func subscribeRoundTrips() throws {
        let op = GraphQLOperation(
            query: "subscription { x }",
            variables: ["v": 1],
            operationName: "S"
        )
        let original = GraphQLTransportWSMessage.subscribe(id: "op-1", payload: op)
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        #expect(decoded == original)
    }

    @Test("next round-trips a JSON data payload")
    func nextRoundTrips() throws {
        let payload = #"{"data":{"x":42}}"#.data(using: .utf8)!
        let original = GraphQLTransportWSMessage.next(id: "op-1", payload: payload)
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        if case let .next(_, decodedPayload) = decoded {
            // Compare canonical JSON since key ordering may differ.
            let lhs = try JSONSerialization.jsonObject(with: payload) as? [String: Any] ?? [:]
            let rhs = try JSONSerialization.jsonObject(with: decodedPayload) as? [String: Any] ?? [:]
            #expect((lhs as NSDictionary).isEqual(to: rhs))
        } else {
            Issue.record("decoded was not .next: \(decoded)")
        }
    }

    @Test("complete round-trips")
    func completeRoundTrips() throws {
        let original = GraphQLTransportWSMessage.complete(id: "op-9")
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        #expect(decoded == original)
    }

    @Test("error round-trips with errors array")
    func errorRoundTrips() throws {
        let errors = [GraphQLError(message: "bad")]
        let original = GraphQLTransportWSMessage.error(id: "op-2", payload: errors)
        let encoded = try original.encode()
        let decoded = try GraphQLTransportWSMessage.decode(encoded)
        #expect(decoded == original)
    }

    @Test("Decode rejects unknown type")
    func decodeRejectsUnknownType() throws {
        let bytes = #"{"type":"weird"}"#.data(using: .utf8)!
        #expect(throws: MidnightError.self) {
            _ = try GraphQLTransportWSMessage.decode(bytes)
        }
    }
}
