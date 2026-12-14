import Foundation

/// A parsed HTTP/1.1 request. Header names are lowercased.
public struct HTTPRequest: Sendable {
    public var method: String
    /// Path without the query string, percent-decoded.
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    /// The body as a JSON object (`[:]` when empty).
    public func jsonBody() throws -> [String: Any] {
        guard !body.isEmpty else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw HTTPError.badRequest("The request body must be a JSON object.")
        }
        return object
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    /// Standard envelope: `{"status": "success", "data": …}`.
    public static func success(_ data: Any? = nil) -> HTTPResponse {
        var object: [String: Any] = ["status": "success"]
        if let data { object["data"] = data }
        return json(object)
    }

    /// Envelope around already-encoded JSON.
    public static func success(raw data: Data) -> HTTPResponse {
        HTTPResponse(headers: ["Content-Type": "application/json; charset=utf-8"],
                     body: Data(#"{"data":"#.utf8) + data + Data(#","status":"success"}"#.utf8))
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["status": "error", "message": message], status: status)
    }

    func serialized() -> Data {
        var headers = self.headers
        headers["Content-Length"] = String(body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        return Data(head.utf8) + body
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Payload Too Large"
        case 421: "Misdirected Request"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

/// Errors a handler can throw to produce a specific status.
public enum HTTPError: Error, Sendable {
    case badRequest(String)
    case notFound(String)
    case conflict(String)
    case unavailable(String)

    var response: HTTPResponse {
        switch self {
        case let .badRequest(message): .error(400, message)
        case let .notFound(message): .error(404, message)
        case let .conflict(message): .error(409, message)
        case let .unavailable(message): .error(503, message)
        }
    }
}

/// Incremental HTTP/1.1 request parser (Content-Length bodies; no chunked uploads).
struct HTTPRequestParser {
    static let maxHeaderBytes = 64 << 10
    static let maxBodyBytes = 32 << 20

    enum Outcome {
        case needMore
        case complete(HTTPRequest)
        case invalid(HTTPResponse)
    }

    private(set) var buffer = Data()

    mutating func append(_ data: Data) -> Outcome {
        buffer.append(data)
        return parse()
    }

    private func parse() -> Outcome {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > Self.maxHeaderBytes ? .invalid(.error(413, "Headers too large.")) : .needMore
        }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid(.error(400, "Headers are not UTF-8."))
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 2 else { return .invalid(.error(400, "Malformed request line.")) }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return .invalid(.error(400, "Chunked request bodies are not supported; send Content-Length."))
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid(.error(400, "Invalid Content-Length.")) }
        guard length <= Self.maxBodyBytes else { return .invalid(.error(413, "Request body too large.")) }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .needMore }
        let body = buffer[bodyStart..<(bodyStart + length)]

        let target = String(requestLine[1])
        let components = URLComponents(string: target.hasPrefix("/") ? "http://localhost" + target : target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = components?.path.removingPercentEncoding ?? components?.path ?? "/"

        return .complete(HTTPRequest(method: String(requestLine[0]).uppercased(), path: path.isEmpty ? "/" : path,
                                     query: query, headers: headers, body: Data(body)))
    }
}
