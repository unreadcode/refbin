import Darwin
import Foundation
import GRDB
import Testing
@testable import RefbinCore

// MARK: - HTTP parsing & policy

@Suite struct HTTPParsingTests {
    @Test func parsesRequestsIncrementally() {
        var parser = HTTPRequestParser()
        let raw = "POST /api/item/update?token=abc&x=%E4%B8%AD HTTP/1.1\r\nHost: localhost:42800\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\n{\"id\":\"42\"}"
        let bytes = Data(raw.utf8)
        guard case .needMore = parser.append(bytes.prefix(30)) else { Issue.record("expected needMore"); return }
        guard case .needMore = parser.append(bytes[30..<(bytes.count - 3)]) else { Issue.record("expected needMore"); return }
        guard case let .complete(request) = parser.append(bytes.suffix(3)) else { Issue.record("expected complete"); return }
        #expect(request.method == "POST")
        #expect(request.path == "/api/item/update")
        #expect(request.query == ["token": "abc", "x": "中"])
        #expect(request.headers["host"] == "localhost:42800")
        #expect((try? request.jsonBody()["id"] as? String) == "42")
    }

    @Test func rejectsChunkedAndOversizedBodies() {
        var chunked = HTTPRequestParser()
        guard case let .invalid(response) = chunked.append(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) else {
            Issue.record("expected invalid"); return
        }
        #expect(response.status == 400)
        var big = HTTPRequestParser()
        guard case let .invalid(tooLarge) = big.append(Data("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n".utf8)) else {
            Issue.record("expected invalid"); return
        }
        #expect(tooLarge.status == 413)
    }

    @Test func gatekeeperChecksHostTokenAndPreflight() {
        let config = APIServerConfiguration(port: 42800, token: "s3cret")
        func request(_ path: String = "/api/library/info", host: String = "localhost:42800", headers: [String: String] = [:],
                     query: [String: String] = [:], method: String = "GET") -> HTTPRequest {
            HTTPRequest(method: method, path: path, query: query, headers: headers.merging(["host": host]) { $1 })
        }
        #expect(APIServer.gatekeep(request(), configuration: config)?.status == 401)
        #expect(APIServer.gatekeep(request(headers: ["authorization": "Bearer s3cret"]), configuration: config) == nil)
        #expect(APIServer.gatekeep(request(headers: ["x-refbin-token": "s3cret"]), configuration: config) == nil)
        #expect(APIServer.gatekeep(request(query: ["token": "s3cret"]), configuration: config) == nil)
        #expect(APIServer.gatekeep(request(query: ["token": "s3cre"]), configuration: config)?.status == 401)
        #expect(APIServer.gatekeep(request(host: "127.0.0.1:42800", query: ["token": "s3cret"]), configuration: config) == nil)
        #expect(APIServer.gatekeep(request(host: "[::1]:42800", query: ["token": "s3cret"]), configuration: config) == nil)
        // DNS rebinding: a page on evil.example resolving to 127.0.0.1.
        #expect(APIServer.gatekeep(request(host: "evil.example:42800", query: ["token": "s3cret"]), configuration: config)?.status == 421)
        #expect(APIServer.gatekeep(request(method: "OPTIONS"), configuration: config)?.status == 403)
        // Version info is public.
        #expect(APIServer.gatekeep(request("/api/application/info"), configuration: config) == nil)
        #expect(APIServer.gatekeep(request(), configuration: APIServerConfiguration(port: 1, token: "", requireToken: false)) == nil)
        #expect(APIServer.constantTimeEqual("abc", "abc") && !APIServer.constantTimeEqual("abc", "abd") && !APIServer.constantTimeEqual("abc", "abcd"))
        #expect(APIServer.generateToken().count == 43)
    }
}

// MARK: - Port conflicts

/// Holds a listening socket on a free loopback port.
final class PortBlocker {
    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
                guard bind(fd, pointer, length) == 0, listen(fd, 4) == 0 else { return -1 }
                return getsockname(fd, pointer, &length)
            }
        }
        guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(fd) }
}

@Suite struct PortConflictTests {
    @Test func detectsAnOccupiedPort() async throws {
        let blocker = try PortBlocker()
        #expect(!PortProbe.canBind(blocker.port))
        #expect(await PortProbe.occupant(of: blocker.port) == .other)
        let server = APIServer()
        await #expect(throws: APIServer.StartError.portInUse(blocker.port, byRefbin: false)) {
            _ = try await server.start(APIServerConfiguration(port: blocker.port, token: "t")) { _ in .success() }
        }
        #expect(server.state == .stopped)
    }

    @Test func identifiesAnotherRefbin() async throws {
        let other = APIServer()
        let api = RefbinRESTAPI(applicationVersion: "9.9", buildVersion: "1") { nil }
        let port = try await other.start(APIServerConfiguration(port: 0, token: "x")) { await api.handle($0) }
        defer { other.stop() }
        #expect(await PortProbe.occupant(of: port) == .refbin)
        let message = APIServer.StartError.portInUse(port, byRefbin: false).errorDescription ?? ""
        #expect(message.contains("another program") && message.contains(String(port)))
    }
}

