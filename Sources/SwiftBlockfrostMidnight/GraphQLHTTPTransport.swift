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

    /// Creates a transport.
    ///
    /// - Parameters:
    ///   - session: The session to use. `nil` uses one that keeps no cache and
    ///     refuses a redirect to another scheme, host or port, so the project ID
    ///     stays with the server it was meant for. Such a redirect throws
    ///     ``MidnightError/httpStatus(code:body:)``. A session you pass in follows
    ///     its own redirect rules.
    ///   - projectIdHeader: The header that carries the project ID.
    public init(
        session: URLSession? = nil,
        projectIdHeader: String = "Project_id"
    ) {
        self.session = session ?? SameOriginRedirects.session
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
