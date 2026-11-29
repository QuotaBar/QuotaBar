import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponse: Sendable {
    public let status: Int
    public let data: Data
    /// Where the request ended up after redirects — a console page that
    /// sends an expired session to its sign-in host says so only here.
    public var url: URL? = nil
    /// The response's headers, names as sent.
    public var headers: [String: String] = [:]

    /// A header by name, in any case.
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func json<T: Decodable>(_ type: T.Type, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ProviderError.badResponse
        }
    }

    /// Throws a normalized ProviderError for non-2xx statuses.
    public func requireOK() throws -> HTTPResponse {
        switch status {
        case 200...299: return self
        case 401, 403: throw ProviderError.unauthorized
        case 429: throw ProviderError.rateLimited
        default: throw ProviderError.http(status)
        }
    }
}

/// One request — method, URL, headers, body, timeout in seconds — sent the
/// way `HTTP.send` sends it: through the configured proxy, with transport
/// failures as `ProviderError.network`.
public typealias HTTPSend = @Sendable (
    _ method: String, _ url: URL, _ headers: [String: String], _ body: Data?, _ timeout: TimeInterval
) async throws -> HTTPResponse

public enum HTTP {
    private static let sessionLock = NSLock()
    nonisolated(unsafe) private static var currentSession = makeSession(proxy: nil)
    nonisolated(unsafe) private static var currentProxy = ""

    private static var session: URLSession {
        sessionLock.withLock { currentSession }
    }

    private static func makeSession(proxy: ProxySpec?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpCookieStorage = nil
        config.urlCache = nil
        if let proxy { config.connectionProxyDictionary = proxy.dictionary }
        return URLSession(configuration: config)
    }

    /// Routes every provider request through a proxy, after openusage:
    /// "http://host:port", "https://host:port" or "socks5://host:port".
    /// Empty or unparseable means direct. Returns whether the value was used.
    @discardableResult
    public static func configureProxy(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let spec = ProxySpec(trimmed)
        return sessionLock.withLock {
            guard trimmed != currentProxy else { return spec != nil || trimmed.isEmpty }
            currentProxy = trimmed
            currentSession = makeSession(proxy: spec)
            return spec != nil || trimmed.isEmpty
        }
    }

    /// The proxy set in QuotaBar, if one is.
    public static var configuredProxy: ProxySpec? {
        sessionLock.withLock { ProxySpec(currentProxy) }
    }

    /// `QUOTABAR_HTTP_LOG=<file>`: one line per request answered — time,
    /// method, host, path and status. Never the query, a header or a body,
    /// so never a credential. For counting what a feature asks of a server.
    private static let requestLog = ProcessInfo.processInfo.environment["QUOTABAR_HTTP_LOG"]
    private static let requestLogLock = NSLock()

    private static func logRequest(_ method: String, _ url: URL, status: Int) {
        guard let path = requestLog else { return }
        let line = "\(String(format: "%.3f", Date().timeIntervalSince1970)) \(method) \(url.host ?? "") \(url.path) \(status)\n"
        requestLogLock.withLock {
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }

    /// `timeout` is the request's own, which takes the place of the
    /// session's 20 seconds.
    public static func send(
        _ method: String,
        _ url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 20,
        followRedirects: Bool = true) async throws -> HTTPResponse
    {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        do {
            let (data, response) = followRedirects
                ? try await session.data(for: request)
                : try await session.data(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.badResponse
            }
            logRequest(method, url, status: http.statusCode)
            var headers: [String: String] = [:]
            for case let (name as String, value as String) in http.allHeaderFields { headers[name] = value }
            return HTTPResponse(status: http.statusCode, data: data, url: http.url, headers: headers)
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.network(error.localizedDescription)
        }
    }

    /// Stops at a redirect, so a credential never follows it to another host
    /// and the redirect itself is the answer.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// `send` as a value, for code that takes its transport as a parameter
    /// so a test can answer in its place.
    public static let live: HTTPSend = { method, url, headers, body, timeout in
        try await send(method, url, headers: headers, body: body, timeout: timeout)
    }

    public static func get(_ url: URL, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await send("GET", url, headers: headers)
    }

    public static func post(
        _ url: URL,
        headers: [String: String] = [:],
        jsonBody: String = "{}") async throws -> HTTPResponse
    {
        var headers = headers
        if headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/json"
        }
        return try await send("POST", url, headers: headers, body: Data(jsonBody.utf8))
    }
}

// MARK: - Lenient date parsing


/// A parsed proxy address.
public struct ProxySpec: Equatable, Sendable {
    public enum Kind: String, Sendable { case http, https, socks5 }
    public var kind: Kind
    public var host: String
    public var port: Int

    public init?(_ value: String) {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              let kind = Kind(rawValue: scheme == "socks" ? "socks5" : scheme),
              let host = url.host, !host.isEmpty
        else { return nil }
        self.kind = kind
        self.host = host
        self.port = url.port ?? (kind == .socks5 ? 1080 : 8080)
    }

    /// The proxy as a URL, the way command-line tools take it in
    /// `HTTPS_PROXY`.
    public var url: String { "\(kind.rawValue)://\(host):\(port)" }

    var dictionary: [AnyHashable: Any] {
        switch kind {
        case .socks5:
            return [
                kCFNetworkProxiesSOCKSEnable as String: 1,
                kCFNetworkProxiesSOCKSProxy as String: host,
                kCFNetworkProxiesSOCKSPort as String: port,
            ]
        case .http, .https:
            return [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: host,
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: host,
                kCFNetworkProxiesHTTPSPort as String: port,
            ]
        }
    }
}

/// The proxy macOS is set to use for HTTPS, as a URL, when it is a fixed
/// host and port; nil for a direct connection, or one decided by a PAC file.
public enum SystemProxy {
    public static func https() -> String? {
        #if os(macOS)
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return https(from: settings)
        #else
        return nil
        #endif
    }

    static func https(from settings: [String: Any]) -> String? {
        func fixed(_ enable: String, _ host: String, _ port: String, scheme: String) -> String? {
            guard (settings[enable] as? Int) == 1,
                  let name = settings[host] as? String, !name.isEmpty,
                  let number = settings[port] as? Int, number > 0
            else { return nil }
            return "\(scheme)://\(name):\(number)"
        }
        return fixed("HTTPSEnable", "HTTPSProxy", "HTTPSPort", scheme: "http")
            ?? fixed("HTTPEnable", "HTTPProxy", "HTTPPort", scheme: "http")
            ?? fixed("SOCKSEnable", "SOCKSProxy", "SOCKSPort", scheme: "socks5")
    }
}
