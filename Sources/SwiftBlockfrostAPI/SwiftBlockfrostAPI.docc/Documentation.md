# ``SwiftBlockfrostAPI``

A typed, async/await Swift client for the [Blockfrost.io](https://blockfrost.io) Cardano API.

## Overview

`SwiftBlockfrostAPI` is generated from the official Blockfrost OpenAPI specification using
[Swift OpenAPI Generator](https://github.com/apple/swift-openapi-generator). It exposes the
full Blockfrost REST surface — blocks, transactions, epochs, pools, assets, governance, IPFS,
and more — as strongly typed Swift methods on a single `Blockfrost` value.

The package supports mainnet, preprod, and preview networks out of the box, plus custom base
URLs for self-hosted instances. Authentication is handled automatically via a client
middleware that injects the configured project ID into every request.

### Quick start

Add the package to your project, then create a ``Blockfrost`` and call any operation on its
`client`:

```swift
import SwiftBlockfrostAPI

let api = try Blockfrost(
    network: .mainnet,
    projectId: "mainnet_xxxxxxxxxxxxxxxxxxxx"
)

let health = try await api.client.getHealth().ok.body.json
print("Healthy:", health.isHealthy)
```

### Configuring the project ID

The project ID can be supplied three ways, checked in this order:

1. Passed explicitly via the `projectId` parameter.
2. Read from an environment variable (defaults to `BLOCKFROST_API_KEY`, configurable via
   `environmentVariable`).
3. If neither is available, the initializer throws.

```swift
// 1. Explicit
let api = try Blockfrost(network: .mainnet, projectId: "mainnet_...")

// 2. Environment variable
let api = try Blockfrost(network: .preprod)

// 3. Custom env var
let api = try Blockfrost(network: .preview, environmentVariable: "MY_BLOCKFROST_KEY")
```

### Selecting a network

Use ``Network`` to pick the target Cardano network. The matching server URL is derived from
the generated OpenAPI spec.

```swift
try Blockfrost(network: .mainnet, projectId: "...")  // cardano-mainnet.blockfrost.io
try Blockfrost(network: .preprod, projectId: "...")  // cardano-preprod.blockfrost.io
try Blockfrost(network: .preview, projectId: "...")  // cardano-preview.blockfrost.io
```

To target a self-hosted Blockfrost instance, supply a `basePath` instead:

```swift
try Blockfrost(
    network: .mainnet,
    projectId: "self_hosted",
    basePath: "https://blockfrost.example.internal/api/v0"
)
```

### Making requests

Every operation on `Blockfrost.client` returns a response enum. The typical pattern is to
unwrap the success case with `try response.ok` and decode the JSON body:

```swift
let epoch = try await api.client.getEpochsLatest().ok.body.json
print("Epoch:", epoch.epoch)
```

For complete error handling, switch on the response to react to documented error statuses:

```swift
switch try await api.client.getEpochsLatest() {
case .ok(let ok):
    print("Epoch:", try ok.body.json.epoch)
case .unauthorized:
    print("Invalid project ID")
case .forbidden:
    print("Usage limit reached")
case .notFound:
    print("Not found")
case .undocumented(statusCode: let code, _):
    print("Unexpected status:", code)
default:
    break
}
```

### Testing

``Blockfrost/init(network:projectId:basePath:environmentVariable:client:)`` accepts a
pre-built `Client`, allowing you to inject a mock `ClientTransport` in unit tests:

```swift
let api = try Blockfrost(
    network: .mainnet,
    projectId: "fake-project-id",
    client: Client(
        serverURL: URL(string: "https://cardano-mainnet.blockfrost.io/api/v0")!,
        transport: MockTransport()
    )
)
```

## Topics

### Creating a client

- ``Blockfrost``
- ``Network``
