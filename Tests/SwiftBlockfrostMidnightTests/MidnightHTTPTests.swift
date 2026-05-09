import Testing
import Foundation
@testable import SwiftBlockfrostMidnight

@Suite("Midnight HTTP Transport")
struct MidnightHTTPTests {
    private struct Block: Decodable, Sendable, Equatable {
        let height: Int
        let hash: String
    }

    private struct LatestBlockData: Decodable, Sendable, Equatable {
        let block: Block
    }

    /// Captures the most recent operation passed to the transport so tests can
    /// assert on the wire payload.
    private actor RequestCapture {
        var lastOperation: GraphQLOperation?
        var lastURL: URL?
        var lastProjectId: String?

        func record(operation: GraphQLOperation, url: URL, projectId: String) {
            self.lastOperation = operation
            self.lastURL = url
            self.lastProjectId = projectId
        }
    }

    private func makeClient(
        network: MidnightNetwork = .mainnet,
        projectId: String = "midnight_fake",
        capture: RequestCapture = RequestCapture(),
        respond: @escaping @Sendable (GraphQLOperation) -> Data
    ) throws -> (Midnight, RequestCapture) {
        let transport = ClosureGraphQLHTTPTransport { operation, url, projectId in
            await capture.record(operation: operation, url: url, projectId: projectId)
            return respond(operation)
        }
        let client = try Midnight(
            network: network,
            projectId: projectId,
            httpTransport: transport
        )
        return (client, capture)
    }
    
    @Test("Successful query decodes data payload")
    func successfulQueryDecodesData() async throws {
        let body = #"""
        {"data":{"block":{"height":42,"hash":"abc123"}}}
        """#.data(using: .utf8)!

        let (client, capture) = try makeClient { _ in body }

        let result = try await client.query(
            "query { block { height hash } }",
            as: LatestBlockData.self
        )

        #expect(result == LatestBlockData(block: Block(height: 42, hash: "abc123")))

        let recorded = await capture.lastOperation
        #expect(recorded?.query == "query { block { height hash } }")
        #expect(await capture.lastURL == MidnightNetwork.mainnet.indexerHTTPURL)
        #expect(await capture.lastProjectId == "midnight_fake")
    }

    @Test("Variables and operationName are forwarded on the wire")
    func variablesAndOperationNameForwarded() async throws {
        let body = #"""
        {"data":{"block":{"height":1,"hash":"x"}}}
        """#.data(using: .utf8)!

        let (client, capture) = try makeClient { _ in body }

        _ = try await client.query(
            "query Latest($n: Int!) { block(n: $n) { height hash } }",
            variables: ["n": 7],
            operationName: "Latest",
            as: LatestBlockData.self
        )

        let op = await capture.lastOperation
        #expect(op?.operationName == "Latest")
        #expect(op?.variables == ["n": .int(7)])
    }

    @Test("GraphQL errors with no data throw graphQLErrors")
    func graphQLErrorsThrow() async throws {
        let body = #"""
        {"errors":[{"message":"boom","locations":[{"line":1,"column":2}]}]}
        """#.data(using: .utf8)!

        let (client, _) = try makeClient { _ in body }

        await #expect(throws: MidnightError.self) {
            _ = try await client.query("query { block { height } }", as: LatestBlockData.self)
        }
    }

    @Test("HTTP non-2xx surfaces httpStatus error")
    func httpStatusError() async throws {
        struct FailingTransport: GraphQLHTTPTransport {
            func send(operation: GraphQLOperation, to url: URL, projectId: String) async throws -> Data {
                throw MidnightError.httpStatus(code: 401, body: Data("unauth".utf8))
            }
        }
        let client = try Midnight(
            network: .mainnet,
            projectId: "fake",
            httpTransport: FailingTransport()
        )

        await #expect(throws: MidnightError.self) {
            _ = try await client.query("query { x }", as: LatestBlockData.self)
        }
    }

    @Test("Empty response (no data, no errors) is rejected")
    func emptyResponseRejected() async throws {
        let (client, _) = try makeClient { _ in Data("{}".utf8) }

        await #expect(throws: MidnightError.self) {
            _ = try await client.query("query { x }", as: LatestBlockData.self)
        }
    }

    @Test("Mutate forwards through the same path")
    func mutateForwardsThroughSamePath() async throws {
        let body = #"""
        {"data":{"block":{"height":99,"hash":"z"}}}
        """#.data(using: .utf8)!

        let (client, capture) = try makeClient { _ in body }

        let result = try await client.mutate(
            "mutation Touch { block { height hash } }",
            as: LatestBlockData.self
        )

        #expect(result.block.height == 99)
        let op = await capture.lastOperation
        #expect(op?.query.hasPrefix("mutation") == true)
    }
}

@Suite("MidnightNetwork URLs")
struct MidnightNetworkTests {
    @Test("Mainnet URLs match the documented Blockfrost endpoints")
    func mainnetURLs() {
        #expect(MidnightNetwork.mainnet.indexerHTTPURL.absoluteString == "https://midnight-mainnet.blockfrost.io/api/v0")
        #expect(MidnightNetwork.mainnet.indexerWebSocketURL.absoluteString == "wss://midnight-mainnet.blockfrost.io/api/v0/ws")
        #expect(MidnightNetwork.mainnet.nodeRPCURL.absoluteString == "https://rpc.midnight-mainnet.blockfrost.io")
    }

    @Test("Preprod and preview slugs flow through to URLs")
    func preprodAndPreviewURLs() {
        #expect(MidnightNetwork.preprod.indexerHTTPURL.absoluteString == "https://midnight-preprod.blockfrost.io/api/v0")
        #expect(MidnightNetwork.preview.indexerWebSocketURL.absoluteString == "wss://midnight-preview.blockfrost.io/api/v0/ws")
    }
}

@Suite("Midnight project ID resolution")
struct MidnightProjectIDTests {
    @Test("Explicit project ID wins")
    func explicitProjectIdWins() throws {
        let client = try Midnight(network: .preview, projectId: "explicit")
        #expect(client.projectId == "explicit")
    }

    @Test("Empty explicit project ID falls back to env")
    func emptyExplicitFallsBack() throws {
        // We can't safely set env vars in a test; we just verify the missing-env
        // path throws when there's no explicit value and no env set.
        #expect(throws: MidnightError.self) {
            _ = try Midnight(
                network: .preview,
                projectId: "",
                environmentVariable: "DEFINITELY_NOT_SET_\(UUID().uuidString)"
            )
        }
    }

    @Test("Nil env var name with no project ID throws")
    func nilEnvWithNoProjectIdThrows() throws {
        #expect(throws: MidnightError.self) {
            _ = try Midnight(
                network: .preview,
                projectId: nil,
                environmentVariable: nil
            )
        }
    }
}
