import Foundation

/// Performs a single GraphQL subscription operation over a streaming
/// transport (WebSocket) and yields each `next` payload as raw bytes.
///
/// This is the seam between ``Midnight`` and the WebSocket layer. The default
/// implementation, ``NIOWebSocketSubscriptionTransport``, uses `swift-nio`.
/// Tests can supply ``ClosureGraphQLSubscriptionTransport`` to feed canned
/// `next` payloads into a stream without opening a real connection.
public protocol GraphQLSubscriptionTransport: Sendable {
    /// Opens a subscription and returns a stream of raw `next` payloads.
    ///
    /// Implementations are expected to:
    /// 1. Open the WebSocket connection with subprotocol
    ///    `graphql-transport-ws`.
    /// 2. Send a `connection_init` carrying the project ID in the payload
    ///    (`{ "Project_id": "<projectId>" }`).
    /// 3. Wait for `connection_ack`.
    /// 4. Send a `subscribe` carrying the operation.
    /// 5. Yield each `next` payload (as the raw `payload` JSON bytes) until a
    ///    `complete` arrives — at which point the stream finishes — or an
    ///    `error` arrives, at which point the stream finishes throwing
    ///    ``MidnightError/graphQLErrors(errors:data:)``. Any other end, such as
    ///    a lost connection, finishes the stream throwing.
    /// 6. Send a `complete` and tear down the connection if the consumer
    ///    cancels the stream.
    func subscribe(
        url: URL,
        projectId: String,
        operation: GraphQLOperation
    ) -> AsyncThrowingStream<Data, Error>
}

/// A closure-based ``GraphQLSubscriptionTransport`` for tests.
///
/// The handler is invoked once per `subscribe` call and is given the
/// `AsyncThrowingStream.Continuation` to drive the stream — yielding `next`
/// payloads, finishing on `complete`, or finishing with an error.
public struct ClosureGraphQLSubscriptionTransport: GraphQLSubscriptionTransport {
    public typealias Handler = @Sendable (
        _ url: URL,
        _ projectId: String,
        _ operation: GraphQLOperation,
        _ continuation: AsyncThrowingStream<Data, Error>.Continuation
    ) -> Void

    private let handler: Handler

    public init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    public func subscribe(
        url: URL,
        projectId: String,
        operation: GraphQLOperation
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            handler(url, projectId, operation, continuation)
        }
    }
}
