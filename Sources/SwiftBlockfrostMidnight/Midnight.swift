import Foundation

/// A configured Midnight Indexer client.
///
/// `Midnight` wires together a network selection, a Midnight project ID, and
/// a GraphQL transport. Once created, call ``query(_:variables:operationName:as:)``
/// or ``mutate(_:variables:operationName:as:)`` to run GraphQL operations
/// against the Blockfrost-hosted Midnight Indexer.
///
/// ```swift
/// let midnight = try Midnight(network: .mainnet)
///
/// struct LatestBlock: Decodable, Sendable { let block: Block }
/// struct Block: Decodable, Sendable { let height: Int; let hash: String }
///
/// let result = try await midnight.query(
///     "query { block { height hash } }",
///     as: LatestBlock.self
/// )
/// print(result.block.height)
/// ```
///
/// `Midnight` is `Sendable` and safe to share across actors.
public struct Midnight: Sendable {
    /// The network this client is configured for.
    public let network: MidnightNetwork
    /// The Midnight project ID used to authenticate requests.
    public let projectId: String
    /// The HTTP transport used for queries and mutations.
    public let httpTransport: GraphQLHTTPTransport
    /// The streaming transport used for subscriptions.
    public let subscriptionTransport: GraphQLSubscriptionTransport

    /// Creates a new Midnight client.
    ///
    /// The project ID resolution order is:
    /// 1. The `projectId` argument, if non-`nil` and non-empty.
    /// 2. The value of the environment variable named by `environmentVariable`.
    /// 3. Otherwise, throws ``MidnightError/missingProjectId(_:)``.
    ///
    /// - Parameters:
    ///   - network: The Midnight network to target. Determines the base URLs.
    ///   - projectId: The Midnight project ID. If `nil`, the value is read
    ///     from `environmentVariable`.
    ///   - environmentVariable: Name of the environment variable to read when
    ///     `projectId` is `nil`. Defaults to `"BLOCKFROST_MIDNIGHT_API_KEY"`.
    ///     Pass `nil` to disable env lookup.
    ///   - httpTransport: The transport used for queries and mutations.
    ///     Defaults to ``URLSessionGraphQLHTTPTransport``.
    ///   - subscriptionTransport: The transport used for subscriptions.
    ///     Defaults to ``NIOWebSocketSubscriptionTransport`` on NIO's shared
    ///     event loop group.
    /// - Throws: ``MidnightError/missingProjectId(_:)`` if no project ID can
    ///   be resolved.
    public init(
        network: MidnightNetwork,
        projectId: String? = nil,
        environmentVariable: String? = "BLOCKFROST_MIDNIGHT_API_KEY",
        httpTransport: GraphQLHTTPTransport = URLSessionGraphQLHTTPTransport(),
        subscriptionTransport: GraphQLSubscriptionTransport = NIOWebSocketSubscriptionTransport()
    ) throws {
        self.network = network

        if let projectId, !projectId.isEmpty {
            self.projectId = projectId
        } else if let environmentVariable,
                  let value = ProcessInfo.processInfo.environment[environmentVariable],
                  !value.isEmpty {
            self.projectId = value
        } else if let environmentVariable {
            throw MidnightError.missingProjectId(
                "Environment variable \(environmentVariable) is not set or empty."
            )
        } else {
            throw MidnightError.missingProjectId(
                "No project ID provided and no environment variable specified."
            )
        }

        self.httpTransport = httpTransport
        self.subscriptionTransport = subscriptionTransport
    }

    /// Runs a GraphQL query and decodes its `data` payload as `Response`.
    ///
    /// - Parameters:
    ///   - query: The GraphQL document text. May contain a single anonymous
    ///     query or one or more named operations; if more than one named
    ///     operation is present, supply `operationName`.
    ///   - variables: Variables referenced by the query.
    ///   - operationName: The named operation to run, when the document
    ///     contains multiple.
    ///   - responseType: The Swift type the `data` field should decode into.
    /// - Returns: The decoded `data` payload.
    /// - Throws: ``MidnightError/graphQLErrors(errors:data:)`` if the response
    ///   contained any GraphQL errors and no usable `data`. Decoding errors
    ///   propagate from `JSONDecoder`.
    public func query<Response: Decodable & Sendable>(
        _ query: String,
        variables: [String: GraphQLValue]? = nil,
        operationName: String? = nil,
        as responseType: Response.Type = Response.self
    ) async throws -> Response {
        try await execute(
            query: query,
            variables: variables,
            operationName: operationName
        )
    }

