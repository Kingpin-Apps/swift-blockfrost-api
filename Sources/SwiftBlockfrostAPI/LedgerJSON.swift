import Foundation

/// Free-form JSON from the ledger (governance action descriptions, cost models,
/// datum JSON) with numbers kept exact.
///
/// Numbers decode as `Decimal` from the JSON text, so a 22-digit rational or
/// `UInt64.max` survives unchanged, where an untyped container would round it
/// through `Double`. Object key order is not preserved.
public indirect enum LedgerJSON: Sendable, Hashable, Codable {
    case object([String: LedgerJSON])
    case array([LedgerJSON])
    case string(String)
    case number(Decimal)
    case bool(Bool)
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Decimal.self) {
            self = .number(value)
        } else if let value = try? container.decode([LedgerJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: LedgerJSON].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Value is not JSON."
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// The member `key` of an object, or `nil`.
    public subscript(key: String) -> LedgerJSON? {
        if case .object(let members) = self { return members[key] }
        return nil
    }
}
