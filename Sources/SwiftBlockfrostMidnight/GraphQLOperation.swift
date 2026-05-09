import Foundation

/// A GraphQL operation request body, matching the over-the-wire shape from
/// the GraphQL-over-HTTP and `graphql-transport-ws` specifications.
public struct GraphQLOperation: Sendable, Codable, Hashable {
    public let query: String
    public let variables: [String: GraphQLValue]?
    public let operationName: String?

    public init(
        query: String,
        variables: [String: GraphQLValue]? = nil,
        operationName: String? = nil
    ) {
        self.query = query
        self.variables = variables
        self.operationName = operationName
    }
}

/// A GraphQL response envelope, generic over the `data` payload.
///
/// `Response<Data>` decodes responses of the form
/// `{ "data": <Data?>, "errors": [...]? }` — either field may be absent or
/// present together (a partial result with errors).
public struct GraphQLResponse<Data: Decodable & Sendable>: Decodable, Sendable {
    public let data: Data?
    public let errors: [GraphQLError]?
}
