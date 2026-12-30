![GitHub Workflow Status](https://github.com/Kingpin-Apps/swift-blockfrost-api/actions/workflows/swift.yml/badge.svg)

# SwiftBlockfrostAPI

Swift clients for the [Blockfrost.io](https://blockfrost.io) APIs:

- **`SwiftBlockfrostAPI`** — typed REST client for the **Cardano** API,
  generated from the official OpenAPI spec via
  [Swift OpenAPI Generator](https://github.com/apple/swift-openapi-generator).
- **`SwiftBlockfrostMidnight`** — GraphQL client for the **Midnight**
  Indexer (queries, mutations, subscriptions). HTTP via `URLSession`,
  WebSocket via [`swift-nio`](https://github.com/apple/swift-nio).

Both ship from this single package. Add only the products you need.

- Type-safe requests and responses
- Native Swift Concurrency (`async`/`await`) and `Sendable` conformance
- Mainnet, preprod, and preview network support, plus custom base URLs
- Project ID configuration via initializer or environment variable
- Pluggable transports for testing (mock or custom `URLSession` / WebSocket)

## Requirements

| Platform | Minimum version |
| -------- | --------------- |
| iOS      | 14.0            |
| macOS    | 13.0            |
| watchOS  | 7.0             |
| tvOS     | 14.0            |

- Swift 6.0+
- Xcode 16+

## Installation

### Swift Package Manager (Xcode)

In Xcode, choose **File ▸ Add Package Dependencies…** and enter:

```
https://github.com/Kingpin-Apps/swift-blockfrost-api.git
```

### Swift Package Manager (`Package.swift`)

```swift
dependencies: [
    .package(url: "https://github.com/Kingpin-Apps/swift-blockfrost-api.git", from: "0.4.0"),
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            // Cardano REST client
            .product(name: "SwiftBlockfrostAPI", package: "swift-blockfrost-api"),
            // Optional — Midnight GraphQL client (only if you need it)
            .product(name: "SwiftBlockfrostMidnight", package: "swift-blockfrost-api"),
        ]
    ),
]
```

Then `import SwiftBlockfrostAPI` (and/or `import SwiftBlockfrostMidnight`) in
your source files. The Cardano product has no extra dependencies; the
Midnight product pulls in `swift-nio` and `swift-nio-ssl` for its WebSocket
subscription transport.

## Blockfrost.io is shutting down

Blockfrost.io takes no new sign-ups. Its preview network closes 2026-12-15, preprod 2026-12-30 and mainnet 2027-01-31. Other providers serve the same API, and this client works with them unchanged:

```swift
let api = try Blockfrost(provider: .demeter, network: .preprod, projectId: "dmtr_...")
```

| `BlockfrostProvider` | Networks | Not served |
|---|---|---|
| `.demeter` (TxPipe, Dolos) | mainnet, preprod, preview | mempool, `/metrics`, IPFS, NutLink, webhooks |
| `.iagonInsight` | mainnet, preprod | IPFS, NutLink, `/metrics`; no preview |
| `.nexus` (GeroWallet) | mainnet, preprod, preview | `/accounts/{stake_address}`, pool history, webhooks |

For a self-hosted Dolos or Yaci Store, pass `basePath`. A key is then optional: with none, no `Project_id` header is sent.

## Getting a Project ID

Get a key from your provider for the network you want to target (mainnet, preprod, or preview). Make sure the key's network matches the `Network` value you pass to `Blockfrost`.

## Usage

### Creating a client

Pass the project ID directly:

```swift
import SwiftBlockfrostAPI

let api = try Blockfrost(
    network: .mainnet,
    projectId: "mainnet_xxxxxxxxxxxxxxxxxxxx"
)
```

Or load it from an environment variable (defaults to `BLOCKFROST_API_KEY`):

```swift
let api = try Blockfrost(network: .preprod)
```

You can also point at a self-hosted Blockfrost instance with a custom base path:

```swift
let api = try Blockfrost(
    network: .mainnet,
    projectId: "self_hosted",
    basePath: "https://blockfrost.example.internal/api/v0"
)
```

### Calling an endpoint

Every endpoint returns a generated response enum; switch on it (or use `try response.ok`) to get the typed body.

```swift
// Health check
let health = try await api.client.getHealth().ok.body.json
print("Healthy:", health.isHealthy)

// Latest epoch
let epoch = try await api.client.getEpochsLatest().ok.body.json
print("Epoch:", epoch.epoch, "fees:", epoch.fees)

// Latest block
let block = try await api.client.getBlocksLatest().ok.body.json
print("Block height:", block.height ?? 0)
```

### Handling responses

Each operation produces a response that distinguishes success from documented error codes. Use a `switch` for full coverage:

```swift
let response = try await api.client.getEpochsLatest()

switch response {
case .ok(let ok):
    let json = try ok.body.json
    print("Current epoch:", json.epoch)
case .badRequest(let err):
    print("Bad request:", try err.body.json)
case .unauthorized:
    print("Invalid project ID")
case .forbidden:
    print("Project ID is over its usage limit")
case .notFound:
    print("Resource not found")
case .undocumented(statusCode: let code, _):
    print("Unexpected status:", code)
default:
    break
}
```

### Exact ledger numbers

Ledger values decode without loss: protocol-parameter ratios, prices, voting
thresholds, pool margins and genesis `active_slots_coefficient` / `slot_length`
are `Decimal`; integer protocol and genesis parameters are `UInt64`; raw Plutus
cost models are `[String: [Int64]]`. Lovelace and token amounts stay the exact
digit strings Blockfrost sends.

```swift
let params = try await api.client.getEpochsLatestParameters().ok.body.json
let priceStep: Decimal? = params.priceStep  // 0.0000721, not a Double
let minFeeA: UInt64 = params.minFeeA
```

Transaction metadata, asset metadata, datums and native scripts are `LedgerJSON`.
`LedgerJSON` holds every integer up to 38 digits, and up to 2^128 − 1, exactly. A longer one becomes `.inexactNumber`, which refuses to encode. Read the CBOR form of the value when you need all its digits.

### Submitting a transaction

```swift
let cborBytes: [UInt8] = /* serialized transaction */
let response = try await api.client.postTxSubmit(
    body: .applicationCbor(HTTPBody(cborBytes))
)
let txHash = try response.ok.body.plainText
print("Submitted:", try await String(collecting: txHash, upTo: 1024))
```

### Testing with a mock transport

`Blockfrost` accepts a pre-built `Client`, so you can swap in an in-memory transport for unit tests:

```swift
let api = try Blockfrost(
    network: .mainnet,
    projectId: "fake-project-id",
    client: Client(
        serverURL: URL(string: "https://cardano-mainnet.blockfrost.io/api/v0")!,
        transport: MyMockTransport()
    )
)
```

## Untrusted Answers and Redirects

The default client sends requests through `GuardedTransport`. It:

- follows a redirect only on the same scheme, host and port, so your API key never reaches another server
- keeps no cache on disk or in memory
- throws for JSON nested more than 128 levels deep, which could otherwise exhaust the stack
- drops repeated `Content-Type` parameters, which would otherwise stop the process
- throws for a path value of `.` or `..`, which would change the route

A `Client` you build yourself does not get this by default. Give it `GuardedTransport()`, or `GuardedTransport(wrapping: yourTransport)` (your own transport then decides about redirects and caching).

## Midnight (`SwiftBlockfrostMidnight`)

Midnight uses GraphQL, not REST: queries and mutations are POSTed as JSON,
and subscriptions stream over WebSocket using the
[`graphql-transport-ws`](https://github.com/enisdenjo/graphql-ws/blob/master/PROTOCOL.md)
protocol. The `Midnight` client wraps both, plus exposes the JSON-RPC node
URL for callers who want to talk to the node directly.

### Creating a client

```swift
import SwiftBlockfrostMidnight

let midnight = try Midnight(
    network: .preview,
    projectId: "midnight_preview_xxxxxxxxxxxxxxxx"
)
```

The project ID can also be loaded from the `BLOCKFROST_MIDNIGHT_API_KEY`
environment variable (configurable via `environmentVariable:`). Use a
Midnight-specific project ID — the Cardano one will not authenticate.

### Running a query

```swift
struct LatestBlockData: Decodable, Sendable {
    let block: Block
    struct Block: Decodable, Sendable { let height: Int; let hash: String }
}

let latest = try await midnight.query(
    "query { block { height hash } }",
    as: LatestBlockData.self
)
print("Block height:", latest.block.height)
```

Variables are typed via `GraphQLValue`, which accepts Swift literals directly:

```swift
let result = try await midnight.query(
    "query Block($n: Int!) { block(height: $n) { hash } }",
    variables: ["n": 12345],
    as: BlockData.self
)
```

### Subscribing to live updates

`subscribe(...)` returns an `AsyncThrowingStream`. The connection is opened
on first iteration and torn down cleanly when the loop exits:

```swift
for try await frame in midnight.subscribe(
    "subscription { block { height hash } }",
    as: LatestBlockData.self
) {
    print("New block:", frame.block.height)
}
```

A subscription ends with an error when the server refuses the upgrade, closes the
connection, or sends a message over 16 MiB or JSON nested more than 128 levels deep.
Only a `complete` message from the server ends the loop without one. It does not
reconnect. When your loop falls behind, the transport stops reading from the server
until it catches up. `NIOWebSocketSubscriptionTransport(maximumMessageSize:handshakeTimeout:)`
changes the size limit and the 30-second limit on connecting.

The default WebSocket transport, `NIOWebSocketSubscriptionTransport`, opens
one fresh connection per subscription on NIO's shared event loop group. To use
your own group:

```swift
import NIOPosix

let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
let transport = NIOWebSocketSubscriptionTransport(eventLoopGroup: group)
let midnight = try Midnight(network: .preview, subscriptionTransport: transport)
// ...
try group.syncShutdownGracefully()
```

### Testing

Both transports are protocols. Drive them from tests with the supplied
closure-based mocks — no network access:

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

### Network URLs

`MidnightNetwork` exposes the three Blockfrost-hosted Midnight endpoints:

```swift
MidnightNetwork.mainnet.indexerHTTPURL       // https://midnight-mainnet.blockfrost.io/api/v0
MidnightNetwork.mainnet.indexerWebSocketURL  // wss://midnight-mainnet.blockfrost.io/api/v0/ws
MidnightNetwork.mainnet.nodeRPCURL           // https://rpc.midnight-mainnet.blockfrost.io
```

## Updating the OpenAPI spec

After replacing `Sources/SwiftBlockfrostAPI/openapi.yaml` with a fresh upstream copy, run `just exact-numbers`
(`python3 scripts/exact-numbers.py`). It idempotently re-applies the local patches: OpenAPI 3.0 nullability and the exact ledger number types above.

## Documentation

Generated DocC documentation is hosted on the [Swift Package Index](https://swiftpackageindex.com/Kingpin-Apps/swift-blockfrost-api/documentation/swiftblockfrostapi).

For the full list of available Cardano endpoints, request parameters, and response models, see the [Blockfrost OpenAPI spec](https://docs.blockfrost.io/) — every operation in the spec is exposed on `Blockfrost.client`. For Midnight, see the [Blockfrost Midnight API reference](https://docs.blockfrost.io/midnight/).

## License

This project is released under the MIT License. See [LICENSE](LICENSE) for details.