    /// Runs a GraphQL mutation. Behaves identically to
    /// ``query(_:variables:operationName:as:)`` — present as a separate method
    /// purely for call-site clarity.
    public func mutate<Response: Decodable & Sendable>(
        _ mutation: String,
        variables: [String: GraphQLValue]? = nil,
        operationName: String? = nil,
        as responseType: Response.Type = Response.self
    ) async throws -> Response {
        try await execute(
            query: mutation,
            variables: variables,
            operationName: operationName
        )
    }

    /// Opens a GraphQL subscription and returns a stream of decoded results.
    ///
    /// The default subscription transport opens a fresh WebSocket connection
    /// per subscription, performs the `graphql-transport-ws` handshake, and
    /// yields each `next` payload's `data` field decoded as `Response`. The
    /// stream finishes only when the server sends `complete`. It throws when the
    /// server sends `error`, or when the connection fails or closes before that.
    /// Cancelling the task that reads the stream, or releasing the stream,
    /// closes the connection.
    ///
    /// ```swift
    /// struct BlockFeed: Decodable, Sendable { let block: Block }
    /// for try await frame in midnight.subscribe(
    ///     "subscription { block { height hash } }",
    ///     as: BlockFeed.self
    /// ) {
    ///     print(frame.block.height)
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - subscription: The GraphQL subscription document.
    ///   - variables: Variables referenced by the subscription.
    ///   - operationName: The named operation to run, when the document
    ///     contains multiple.
    ///   - responseType: The Swift type each `data` payload should decode into.
    public func subscribe<Response: Decodable & Sendable>(
        _ subscription: String,
        variables: [String: GraphQLValue]? = nil,
        operationName: String? = nil,
        as responseType: Response.Type = Response.self
    ) -> AsyncThrowingStream<Response, Error> {
        let operation = GraphQLOperation(
            query: subscription,
            variables: variables,
            operationName: operationName
        )
        let upstream = subscriptionTransport.subscribe(
            url: network.indexerWebSocketURL,
            projectId: projectId,
            operation: operation
        )
        // Pull one payload per request, so unread results wait in the transport,
        // which limits how many it holds.
        let results = SubscriptionResults<Response>(upstream)
        return AsyncThrowingStream { try await results.next() }
    }

    private func execute<Response: Decodable & Sendable>(
        query: String,
        variables: [String: GraphQLValue]?,
        operationName: String?
    ) async throws -> Response {
        let operation = GraphQLOperation(
            query: query,
            variables: variables,
            operationName: operationName
        )
        let body = try await httpTransport.send(
            operation: operation,
            to: network.indexerHTTPURL,
            projectId: projectId
        )
        try checkJSONDepth(body)
        let envelope = try JSONDecoder().decode(
            GraphQLResponse<Response>.self,
            from: body
        )
        if let errors = envelope.errors, !errors.isEmpty {
            // GraphQL spec allows partial data alongside errors. We surface
            // the errors as the failure case but also bubble up the raw data
            // for callers who want to inspect what came through.
            let dataPayload: Data?
            if envelope.data != nil {
                dataPayload = body
            } else {
                dataPayload = nil
            }
            throw MidnightError.graphQLErrors(errors: errors, data: dataPayload)
        }
        guard let payload = envelope.data else {
            throw MidnightError.invalidResponse(
                "Response had neither a `data` field nor any `errors`."
            )
        }
        return payload
    }
}

/// Decodes a subscription's payloads one at a time, as the consumer asks for them.
///
/// `@unchecked Sendable`: only the stream that owns it calls ``next()``, and a
/// stream has one consumer.
private final class SubscriptionResults<Response: Decodable & Sendable>: @unchecked Sendable {
    /// `nil` once the results ended. Releasing it closes the connection.
    private var upstream: AsyncThrowingStream<Data, Error>.AsyncIterator?

    init(_ stream: AsyncThrowingStream<Data, Error>) {
        upstream = stream.makeAsyncIterator()
    }

    func next() async throws -> Response? {
        guard var iterator = upstream else { return nil }
        upstream = nil
        guard let payload = try await iterator.next() else { return nil }
        let result = try Self.decode(payload)
        upstream = iterator
        return result
    }

    private static func decode(_ payload: Data) throws -> Response {
        try checkJSONDepth(payload)
        let envelope = try JSONDecoder().decode(GraphQLResponse<Response>.self, from: payload)
        if let errors = envelope.errors, !errors.isEmpty {
            throw MidnightError.graphQLErrors(errors: errors, data: envelope.data != nil ? payload : nil)
        }
        guard let data = envelope.data else {
            throw MidnightError.invalidResponse("Subscription `next` had neither `data` nor `errors`.")
        }
        return data
    }
}
