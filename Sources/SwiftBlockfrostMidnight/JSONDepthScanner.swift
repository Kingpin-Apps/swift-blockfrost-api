import Foundation

/// Counts how deeply JSON arrays and objects are nested, without decoding them.
struct JSONDepthScanner: Sendable {
    let limit: Int
    private var depth = 0
    private var inString = false
    private var escaped = false

    init(limit: Int) { self.limit = limit }

    /// Reads the next bytes. Returns `false` once the nesting passes the limit.
    mutating func accepts(_ bytes: some Sequence<UInt8>) -> Bool {
        for byte in bytes {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                if depth > limit { return false }
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
            default: break
            }
        }
        return true
    }
}

/// The deepest nesting of arrays and objects accepted in JSON from the server.
/// Decoding deeper JSON could exhaust the thread's stack.
let maximumJSONDepth = 128

/// Throws when `data` is nested deeper than ``maximumJSONDepth``.
func checkJSONDepth(_ data: Data) throws {
    var scanner = JSONDepthScanner(limit: maximumJSONDepth)
    guard scanner.accepts(data) else {
        throw MidnightError.invalidResponse("JSON is nested more than \(maximumJSONDepth) levels deep.")
    }
}
