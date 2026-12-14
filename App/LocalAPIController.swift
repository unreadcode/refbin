import Foundation
import Observation
import RefbinCore

/// Runs the Refbin Local REST API and keeps its settings.
@MainActor
@Observable
final class LocalAPIController {
    enum Status: Equatable {
        case off
        case starting
        case running(port: UInt16)
        case portInUse(port: UInt16, byRefbin: Bool)
        case failed(String)
    }

    static let defaultPort = 42800

    var isEnabled: Bool = UserDefaults.standard.bool(forKey: "apiEnabled") {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "apiEnabled") }
    }
    var customPort: Int = {
        let stored = UserDefaults.standard.integer(forKey: "apiPort")
        return (1024...65535).contains(stored) ? stored : LocalAPIController.defaultPort
    }() {
        didSet {
            let clamped = min(max(customPort, 1024), 65535)
            if clamped != customPort { customPort = clamped; return }
            UserDefaults.standard.set(customPort, forKey: "apiPort")
        }
    }
    var requireToken: Bool = UserDefaults.standard.object(forKey: "apiRequireToken") as? Bool ?? true {
        didSet { UserDefaults.standard.set(requireToken, forKey: "apiRequireToken") }
    }
    private(set) var token: String = ""
    private(set) var status: Status = .off

    @ObservationIgnored private let server = APIServer()
    /// Touch ID / Mac password confirmation for `item/deletePermanently`.
    @ObservationIgnored private let authorizer = LocalAuthenticationAuthorizer()
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var runningConfiguration: APIServerConfiguration?
    @ObservationIgnored weak var model: AppModel?

    nonisolated init() {}

    var port: UInt16 { UInt16(clamping: customPort) }

    static var tokenURL: URL { RefbinPaths.applicationSupport.appendingPathComponent("LocalAPI/token") }
    /// Tells refbin-mcp (and other local tools) which port the API last ran on.
    static var endpointURL: URL { RefbinPaths.applicationSupport.appendingPathComponent("LocalAPI/endpoint.json") }

    /// The MCP server shipped inside the app.
    static var mcpHelperURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/refbin-mcp") }

    func attach(_ model: AppModel) {
        self.model = model
        token = (try? String(contentsOf: Self.tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if token.isEmpty { regenerateToken() }
        if isEnabled { Task { await apply() } }
    }

    /// (Re)starts or stops the server to match the settings. Several setting changes in a
    /// row (e.g. "Use Port …" flips two settings) collapse into one restart.
    func apply() async {
        applyTask?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            await self?.reconcile()
        }
        applyTask = task
        await task.value
    }

    private func reconcile() async {
        let configuration = APIServerConfiguration(port: port, token: token, requireToken: requireToken)
        if isEnabled, configuration == runningConfiguration, case .running = status { return }
        let previous = runningConfiguration
        server.stop()
        runningConfiguration = nil
        guard isEnabled else {
            status = .off
            return
        }
        status = .starting
        // Our own listener releases its port asynchronously; don't mistake it for a conflict.
        if previous?.port == configuration.port {
            for _ in 0..<40 where !PortProbe.canBind(configuration.port) { try? await Task.sleep(for: .milliseconds(25)) }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let api = RefbinRESTAPI(applicationVersion: version, buildVersion: build, authorizer: authorizer) { [weak model] in
            await MainActor.run { model?.session }
        }
        do {
            let port = try await server.start(configuration) { await api.handle($0) }
            runningConfiguration = configuration
            status = .running(port: port)
            Self.writeEndpoint(port: port)
        } catch let APIServer.StartError.portInUse(port, byRefbin) {
            // Let the port we just gave up become free, so "Use Port …" can suggest it.
            if let previous = previous?.port, previous != port {
                for _ in 0..<40 where !PortProbe.canBind(previous) { try? await Task.sleep(for: .milliseconds(25)) }
            }
            status = .portInUse(port: port, byRefbin: byRefbin)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        applyTask?.cancel()
        server.stop()
        runningConfiguration = nil
        status = .off
    }

    func regenerateToken() {
        token = APIServer.generateToken()
        let url = Self.tokenURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        if case .running = status { Task { await apply() } }
    }

    /// The first free port after the configured one, for the "Use Port …" button.
    func suggestedPort() -> UInt16? {
        let start = Int(port) + 1
        return (start...min(start + 200, 65535)).lazy.map { UInt16($0) }.first { PortProbe.canBind($0) }
    }

    /// The settings view's `onChange` handlers restart the server.
    func switchToPort(_ port: UInt16) {
        customPort = Int(port)
    }

    var baseURL: String { "http://localhost:\(port)/api/v1" }

    private static func writeEndpoint(port: UInt16) {
        let object: [String: Any] = ["port": Int(port), "baseURL": "http://127.0.0.1:\(port)/api/v1", "pid": Int(getpid())]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: endpointURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: endpointURL, options: .atomic)
    }

    // MARK: - MCP client configuration

    /// `mcpServers` JSON understood by Claude Desktop, Cursor and most MCP clients. The token
    /// is not included: refbin-mcp reads it from Refbin, so it never ends up in other apps' files.
    static func mcpJSON(helper: URL = mcpHelperURL) -> String {
        let object: [String: Any] = ["mcpServers": ["refbin": ["command": helper.path, "args": [String]()]]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func claudeCodeCommand(helper: URL = mcpHelperURL) -> String {
        "claude mcp add --scope user refbin -- " + shellQuoted(helper.path)
    }

    static func codexTOML(helper: URL = mcpHelperURL) -> String {
        let escaped = helper.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[mcp_servers.refbin]\ncommand = \"\(escaped)\"\n"
    }

    private static func shellQuoted(_ path: String) -> String {
        path.allSatisfy { $0.isLetter || $0.isNumber || "/._-+".contains($0) } ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
