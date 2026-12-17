import Foundation
import MCP
import os

/// Who refbin-mcp is acting for: Refbin records it with every change, so the user can see
/// (and undo) what an AI assistant did. The client name arrives with MCP `initialize`.
public final class ClientIdentity: Sendable {
    /// One id per refbin-mcp process, grouping one conversation's changes.
    public let session = UUID().uuidString
    private let state = OSAllocatedUnfairLock<String?>(initialState: nil)

    public init() {}

    public var clientName: String? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// A small client for Refbin's Local REST API. Responses are decoded into MCP `Value`s so
/// they can be reshaped and returned to the model without extra model types.
public struct RefbinAPIClient: Sendable {
    public var endpoint: Endpoint
    public let identity: ClientIdentity
    private let session: URLSession

    public init(endpoint: Endpoint, identity: ClientIdentity = ClientIdentity()) {
        self.endpoint = endpoint
        self.identity = identity
        let configuration = URLSessionConfiguration.ephemeral
        // Long enough for a permanent deletion's password prompt (45 s in Refbin).
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 300
        configuration.connectionProxyDictionary = [:] // never route loopback traffic through a proxy
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    public func get(_ path: String, query: [String: String?] = [:]) async throws -> Value {
        var components = URLComponents(url: endpoint.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
            .sorted { $0.name < $1.name }
        components.queryItems = items.isEmpty ? nil : items
        return try await send(URLRequest(url: components.url!))
    }

    public func post(_ path: String, body: [String: Value]) async throws -> Value {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Value.object(body))
        return try await send(request)
    }

    /// Raw bytes (thumbnails).
    public func data(_ path: String, query: [String: String]) async throws -> Data {
        var components = URLComponents(url: endpoint.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await perform(URLRequest(url: components.url!))
        guard response.statusCode == 200 else { throw Self.error(status: response.statusCode, data: data) }
        return data
    }

    private func send(_ request: URLRequest) async throws -> Value {
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else { throw Self.error(status: response.statusCode, data: data) }
        let envelope = try? JSONDecoder().decode(Value.self, from: data)
        guard let object = envelope?.objectValue, object["status"]?.stringValue == "success" else {
            throw Self.error(status: response.statusCode, data: data)
        }
        return object["data"] ?? .null
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let token = endpoint.token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("refbin-mcp", forHTTPHeaderField: "User-Agent")
        request.setValue(identity.session, forHTTPHeaderField: "X-Refbin-Session")
        if let name = identity.clientName {
            // Header values must be visible ASCII; keep a readable name.
            let ascii = String(name.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 && $0.value < 0x7F }.prefix(80))
            if !ascii.isEmpty { request.setValue(ascii, forHTTPHeaderField: "X-Refbin-Client") }
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw RefbinMCPError.unreachable(endpoint.baseURL) }
            return (data, http)
        } catch let error as URLError where Self.isUnreachable(error) {
            throw RefbinMCPError.unreachable(endpoint.baseURL)
        }
    }

    static func isUnreachable(_ error: URLError) -> Bool {
        [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .timedOut, .notConnectedToInternet]
            .contains(error.code)
    }

    static func error(status: Int, data: Data) -> RefbinMCPError {
        if status == 401 { return .unauthorized }
        let message = (try? JSONDecoder().decode(Value.self, from: data))?.objectValue?["message"]?.stringValue
        return .api(status: status, message: message ?? "Refbin returned HTTP \(status).")
    }
}
