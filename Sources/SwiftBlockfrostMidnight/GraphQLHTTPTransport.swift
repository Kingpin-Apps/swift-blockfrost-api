import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Performs a single GraphQL operation over HTTP and returns the raw response body.
///
/// This is the seam between ``Midnight`` and the network. The default
/// implementation uses `URLSession`, but tests can supply a closure-based
/// transport to return canned responses without touching the network.
public protocol GraphQLHTTPTransport: Sendable {
    func send(
        operation: GraphQLOperation,
        to url: URL,
        projectId: String
    ) async throws -> Data
}

/// A `GraphQLHTTPTransport` backed by `URLSession`.
public struct URLSessionGraphQLHTTPTransport: GraphQLHTTPTransport {
    private let session: URLSession
    private let projectIdHeader: String

    public init(
        session: URLSession = .shared,
        projectIdHeader: String = "Project_id"
    ) {
        self.session = session
        self.projectIdHeader = projectIdHeader
    }

    public func send(
        operation: GraphQLOperation,
        to url: URL,
        projectId: String
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(projectId, forHTTPHeaderField: projectIdHeader)
        request.httpBody = try JSONEncoder().encode(operation)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MidnightError.invalidResponse("Response was not an HTTPURLResponse.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MidnightError.httpStatus(code: http.statusCode, body: data)
        }
        return data
    }
}

/// A closure-based ``GraphQLHTTPTransport`` for tests.
public struct ClosureGraphQLHTTPTransport: GraphQLHTTPTransport {
    public typealias Handler = @Sendable (
        _ operation: GraphQLOperation,
        _ url: URL,
        _ projectId: String
    ) async throws -> Data

    private let handler: Handler

    public init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    public func send(
        operation: GraphQLOperation,
        to url: URL,
        projectId: String
    ) async throws -> Data {
        try await handler(operation, url, projectId)
    }
}
