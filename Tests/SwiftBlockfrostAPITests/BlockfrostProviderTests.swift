import Testing
import Foundation
import HTTPTypes
import OpenAPIRuntime
@testable import SwiftBlockfrostAPI

@Suite("Blockfrost-compatible providers")
struct BlockfrostProviderTests {
    @Test("Each provider builds the documented base URL")
    func baseURLs() throws {
        #expect(try BlockfrostProvider.blockfrost.baseURL(for: .preprod).absoluteString
                == "https://cardano-preprod.blockfrost.io/api/v0")
        #expect(try BlockfrostProvider.demeter.baseURL(for: .mainnet).absoluteString
                == "https://cardano-mainnet.blockfrost-m1.dmtr.host/api/v0")
        #expect(try BlockfrostProvider.demeter.baseURL(for: .preview).absoluteString
                == "https://cardano-preview.blockfrost-m1.dmtr.host/api/v0")
        #expect(try BlockfrostProvider.iagonInsight.baseURL(for: .mainnet).absoluteString
                == "https://mainnet.insight.iagon.com/api/v0")
        #expect(try BlockfrostProvider.iagonInsight.baseURL(for: .preprod).absoluteString
                == "https://preprod.insight.iagon.com/api/v0")
        #expect(try BlockfrostProvider.nexus.baseURL(for: .preview).absoluteString
                == "https://nexus.gerowallet.io/api/v0")
    }

    @Test("Iagon Insight rejects preview")
    func iagonPreview() {
        #expect(throws: BlockfrostAPIError.self) {
            try BlockfrostProvider.iagonInsight.baseURL(for: .preview)
        }
        #expect(!BlockfrostProvider.iagonInsight.supportedNetworks.contains(.preview))
    }

    @Test("Provider init needs a key")
    func providerInitNeedsKey() {
        #expect(throws: BlockfrostAPIError.self) {
            try Blockfrost(provider: .demeter, network: .mainnet, projectId: nil, environmentVariable: nil)
        }
    }

    @Test("Provider init keeps the key")
    func providerInitKeepsKey() throws {
        let api = try Blockfrost(provider: .nexus, network: .mainnet, projectId: "nxs_fake", environmentVariable: nil)
        #expect(api.projectId == "nxs_fake")
    }

    @Test("A custom base path with no key sends no Project_id header")
    func keylessCustomServer() async throws {
        let api = try Blockfrost(network: .preview, projectId: nil, basePath: "http://localhost:3000", environmentVariable: nil)
        #expect(api.projectId.isEmpty)
        #expect(try await sentProjectId(api.projectId) == nil)
    }

    @Test("No key and no base path still throws")
    func missingKeyThrows() {
        #expect(throws: BlockfrostAPIError.self) {
            try Blockfrost(network: .mainnet, projectId: nil, environmentVariable: nil)
        }
    }

    @Test("A key is sent in the Project_id header")
    func keySent() async throws {
        #expect(try await sentProjectId("abc") == "abc")
    }

    private func sentProjectId(_ key: String) async throws -> String? {
        let middleware = AuthenticationMiddleware(authorizationHeaderFieldValue: key)
        var captured: String?
        _ = try await middleware.intercept(
            HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/health"),
            body: nil,
            baseURL: URL(string: "https://example.com")!,
            operationID: "get/health"
        ) { request, _, _ in
            captured = request.headerFields[.projectId]
            return (HTTPResponse(status: .ok), nil)
        }
        return captured
    }
}
