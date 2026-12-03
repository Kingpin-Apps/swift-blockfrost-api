import Foundation

/// A hosted service that serves the Blockfrost API.
///
/// Blockfrost.io is shutting down: preview closes 2026-12-15, preprod 2026-12-30 and
/// mainnet 2027-01-31. These providers serve the same `/api/v0` paths and accept the
/// same `Project_id` header, so the generated ``Client`` works with them unchanged.
///
/// Each provider leaves out some Blockfrost endpoints:
///
/// - ``demeter``: no mempool, `/metrics`, IPFS or NutLink. Rate-limit (429) and auth
///   (401) errors come back with an empty body.
/// - ``iagonInsight``: no IPFS, NutLink or `/metrics`, and no preview network.
/// - ``nexus``: no `/accounts/{stake_address}`; pool history is unavailable; the
///   mempool shows only transactions submitted through Nexus. Each key is tied to one
///   network.
public enum BlockfrostProvider: String, Sendable, CaseIterable, Codable {
    /// Blockfrost.io itself. Closing; see the type documentation.
    case blockfrost
    /// Demeter by TxPipe, backed by Dolos (`*.blockfrost-m1.dmtr.host`).
    case demeter
    /// Iagon Insight (`*.insight.iagon.com`). Mainnet and preprod only.
    case iagonInsight
    /// GeroWallet Nexus (`nexus.gerowallet.io`). One host for every network.
    case nexus

    /// A human-readable name.
    public var displayName: String {
        switch self {
        case .blockfrost: return "Blockfrost"
        case .demeter: return "Demeter"
        case .iagonInsight: return "Iagon Insight"
        case .nexus: return "Nexus"
        }
    }

    /// The networks this provider serves.
    public var supportedNetworks: [Network] {
        switch self {
        case .iagonInsight: return [.mainnet, .preprod]
        default: return [.mainnet, .preprod, .preview]
        }
    }

    /// The base URL of the provider's Blockfrost-compatible API for `network`.
    ///
    /// - Throws: ``BlockfrostAPIError/unsupportedNetwork(_:)`` if the provider does not
    ///   serve `network`.
    public func baseURL(for network: Network) throws -> URL {
        let string: String
        switch (self, network) {
        case (.blockfrost, _):
            return try network.url()
        case (.demeter, _):
            string = "https://\(network.demeterName).blockfrost-m1.dmtr.host/api/v0"
        case (.iagonInsight, .mainnet):
            string = "https://mainnet.insight.iagon.com/api/v0"
        case (.iagonInsight, .preprod):
            string = "https://preprod.insight.iagon.com/api/v0"
        case (.iagonInsight, .preview):
            throw BlockfrostAPIError.unsupportedNetwork("Iagon Insight does not serve the preview network.")
        case (.nexus, _):
            string = "https://nexus.gerowallet.io/api/v0"
        }
        guard let url = URL(string: string) else {
            throw BlockfrostAPIError.invalidBasePath("Invalid base path: \(string)")
        }
        return url
    }
}

extension Network {
    fileprivate var demeterName: String {
        switch self {
        case .mainnet: return "cardano-mainnet"
        case .preprod: return "cardano-preprod"
        case .preview: return "cardano-preview"
        }
    }
}
