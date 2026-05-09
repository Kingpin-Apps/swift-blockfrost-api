import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
import HTTPTypes

/// A Cardano network supported by Blockfrost.
///
/// Each case maps to the corresponding server URL declared in the Blockfrost OpenAPI
/// specification. Make sure the network you select matches the network your project ID
/// was issued for.
public enum Network: Sendable {
    /// The Cardano mainnet (`https://cardano-mainnet.blockfrost.io/api/v0`).
    case mainnet
    /// The Cardano pre-production testnet (`https://cardano-preprod.blockfrost.io/api/v0`).
    case preprod
    /// The Cardano preview testnet (`https://cardano-preview.blockfrost.io/api/v0`).
    case preview

    /// Returns the base URL for this network as declared in the OpenAPI spec.
    /// - Throws: An error if the URL cannot be constructed from the generated spec.
    public func url() throws -> URL {
        switch self {
            case .mainnet:
                return try Servers.Server1.url()
            case .preprod:
                return try Servers.Server2.url()
            case .preview:
                return try Servers.Server3.url()
        }
    }
}

extension HTTPField.Name {
    public static var projectId: Self { .init("Project_id")! }
}

/// A client middleware that injects a value into the `Authorization` header field of the request.
package struct AuthenticationMiddleware: Sendable {

    /// The value for the `Authorization` header field.
    private let projectId: String

    /// Creates a new middleware.
    /// - Parameter value: The value for the `Authorization` header field.
    package init(authorizationHeaderFieldValue projectId: String) { self.projectId = projectId }
}

extension AuthenticationMiddleware: ClientMiddleware {
    package func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        // Adds the `Authorization` header field with the provided value.
        request.headerFields[.projectId] = projectId
        return try await next(request, body, baseURL)
    }
}

/// A configured Blockfrost API client.
///
/// `Blockfrost` wires together a network selection, a project ID, and a generated OpenAPI
/// `Client`. Once created, call any operation on ``client`` to make a request:
///
/// ```swift
/// let api = try Blockfrost(network: .mainnet, projectId: "mainnet_...")
/// let health = try await api.client.getHealth().ok.body.json
/// ```
///
/// All requests are authenticated automatically — an internal middleware injects the
/// configured project ID into the `Project_id` header field of every outgoing request.
public struct Blockfrost: Sendable {
    /// The generated OpenAPI client. Every Blockfrost endpoint is exposed as a method here.
    public let client: Client
    /// The network this client is configured for.
    public let network: Network
    /// The project ID used to authenticate requests.
    public let projectId: String

    /// Creates a new Blockfrost client.
    ///
    /// The project ID resolution order is:
    /// 1. The `projectId` argument, if non-`nil`.
    /// 2. The value of the environment variable named by `environmentVariable`.
    /// 3. Otherwise, throws ``BlockfrostAPIError/missingProjectId(_:)``.
    ///
    /// - Parameters:
    ///   - network: The Cardano network to target. Determines the default base URL.
    ///   - projectId: The Blockfrost project ID. If `nil`, the value is read from
    ///     `environmentVariable`.
    ///   - basePath: Optional override for the base URL — useful for self-hosted Blockfrost
    ///     instances. When `nil`, the URL is derived from `network`.
    ///   - environmentVariable: Name of the environment variable to read when `projectId`
    ///     is `nil`. Defaults to `"BLOCKFROST_API_KEY"`. Pass `nil` to disable env lookup.
    ///   - client: Optional pre-built generated `Client`. Useful for tests with a mock
    ///     transport. When `nil`, a default `URLSessionTransport`-backed client is created.
    /// - Throws: ``BlockfrostAPIError/missingProjectId(_:)`` if no project ID can be
    ///   resolved, or ``BlockfrostAPIError/invalidBasePath(_:)`` if `basePath` is malformed.
    public init(
        network: Network,
        projectId: String? = nil,
        basePath: String? = nil,
        environmentVariable: String? = "BLOCKFROST_API_KEY",
        client: Client? = nil
    ) throws {
        self.network = network
        
        if let projectId = projectId {
            self.projectId = projectId
        } else if let environmentVariable = environmentVariable {
            guard let projectId = ProcessInfo.processInfo.environment[environmentVariable],
                  !projectId.isEmpty else {
                throw BlockfrostAPIError.missingProjectId("Environment variable \(environmentVariable) is not set or empty.")
            }
            self.projectId = projectId
        } else {
            throw BlockfrostAPIError.missingProjectId("No project ID provided and no environment variable specified.")
        }
        
        let serverURL: URL
        if let basePath = basePath {
            guard let url = URL(string: basePath) else {
                throw BlockfrostAPIError.invalidBasePath("Invalid base path: \(basePath)")
            }
            serverURL = url
        } else {
            guard let url = try? network.url() else {
                throw BlockfrostAPIError.invalidBasePath("Could not determine server URL for network \(network).")
            }
            serverURL = url
        }
        
        self.client = client ?? Client(
            serverURL: serverURL,
            transport: URLSessionTransport(),
            middlewares: [AuthenticationMiddleware(authorizationHeaderFieldValue: self.projectId)]
        )
    }
            
}
