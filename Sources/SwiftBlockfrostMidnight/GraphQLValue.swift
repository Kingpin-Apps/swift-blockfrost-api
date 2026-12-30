import Foundation

/// A JSON-compatible value used for GraphQL operation variables.
///
/// `GraphQLValue` lets you build the `variables` payload of a GraphQL
/// operation without falling back to `Any`, while still expressing the full
/// JSON range:
///
/// ```swift
/// let vars: [String: GraphQLValue] = [
///     "first": 10,
///     "filter": ["status": "ACTIVE", "tags": ["a", "b"]],
///     "cursor": .null
/// ]
/// ```
///
/// All of `ExpressibleByStringLiteral`, `ExpressibleByIntegerLiteral`,
/// `ExpressibleByFloatLiteral`, `ExpressibleByBooleanLiteral`,
/// `ExpressibleByArrayLiteral`, `ExpressibleByDictionaryLiteral`, and
/// `ExpressibleByNilLiteral` are implemented, so most call sites use literals
/// directly.
public enum GraphQLValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([GraphQLValue])
    case object([String: GraphQLValue])
}

extension GraphQLValue: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let values):
            try container.encode(values)
        case .object(let dict):
            try container.encode(dict)
        }
    }
}

extension GraphQLValue: Decodable {
    public init(from decoder: Decoder) throws {
        guard decoder.codingPath.count <= maximumJSONDepth else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "JSON is nested more than \(maximumJSONDepth) levels deep."
            ))
        }
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([GraphQLValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: GraphQLValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Value is not a JSON-compatible scalar, array, or object."
            )
        }
    }
}

extension GraphQLValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension GraphQLValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension GraphQLValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(value) }
}

extension GraphQLValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}

extension GraphQLValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension GraphQLValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: GraphQLValue...) { self = .array(elements) }
}

extension GraphQLValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, GraphQLValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}
