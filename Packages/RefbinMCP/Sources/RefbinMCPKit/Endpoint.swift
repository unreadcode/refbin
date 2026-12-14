import Foundation

/// Where Refbin's Local REST API is and how to authenticate.
///
/// Resolution order:
/// 1. `REFBIN_API_URL` / `REFBIN_API_TOKEN` environment variables (either may be set alone);
/// 2. `endpoint.json`, which Refbin writes while its API is running;
/// 3. Refbin's saved port setting (default 42800) and token file.
public struct Endpoint: Sendable, Equatable {
    /// Base URL ending in `/api/v1`.
    public var baseURL: URL
    public var token: String?
    /// Where the values came from, for error messages and `--print-config`.
    public var source: String

    public static let defaultPort = 42800
    static let bundleIdentifier = "org.refbin.Refbin"

    public init(baseURL: URL, token: String?, source: String) {
        self.baseURL = baseURL
        self.token = token
        self.source = source
    }

    /// `~/Library/Application Support/Refbin`, or `REFBIN_SUPPORT_DIR` (tests, portable setups).
    static func supportDirectory(_ environment: [String: String]) -> URL {
        if let custom = environment["REFBIN_SUPPORT_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Refbin", isDirectory: true)
    }

    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Endpoint {
        let support = supportDirectory(environment)
        let fileToken = (try? String(contentsOf: support.appendingPathComponent("LocalAPI/token"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let envToken = environment["REFBIN_API_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        let token = envToken ?? (fileToken?.isEmpty == false ? fileToken : nil)

        if let raw = environment["REFBIN_API_URL"], !raw.isEmpty {
            return Endpoint(baseURL: try normalize(raw), token: token, source: "REFBIN_API_URL")
        }
        if let data = try? Data(contentsOf: support.appendingPathComponent("LocalAPI/endpoint.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let port = object["port"] as? Int, (1...65535).contains(port) {
            return Endpoint(baseURL: try normalize("http://127.0.0.1:\(port)"), token: token, source: "endpoint.json")
        }
        let saved = UserDefaults(suiteName: bundleIdentifier)?.integer(forKey: "apiPort") ?? 0
        let port = (1024...65535).contains(saved) ? saved : defaultPort
        return Endpoint(baseURL: try normalize("http://127.0.0.1:\(port)"), token: token, source: "Refbin settings")
    }

    /// Accepts `http://127.0.0.1:42800`, `…/api` or `…/api/v1` and returns `…/api/v1`.
    /// Only loopback hosts are accepted, so the token never leaves this Mac.
    public static func normalize(_ raw: String) throws -> URL {
        guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)),
              components.scheme == "http", let host = components.host?.lowercased() else {
            throw RefbinMCPError.configuration("REFBIN_API_URL must look like http://127.0.0.1:42800.")
        }
        guard ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) else {
            throw RefbinMCPError.configuration("REFBIN_API_URL must point to this Mac (127.0.0.1 or localhost); the API token is never sent elsewhere.")
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/api/v1", "/api"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        components.path = path + "/api/v1"
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw RefbinMCPError.configuration("Invalid REFBIN_API_URL.") }
        return url
    }
}

public enum RefbinMCPError: Error, LocalizedError, Equatable {
    case configuration(String)
    /// Refbin isn't running, or its API is off.
    case unreachable(URL)
    case unauthorized
    case api(status: Int, message: String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case let .configuration(message): message
        case let .unreachable(url):
            "Refbin is not running, or its Local REST API is turned off (tried \(url.absoluteString)). "
                + "Open Refbin, then turn on Settings › Local REST API › Enable Local REST API. "
                + "If you changed the port, Refbin must be running so refbin-mcp can find it, or set REFBIN_API_URL."
        case .unauthorized:
            "Refbin rejected the API token. If you regenerated it, restart the AI client (or update REFBIN_API_TOKEN)."
        case let .api(status, message):
            status == 503 ? "\(message) Open a library in Refbin and try again." : message
        case let .invalidArgument(message): message
        }
    }
}
