import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
