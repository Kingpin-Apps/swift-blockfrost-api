import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The transport ``Blockfrost`` uses by default: another transport with checks on
/// what goes out and what comes back.
///
/// - A path value of `.` or `..` is refused, because URL handling would turn the
///   request into one for a different endpoint.
/// - A response `Content-Type` that repeats a parameter is cleaned, because
///   swift-openapi-runtime stops the process on it.
/// - A JSON response nested deeper than ``maximumJSONDepth`` throws, because
///   decoding it could exhaust the thread's stack.
/// - A redirect to another scheme, host or port is not followed, so the API key
///   stays with the server it was meant for. The call returns the redirect response.
///
/// Use it when you build a `Client` yourself; a `Client` you pass in does not get
/// these checks otherwise:
///
/// ```swift
/// let client = Client(serverURL: url, transport: GuardedTransport())
/// ```
public struct GuardedTransport: ClientTransport {
    /// The deepest nesting of arrays and objects accepted in a JSON response.
    public static let maximumJSONDepth = 128

    /// Why ``GuardedTransport`` refused a request or a response.
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// The request path has a segment equal to `.` or `..`.
        case unsafePath(String)
        /// The JSON response is nested deeper than ``GuardedTransport/maximumJSONDepth``.
        case jsonNestedTooDeeply(limit: Int)

        public var description: String {
            switch self {
            case .unsafePath(let path):
                return "The request path has a '.' or '..' segment: \(path)"
            case .jsonNestedTooDeeply(let limit):
                return "The JSON response is nested more than \(limit) levels deep."
            }
        }
    }

    private let base: any ClientTransport

    /// Creates a transport.
    /// - Parameter base: The transport that does the sending. `nil` uses
    ///   `URLSession` without a cache, refusing redirects to another server.
    public init(wrapping base: (any ClientTransport)? = nil) {
        self.base = base ?? URLSessionTransport(configuration: .init(session: SameOriginRedirects.session))
    }

    public func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        if let path = request.path, Self.hasDotSegment(path) {
            throw Failure.unsafePath(path)
        }
        var (response, responseBody) = try await base.send(
            request, body: body, baseURL: baseURL, operationID: operationID)

        let contentType = response.headerFields[.contentType]
        if let contentType {
            response.headerFields[.contentType] = Self.removingRepeatedParameters(contentType)
        }
        if let body = responseBody, contentType?.lowercased().contains("json") ?? true {
            responseBody = HTTPBody(
                DepthCheckedBody(base: body),
                length: body.length,
                iterationBehavior: body.iterationBehavior)
        }
        return (response, responseBody)
    }

    /// Whether a path segment (before the query) is `.` or `..`, plain or percent-encoded.
    static func hasDotSegment(_ path: String) -> Bool {
        path.prefix { $0 != "?" && $0 != "#" }
            .split(separator: "/")
            .contains { segment in
                let plain = segment.lowercased().replacingOccurrences(of: "%2e", with: ".")
                return plain == "." || plain == ".."
            }
    }

    /// `value` with only the first of any parameters whose names differ at most in case.
    ///
    /// The rest of the text stays as it is, spaces included: a generated client can
    /// compare the whole value with the one in its API description.
    static func removingRepeatedParameters(_ value: String) -> String {
        // Name the parameters the way swift-openapi-runtime does.
        let parts = value.split(separator: ";")
        var seen = Set<String>()
        let kept = parts.enumerated().filter { index, part in
            guard index > 0 else { return true }
            let name = part.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "=").first
            return seen.insert(name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "").inserted
        }
        return kept.count == parts.count ? value : kept.map(\.element).joined(separator: ";")
    }
}

/// Follows a redirect only when it stays on the same scheme, host and port, so an
/// API key never reaches another server.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
    /// One session for every client. It keeps no response cache: a cached answer
    /// would not be separated by API key.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
    }()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let origin = Self.origin(task.originalRequest?.url), origin == Self.origin(request.url) else {
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    private static func origin(_ url: URL?) -> [String]? {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        return [scheme, host, String(url.port ?? (scheme == "https" ? 443 : 80))]
    }
}

/// A JSON body that throws once its nesting passes the limit.
private struct DepthCheckedBody: AsyncSequence, Sendable {
    typealias Element = HTTPBody.ByteChunk

    let base: HTTPBody

    func makeAsyncIterator() -> Iterator { Iterator(base: base.makeAsyncIterator()) }

    struct Iterator: AsyncIteratorProtocol {
        var base: HTTPBody.AsyncIterator
        var scanner = JSONDepthScanner(limit: GuardedTransport.maximumJSONDepth)

        mutating func next() async throws -> HTTPBody.ByteChunk? {
            guard let chunk = try await base.next() else { return nil }
            guard scanner.accepts(chunk) else {
                throw GuardedTransport.Failure.jsonNestedTooDeeply(limit: scanner.limit)
            }
            return chunk
        }
    }
}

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