// MARK: - Local REST API end to end

@Suite(.serialized) struct RESTAPITests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let outside: TemporaryDirectory
    let session: LibrarySession
    let server = APIServer()
    let token = "test-token"

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        outside = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
    }

    private func start() async throws -> UInt16 {
        await session.start()
        let session = self.session
        let api = RefbinRESTAPI(applicationVersion: "0.5.0", buildVersion: "5") { session }
        return try await server.start(APIServerConfiguration(port: 0, token: token)) { await api.handle($0) }
    }

    private func call(_ port: UInt16, _ method: String, _ path: String, body: [String: Any]? = nil,
                      authorized: Bool = true) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if authorized { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    @Test func fullItemAndFolderWorkflow() async throws {
        let port = try await start()
        defer { server.stop(); Task { [session] in await session.stop() } }

        // Public version endpoint; everything else needs the token.
        let (infoStatus, appInfo) = try await call(port, "GET", "/api/application/info", authorized: false)
        #expect(infoStatus == 200 && (appInfo["data"] as? [String: Any])?["version"] as? String == "0.5.0")
        #expect(try await call(port, "GET", "/api/v1/library/info", authorized: false).0 == 401)
        #expect(try await call(port, "GET", "/api/nope").0 == 404)
        #expect(try await call(port, "GET", "/api/v2/item/list").0 == 404)
        #expect(try await call(port, "GET", "/api/item/update").0 == 405)

        // Folders.
        let (_, created) = try await call(port, "POST", "/api/v1/folder/create", body: ["folderName": "Refs"])
        let folderID = try #require((created["data"] as? [String: Any])?["id"] as? String)
        let (_, child) = try await call(port, "POST", "/api/folder/create", body: ["folderName": "UI", "parent": folderID])
        let childID = try #require((child["data"] as? [String: Any])?["id"] as? String)

        // addFromPath (copies; the source stays).
        let source = try outside.writePNG("shot.png", width: 120, height: 60)
        let (addStatus, added) = try await call(port, "POST", "/api/item/addFromPath", body: [
            "path": source.path, "name": "Hero Shot", "website": "https://example.com/a", "annotation": "first",
            "tags": ["ui", "hero"], "folderId": childID, "star": 4,
        ])
        #expect(addStatus == 200)
        let itemID = try #require(added["data"] as? String)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("Refs/UI/Hero Shot.png").path))

        // addFromPaths with one bad entry.
        let second = try outside.writePNG("b.png")
        let (_, batch) = try await call(port, "POST", "/api/item/addFromPaths", body: [
            "items": [["path": second.path, "tags": ["batch"]], ["path": "/nonexistent/x.png"]],
        ])
        let batchIDs = try #require(batch["data"] as? [Any])
        #expect(batchIDs.count == 2 && batchIDs[0] is String && batchIDs[1] is NSNull)
        #expect((batch["errors"] as? [String])?.count == 1)

        // addFromURL with a data: URL and with an http URL served locally.
        let png = try Data(contentsOf: second).base64EncodedString()
        let (_, fromData) = try await call(port, "POST", "/api/item/addFromURL", body: [
            "url": "data:image/png;base64,\(png)", "name": "pasted", "tags": ["clip"],
        ])
        #expect(fromData["data"] is String)
        let imageServer = APIServer()
        let imageData = try Data(contentsOf: source)
        let imagePort = try await imageServer.start(APIServerConfiguration(port: 0, token: "", requireToken: false)) { request in
            request.headers["x-check"] == "yes"
                ? HTTPResponse(headers: ["Content-Type": "image/png"], body: imageData) : .error(403, "header missing")
        }
        defer { imageServer.stop() }
        let (_, fromURLs) = try await call(port, "POST", "/api/item/addFromURLs", body: [
            "items": [["url": "http://127.0.0.1:\(imagePort)/pics/remote.png", "headers": ["X-Check": "yes"], "website": "https://site"]],
            "folderId": folderID,
        ])
        #expect((fromURLs["data"] as? [Any])?.first is String)

        // info / list (dimensions come from the background metadata pass).
        _ = try await eventually { try await session.asset(id: Int64(itemID)!)?.width != nil }
        let (_, info) = try await call(port, "GET", "/api/v1/item/info?id=\(itemID)")
        let item = try #require(info["data"] as? [String: Any])
        #expect(item["name"] as? String == "Hero Shot" && item["ext"] as? String == "png")
        #expect(item["tags"] as? [String] == ["hero", "ui"] && item["star"] as? Int == 4)
        #expect(item["url"] as? String == "https://example.com/a" && item["annotation"] as? String == "first")
        #expect(item["folders"] as? [String] == [childID] && item["width"] as? Int == 120)

        let (_, all) = try await call(port, "GET", "/api/item/list?limit=10")
        #expect((all["data"] as? [Any])?.count == 4)
        let (_, page) = try await call(port, "GET", "/api/item/list?limit=2&offset=3")
        #expect((page["data"] as? [Any])?.count == 1)
        let (_, tagged) = try await call(port, "GET", "/api/item/list?tags=hero,ui")
        #expect(((tagged["data"] as? [[String: Any]])?.map { $0["id"] as? String }) == [itemID])
        let (_, inFolder) = try await call(port, "GET", "/api/item/list?folders=\(folderID)")
        #expect((inFolder["data"] as? [Any])?.count == 2) // includes subfolders
        let (_, keyword) = try await call(port, "GET", "/api/item/list?keyword=pasted")
        #expect((keyword["data"] as? [Any])?.count == 1)

        // thumbnail: path, and raw bytes.
        let (_, thumb) = try await call(port, "GET", "/api/item/thumbnail?id=\(itemID)")
        let thumbPath = try #require(thumb["data"] as? String)
        #expect(FileManager.default.fileExists(atPath: thumbPath))
        var raw = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/item/thumbnail?id=\(itemID)&raw=1&token=\(token)")!)
        raw.httpMethod = "GET"
        let (rawData, rawResponse) = try await URLSession.shared.data(for: raw)
        #expect((rawResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/") == true)
        #expect(rawData.count > 100)

        // update.
        let (_, updated) = try await call(port, "POST", "/api/item/update", body: [
            "id": itemID, "tags": ["final"], "annotation": "second", "url": "", "star": 2,
        ])
        let after = try #require(updated["data"] as? [String: Any])
        #expect(after["tags"] as? [String] == ["final"] && after["annotation"] as? String == "second")
        #expect(after["url"] as? String == "" && after["star"] as? Int == 2)

        // folder rename keeps items reachable.
        let (renameStatus, renamed) = try await call(port, "POST", "/api/folder/rename", body: ["folderId": folderID, "newName": "References"])
        #expect(renameStatus == 200 && (renamed["data"] as? [String: Any])?["name"] as? String == "References")
        let moved = try #require(try await session.asset(id: Int64(itemID)!))
        #expect(moved.relativePath == "References/UI/Hero Shot.png")
        #expect(FileManager.default.fileExists(atPath: session.fileURL(for: moved).path))
        #expect(try await call(port, "POST", "/api/folder/rename", body: ["folderId": folderID, "newName": "a/b"]).0 == 400)
        let (_, folders) = try await call(port, "GET", "/api/folder/list")
        let tree = try #require(folders["data"] as? [[String: Any]])
        #expect(tree.first?["name"] as? String == "References")
        #expect((tree.first?["children"] as? [[String: Any]])?.first?["name"] as? String == "UI")

        // moveToTrash.
        #expect(try await call(port, "POST", "/api/item/moveToTrash", body: ["itemIds": [itemID]]).0 == 200)
        #expect(try await session.asset(id: Int64(itemID)!)?.isTrashed == true)

        // library info.
        let (_, library) = try await call(port, "GET", "/api/library/info")
        let data = try #require(library["data"] as? [String: Any])
        #expect((data["folders"] as? [Any])?.count == 1 && data["applicationVersion"] as? String == "0.5.0")
        #expect(((data["library"] as? [String: Any])?["path"] as? String) == session.rootURL.path)

        // Bad input.
        #expect(try await call(port, "GET", "/api/item/info?id=abc").0 == 400)
        #expect(try await call(port, "GET", "/api/item/info?id=999999").0 == 404)
        #expect(try await call(port, "POST", "/api/item/addFromPath", body: ["path": "relative.png"]).0 == 400)
    }

    @Test func reportsMissingLibrary() async throws {
        let api = RefbinRESTAPI(applicationVersion: "1", buildVersion: "1") { nil }
        let port = try await server.start(APIServerConfiguration(port: 0, token: token)) { await api.handle($0) }
        defer { server.stop() }
        let (status, json) = try await call(port, "GET", "/api/folder/list")
        #expect(status == 503 && json["status"] as? String == "error")
    }
}
