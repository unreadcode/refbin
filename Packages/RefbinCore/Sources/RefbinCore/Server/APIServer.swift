import Darwin
import Foundation
import Network

/// Configuration of the local API.
public struct APIServerConfiguration: Sendable, Equatable {
    public var port: UInt16
    /// Shared secret. Accepted as `Authorization: Bearer …`, `X-Refbin-Token: …` or `?token=…`.
    public var token: String
    public var requireToken: Bool

    public init(port: UInt16, token: String, requireToken: Bool = true) {
        self.port = port
        self.token = token
        self.requireToken = requireToken
    }
}

/// Minimal HTTP/1.1 server on Network.framework, reachable only from this Mac.
///
/// Security: binds to 127.0.0.1 only, refuses non-loopback peers, rejects requests whose
/// `Host` is not localhost (DNS-rebinding guard), checks the token in constant time, and
/// answers no CORS preflights so web pages cannot call it from a browser.
public final class APIServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    public enum StartError: LocalizedError, Equatable {
        /// `byRefbin`: another copy of Refbin answered on that port.
        case portInUse(UInt16, byRefbin: Bool)
        case listenerFailed(String)

        public var errorDescription: String? {
            switch self {
            case let .portInUse(port, true):
                String(localized: "Port \(String(port)) is already used by another copy of Refbin.", bundle: .module)
            case let .portInUse(port, false):
                String(localized: "Port \(String(port)) is already used by another program.", bundle: .module)
            case let .listenerFailed(reason):
                String(localized: "The local API could not start: \(reason)", bundle: .module)
            }
        }
    }

    private let queue = DispatchQueue(label: "org.refbin.api-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var configuration: APIServerConfiguration?
    private var handler: Handler?
    private var _state: State = .stopped
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public init() {}

    public var state: State {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// Starts listening. Checks the port first so a program already using it is reported
    /// instead of silently failing. Port 0 picks a free port (tests).
    public func start(_ configuration: APIServerConfiguration, handler: @escaping Handler) async throws -> UInt16 {
        stop()
        if configuration.port != 0, let occupant = await PortProbe.occupant(of: configuration.port) {
            throw StartError.portInUse(configuration.port, byRefbin: occupant == .refbin)
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback),
                                                     port: NWEndpoint.Port(rawValue: configuration.port) ?? .any)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw StartError.listenerFailed(error.localizedDescription)
        }

        install(listener, configuration, handler)

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = ResumeFlag()
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    let port = listener?.port?.rawValue ?? configuration.port
                    self?.setState(.running(port: port))
                    if resumed.claim() { continuation.resume(returning: port) }
                case let .failed(error):
                    self?.setState(.failed(error.localizedDescription))
                    listener?.cancel()
                    if resumed.claim() {
                        if case let .posix(code) = error, code == .EADDRINUSE {
                            continuation.resume(throwing: StartError.portInUse(configuration.port, byRefbin: false))
                        } else {
                            continuation.resume(throwing: StartError.listenerFailed(error.localizedDescription))
                        }
                    }
                case .cancelled:
                    self?.setState(.stopped)
                    if resumed.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
        }
        return port
    }

    public func stop() {
        lock.lock()
        let listener = self.listener
        let open = Array(connections.values)
        self.listener = nil
        connections = [:]
        handler = nil
        _state = .stopped
        lock.unlock()
        listener?.cancel()
        open.forEach { $0.cancel() }
    }

    private func install(_ listener: NWListener, _ configuration: APIServerConfiguration, _ handler: @escaping Handler) {
        lock.withLock {
            self.listener = listener
            self.configuration = configuration
            self.handler = handler
            _state = .starting
        }
    }

    private func current() -> (APIServerConfiguration, Handler)? {
        lock.withLock {
            guard let configuration, let handler else { return nil }
            return (configuration, handler)
        }
    }

    private func setState(_ state: State) {
        lock.lock()
        _state = state
        lock.unlock()
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard Self.isLoopback(connection.endpoint) else {
            connection.cancel()
            return
        }
        lock.lock()
        connections[ObjectIdentifier(connection)] = connection
        lock.unlock()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed, .cancelled:
                if let connection { self?.forget(connection) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, parser: HTTPRequestParser())
    }

    private func forget(_ connection: NWConnection) {
        lock.lock()
        connections[ObjectIdentifier(connection)] = nil
        lock.unlock()
    }

    private func receive(on connection: NWConnection, parser: HTTPRequestParser) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var parser = parser
            if let data, !data.isEmpty {
                switch parser.append(data) {
                case .needMore:
                    break
                case let .complete(request):
                    Task { await self.respond(to: request, on: connection) }
                    return
                case let .invalid(response):
                    self.send(response, on: connection)
                    return
                }
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, parser: parser)
            }
        }
    }

    private func respond(to request: HTTPRequest, on connection: NWConnection) async {
        guard let (configuration, handler) = current() else {
            send(.error(503, "The server is stopping."), on: connection)
            return
        }
        if let rejection = Self.gatekeep(request, configuration: configuration) {
            send(rejection, on: connection)
            return
        }
        send(await handler(request), on: connection)
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Policy

    /// Host check, preflight refusal and token check. `nil` = let the request through.
    static func gatekeep(_ request: HTTPRequest, configuration: APIServerConfiguration) -> HTTPResponse? {
        let host = (request.headers["host"] ?? "").lowercased()
        let hostName = host.hasPrefix("[") ? String(host.prefix { $0 != "]" }.dropFirst()) : String(host.split(separator: ":").first ?? "")
        guard ["localhost", "127.0.0.1", "::1"].contains(hostName) else {
            return .error(421, "Only requests addressed to localhost are accepted.")
        }
        if request.method == "OPTIONS" {
            return .error(403, "Cross-origin requests are not allowed.")
        }
        guard configuration.requireToken,
              !RefbinRESTAPI.publicPaths.contains(RefbinRESTAPI.canonicalPath(request.path)) else { return nil }
        let bearer = request.headers["authorization"].flatMap { value -> String? in
            let parts = value.split(separator: " ", maxSplits: 1)
            return parts.count == 2 && parts[0].lowercased() == "bearer" ? String(parts[1]) : nil
        }
        let presented = bearer ?? request.headers["x-refbin-token"] ?? request.query["token"]
        guard let presented, !configuration.token.isEmpty, constantTimeEqual(presented, configuration.token) else {
            return .error(401, "Missing or invalid API token.")
        }
        return nil
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var difference = UInt8(x.count == y.count ? 0 : 1)
        for index in 0..<max(x.count, y.count) {
            difference |= (index < x.count ? x[index] : 0) ^ (index < y.count ? y[index] : 0)
        }
        return difference == 0
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case let .ipv4(address): return address.isLoopback
        case let .ipv6(address): return address.isLoopback || address == .loopback
        case let .name(name, _): return name == "localhost"
        @unknown default: return false
        }
    }

    /// 32 random bytes, URL-safe base64.
    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class ResumeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Finds out whether a local TCP port is taken, and whether by another Refbin.
public enum PortProbe {
    public enum Occupant: Sendable, Equatable { case refbin, other }

    /// `nil` = free.
    public static func occupant(of port: UInt16) async -> Occupant? {
        guard !canBind(port) else { return nil }
        return await isRefbin(port) ? .refbin : .other
    }

    /// Tries to bind 127.0.0.1:port exclusively (no SO_REUSEADDR), then releases it.
    public static func canBind(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }

    /// Asks `/api/v1/application/info` whether Refbin is listening.
    static func isRefbin(_ port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/v1/application/info") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.setValue("localhost", forHTTPHeaderField: "Host")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, _) = try? await session.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return false }
        return ((json["data"] as? [String: Any])?["application"] as? String) == "Refbin"
    }
}
