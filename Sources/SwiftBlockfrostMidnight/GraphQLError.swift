import Foundation

/// A single GraphQL error returned in the `errors` array of a response.
///
/// This mirrors the structure defined in the GraphQL spec
/// (<https://spec.graphql.org/October2021/#sec-Errors>): a human-readable
/// `message`, optional `path` to the field that produced it, optional
/// source `locations`, and an open-ended `extensions` bag.
public struct GraphQLError: Sendable, Hashable, Decodable, Error {
    public struct Location: Sendable, Hashable, Decodable {
        public let line: Int
        public let column: Int
    }

    public let message: String
    public let locations: [Location]?
    public let path: [GraphQLValue]?
    public let extensions: [String: GraphQLValue]?

    public init(
        message: String,
        locations: [Location]? = nil,
        path: [GraphQLValue]? = nil,
        extensions: [String: GraphQLValue]? = nil
    ) {
        self.message = message
        self.locations = locations
        self.path = path
        self.extensions = extensions
    }
}

/// Errors thrown by ``Midnight`` and the underlying transports.
public enum MidnightError: Error, CustomStringConvertible, Sendable {
    /// No project ID was provided and the configured environment variable was unset.
    case missingProjectId(String)
    /// The HTTP response status code was outside the 2xx range.
    case httpStatus(code: Int, body: Data)
    /// The HTTP response body was malformed or did not match the expected shape.
    case invalidResponse(String)
    /// The GraphQL response carried one or more errors in its `errors` array.
    ///
    /// `data` holds the partial result, if any — a GraphQL response can carry
    /// both partial data and a non-empty errors array.
    case graphQLErrors(errors: [GraphQLError], data: Data?)
    /// The connection or operation was cancelled.
    case cancelled
    /// A WebSocket-level error from the subscription transport.
    case webSocket(String)

    public var description: String {
        switch self {
        case .missingProjectId(let detail):
            return "Missing Midnight project ID: \(detail)"
        case .httpStatus(let code, _):
            return "Midnight HTTP error: status \(code)"
        case .invalidResponse(let detail):
            return "Invalid Midnight response: \(detail)"
        case .graphQLErrors(let errors, _):
            let summary = errors.map(\.message).joined(separator: "; ")
            return "GraphQL errors: \(summary)"
        case .cancelled:
            return "Operation cancelled."
        case .webSocket(let detail):
            return "WebSocket error: \(detail)"
        }
    }
}
