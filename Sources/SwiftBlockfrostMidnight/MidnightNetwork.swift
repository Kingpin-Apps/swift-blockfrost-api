import Foundation

/// A Midnight network supported by Blockfrost.
///
/// Each case maps to the three Midnight service URLs documented by Blockfrost:
/// the GraphQL Indexer over HTTP, the GraphQL subscriptions endpoint over
/// WebSocket, and the JSON-RPC node endpoint. Make sure the network matches
/// the network your Midnight project ID was issued for.
public enum MidnightNetwork: Sendable, CaseIterable {
    case mainnet
    case preprod
    case preview

    /// The path component used in Midnight Blockfrost URLs (e.g. `mainnet`).
    public var slug: String {
        switch self {
        case .mainnet: return "mainnet"
        case .preprod: return "preprod"
        case .preview: return "preview"
        }
    }

    /// HTTP URL of the Midnight Indexer GraphQL endpoint.
    ///
    /// Use this for GraphQL queries and mutations.
    public var indexerHTTPURL: URL {
        URL(string: "https://midnight-\(slug).blockfrost.io/api/v0")!
    }

    /// WebSocket URL of the Midnight Indexer GraphQL subscriptions endpoint.
    public var indexerWebSocketURL: URL {
        URL(string: "wss://midnight-\(slug).blockfrost.io/api/v0/ws")!
    }

    /// HTTP URL of the Midnight Node JSON-RPC endpoint.
    ///
    /// Not used by ``Midnight`` itself — exposed for callers who want to talk
    /// to the node directly.
    public var nodeRPCURL: URL {
        URL(string: "https://rpc.midnight-\(slug).blockfrost.io")!
    }
}
