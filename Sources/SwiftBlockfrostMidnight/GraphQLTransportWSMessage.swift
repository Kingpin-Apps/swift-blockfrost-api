import Foundation

/// Messages defined by the [graphql-transport-ws](https://github.com/enisdenjo/graphql-ws/blob/master/PROTOCOL.md)
/// subscription protocol.
///
/// Both client and server speak this protocol over a single WebSocket
/// connection (subprotocol `graphql-transport-ws`). Message identification is
/// by the string `type` field; `id` is a client-generated identifier scoping
/// `subscribe` / `next` / `complete` / `error` messages to a single operation.
public enum GraphQLTransportWSMessage: Sendable, Equatable {
    /// Client → server. Initiates the connection. Optional `payload` is a
    /// free-form JSON object — Midnight uses it to deliver auth.
    case connectionInit(payload: [String: GraphQLValue]?)
    /// Server → client. Acknowledges a successful `connection_init`.
    case connectionAck(payload: [String: GraphQLValue]?)
    /// Either direction. Liveness probe.
    case ping(payload: [String: GraphQLValue]?)
    /// Either direction. Reply to a `ping`.
    case pong(payload: [String: GraphQLValue]?)
    /// Client → server. Starts a new operation under the given `id`.
    case subscribe(id: String, payload: GraphQLOperation)
    /// Server → client. Carries one execution result for an operation.
    case next(id: String, payload: Data)
    /// Server → client. The operation produced an error before any execution
    /// result could be sent (e.g. validation failure).
    case error(id: String, payload: [GraphQLError])
    /// Either direction. Server uses it to signal the operation is done;
    /// client uses it to cancel an operation.
    case complete(id: String)
}

extension GraphQLTransportWSMessage {
    /// Encodes the message to a JSON `Data` payload suitable for sending as a
    /// WebSocket text frame.
    public func encode() throws -> Data {
        switch self {
        case .connectionInit(let payload):
            return try Self.encodeFrame(type: "connection_init", payload: payload)
        case .connectionAck(let payload):
            return try Self.encodeFrame(type: "connection_ack", payload: payload)
        case .ping(let payload):
            return try Self.encodeFrame(type: "ping", payload: payload)
        case .pong(let payload):
            return try Self.encodeFrame(type: "pong", payload: payload)
        case .subscribe(let id, let payload):
            return try Self.encodeSubscribe(id: id, operation: payload)
        case .next(let id, let payload):
            return try Self.encodeNext(id: id, payload: payload)
        case .error(let id, let payload):
            return try Self.encodeError(id: id, errors: payload)
        case .complete(let id):
            return try JSONSerialization.data(
                withJSONObject: ["type": "complete", "id": id],
                options: [.sortedKeys]
            )
        }
    }

    /// Decodes a JSON payload received as a WebSocket text frame.
    ///
    /// - Throws: ``MidnightError/invalidResponse(_:)`` when the frame does not have
    ///   the shape the protocol requires, or is nested more than 128 levels deep.
    public static func decode(_ data: Data) throws -> GraphQLTransportWSMessage {
        try checkJSONDepth(data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MidnightError.invalidResponse("graphql-transport-ws frame is not a JSON object.")
        }
        guard let type = object["type"] as? String else {
            throw MidnightError.invalidResponse("graphql-transport-ws frame is missing `type`.")
        }
        switch type {
        case "connection_init":
            return .connectionInit(payload: try decodePayload(object["payload"]))
        case "connection_ack":
            return .connectionAck(payload: try decodePayload(object["payload"]))
        case "ping":
            return .ping(payload: try decodePayload(object["payload"]))
        case "pong":
            return .pong(payload: try decodePayload(object["payload"]))
        case "subscribe":
            guard let id = object["id"] as? String else {
                throw MidnightError.invalidResponse("`subscribe` frame missing `id`.")
            }
            guard let payload = object["payload"] as? [String: Any] else {
                throw MidnightError.invalidResponse("`subscribe` frame `payload` is missing or not an object.")
            }
            let payloadData = try JSONSerialization.data(withJSONObject: payload)
            let operation = try JSONDecoder().decode(GraphQLOperation.self, from: payloadData)
            return .subscribe(id: id, payload: operation)
        case "next":
            guard let id = object["id"] as? String else {
                throw MidnightError.invalidResponse("`next` frame missing `id`.")
            }
            guard let payload = object["payload"] as? [String: Any] else {
                throw MidnightError.invalidResponse("`next` frame `payload` is missing or not an object.")
            }
            let payloadData = try JSONSerialization.data(withJSONObject: payload)
            return .next(id: id, payload: payloadData)
        case "error":
            guard let id = object["id"] as? String else {
                throw MidnightError.invalidResponse("`error` frame missing `id`.")
            }
            guard let array = object["payload"] as? [[String: Any]] else {
                throw MidnightError.invalidResponse("`error` frame `payload` is not an array.")
            }
            let payloadData = try JSONSerialization.data(withJSONObject: array)
            let errors = try JSONDecoder().decode([GraphQLError].self, from: payloadData)
            return .error(id: id, payload: errors)
        case "complete":
            guard let id = object["id"] as? String else {
                throw MidnightError.invalidResponse("`complete` frame missing `id`.")
            }
            return .complete(id: id)
        default:
            throw MidnightError.invalidResponse("Unknown graphql-transport-ws type: \(type)")
        }
    }

    private static func encodeFrame(
        type: String,
        payload: [String: GraphQLValue]?
    ) throws -> Data {
        var object: [String: Any] = ["type": type]
        if let payload {
            let payloadData = try JSONEncoder().encode(payload)
            object["payload"] = try JSONSerialization.jsonObject(with: payloadData)
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func encodeSubscribe(id: String, operation: GraphQLOperation) throws -> Data {
        let payloadData = try JSONEncoder().encode(operation)
        let payloadObject = try JSONSerialization.jsonObject(with: payloadData)
        let object: [String: Any] = [
            "type": "subscribe",
            "id": id,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func encodeNext(id: String, payload: Data) throws -> Data {
        let payloadObject = try JSONSerialization.jsonObject(with: payload)
        let object: [String: Any] = [
            "type": "next",
            "id": id,
            "payload": payloadObject
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func encodeError(id: String, errors: [GraphQLError]) throws -> Data {
        let errorsData = try JSONEncoder().encode(errors)
        let errorsObject = try JSONSerialization.jsonObject(with: errorsData)
        let object: [String: Any] = [
            "type": "error",
            "id": id,
            "payload": errorsObject
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func decodePayload(_ raw: Any?) throws -> [String: GraphQLValue]? {
        guard let raw, !(raw is NSNull) else { return nil }
        // JSONSerialization stops the process on anything but an array or object.
        guard let object = raw as? [String: Any] else {
            throw MidnightError.invalidResponse("The frame's `payload` is not an object.")
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode([String: GraphQLValue].self, from: data)
    }
}

extension GraphQLError: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKey.self)
        try container.encode(message, forKey: .message)
        try container.encodeIfPresent(locations, forKey: .locations)
        try container.encodeIfPresent(path, forKey: .path)
        try container.encodeIfPresent(extensions, forKey: .extensions)
    }

    private enum CodingKey: String, Swift.CodingKey {
        case message, locations, path, extensions
    }
}

extension GraphQLError.Location: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKey.self)
        try container.encode(line, forKey: .line)
        try container.encode(column, forKey: .column)
    }

    private enum CodingKey: String, Swift.CodingKey {
        case line, column
    }
}
