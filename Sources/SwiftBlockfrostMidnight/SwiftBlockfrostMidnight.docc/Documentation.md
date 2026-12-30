# ``SwiftBlockfrostMidnight``

A typed, async/await Swift client for the Blockfrost-hosted [Midnight](https://midnight.network) Indexer GraphQL API.

## Overview

Midnight is a different beast from Cardano: instead of REST, the Indexer
exposes a GraphQL API over HTTP (queries / mutations) and WebSocket
(subscriptions), plus a JSON-RPC node endpoint. `SwiftBlockfrostMidnight`
wraps the GraphQL surface with a small, dependency-conscious client that you
can use anywhere Swift runs — including Linux and Android, not just Apple
platforms.

The client is built around two transport seams:

- ``GraphQLHTTPTransport`` — used by ``Midnight/query(_:variables:operationName:as:)``
  and ``Midnight/mutate(_:variables:operationName:as:)``. The default
  implementation, ``URLSessionGraphQLHTTPTransport``, runs on `URLSession`
  and works on every platform Swift's Foundation runs on.
- ``GraphQLSubscriptionTransport`` — used by
  ``Midnight/subscribe(_:variables:operationName:as:)``. The default
  implementation, ``NIOWebSocketSubscriptionTransport``, uses
  [`swift-nio`](https://github.com/apple/swift-nio) and
  [`swift-nio-ssl`](https://github.com/apple/swift-nio-ssl) to handle the
  WebSocket connection, including TLS for `wss://`. NIO is used here because
  `URLSessionWebSocketTask` is not implemented in swift-corelibs-foundation —
  Linux/Android support requires NIO.

Both seams are protocols, so tests can swap in a mock transport without
touching the network. Use ``ClosureGraphQLHTTPTransport`` and
``ClosureGraphQLSubscriptionTransport`` for that.

### Quick start

```swift
import SwiftBlockfrostMidnight

let midnight = try Midnight(
    network: .preview,
    projectId: "midnight_preview_xxxxxxxxxxxxxxxx"
)

// Query
struct LatestBlockData: Decodable, Sendable {
    let block: Block
    struct Block: Decodable, Sendable { let height: Int; let hash: String }
}

let latest = try await midnight.query(
    "query { block { height hash } }",
    as: LatestBlockData.self
)
print("Block height:", latest.block.height)

// Subscription
for try await frame in midnight.subscribe(
    "subscription { block { height hash } }",
    as: LatestBlockData.self
) {
    print("New block:", frame.block.height)
}
```

### Configuring the project ID

Project ID resolution mirrors the Cardano `Blockfrost` client:

1. Passed explicitly via the `projectId` parameter.
2. Read from the environment variable named by `environmentVariable`
   (defaults to `BLOCKFROST_MIDNIGHT_API_KEY`).
3. If neither resolves, the initializer throws
   ``MidnightError/missingProjectId(_:)``.

Use a Midnight-specific project ID — Cardano project IDs will not authenticate
against the Midnight Indexer.

### Selecting a network

``MidnightNetwork`` exposes the three Blockfrost-hosted Midnight networks plus
their three documented service URLs:

```swift
MidnightNetwork.mainnet.indexerHTTPURL       // https://midnight-mainnet.blockfrost.io/api/v0
MidnightNetwork.mainnet.indexerWebSocketURL  // wss://midnight-mainnet.blockfrost.io/api/v0/ws
MidnightNetwork.mainnet.nodeRPCURL           // https://rpc.midnight-mainnet.blockfrost.io
```

`Midnight` itself uses the HTTP and WebSocket URLs. The JSON-RPC node URL is
exposed for callers who want to talk to the node directly with their own
JSON-RPC client.

### Subscriptions and resource management

The default ``NIOWebSocketSubscriptionTransport`` opens a fresh WebSocket
connection per `subscribe(...)` call (no multiplexing in the current
release). The connection is torn down when the consuming `for try await`
loop exits — whether normally, by `break`, or by error.

Subscriptions run on NIO's shared event loop group, which lives as long as the
process. To use your own group:

```swift
import NIOPosix

let eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
let transport = NIOWebSocketSubscriptionTransport(eventLoopGroup: eventLoopGroup)
let midnight = try Midnight(
    network: .preview,
    subscriptionTransport: transport
)

// Later, before exit:
try eventLoopGroup.syncShutdownGracefully()
```

Only a `complete` message from the server ends the loop without an error. A refused
upgrade, a closed connection, a message over the size limit (16 MiB) or JSON nested
more than 128 levels deep throws. The transport does not reconnect. When your loop
falls behind, it stops reading from the server until the loop catches up.

### Error handling

Both queries and subscriptions surface GraphQL errors as
``MidnightError/graphQLErrors(errors:data:)``. HTTP-level failures surface as
``MidnightError/httpStatus(code:body:)``. Connection-level WebSocket failures
surface as ``MidnightError/webSocket(_:)``.

For a subscription, an `error` frame from the server finishes the stream
with `graphQLErrors`; a clean server-side `complete` finishes the stream
without throwing.

### Testing

Inject ``ClosureGraphQLHTTPTransport`` and ``ClosureGraphQLSubscriptionTransport``
to drive both seams from tests:

```swift
let http = ClosureGraphQLHTTPTransport { _, _, _ in
    Data(#"{"data":{"block":{"height":42,"hash":"x"}}}"#.utf8)
}
let ws = ClosureGraphQLSubscriptionTransport { _, _, _, continuation in
    continuation.yield(Data(#"{"data":{"block":{"height":1,"hash":"a"}}}"#.utf8))
    continuation.finish()
}
let midnight = try Midnight(
    network: .preview,
    projectId: "fake",
    httpTransport: http,
    subscriptionTransport: ws
)
```

## Topics

### Creating a client

- ``Midnight``
- ``MidnightNetwork``

### GraphQL operation models

- ``GraphQLOperation``
- ``GraphQLResponse``
- ``GraphQLValue``
- ``GraphQLError``
- ``MidnightError``

### HTTP transport

- ``GraphQLHTTPTransport``
- ``URLSessionGraphQLHTTPTransport``
- ``ClosureGraphQLHTTPTransport``

### Subscription transport

- ``GraphQLSubscriptionTransport``
- ``NIOWebSocketSubscriptionTransport``
- ``ClosureGraphQLSubscriptionTransport``
- ``GraphQLTransportWSMessage``
