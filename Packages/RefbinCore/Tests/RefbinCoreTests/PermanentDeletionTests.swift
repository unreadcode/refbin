import Foundation
import Testing
@testable import RefbinCore

/// Stands in for Touch ID / password confirmation, so no test ever waits on a prompt.
private actor MockAuthorizer: DeletionAuthorizer {
    let answer: DeletionAuthorization
    private(set) var requests: [DeletionRequest] = []
    init(_ answer: DeletionAuthorization) { self.answer = answer }
    func authorize(_ request: DeletionRequest) async -> DeletionAuthorization {
        requests.append(request)
        return answer
    }
}

@Suite(.serialized) struct PermanentDeletionTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let outside: TemporaryDirectory
    let session: LibrarySession
    let token = "test-token"

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        outside = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
    }

    private func indexed(_ count: Int) async throws -> [Asset] {
        await session.start()
        await session.rescan()
        #expect(await eventually { (try? await session.assets(matching: AssetQuery()).count) == count })
        return try await session.assets(matching: AssetQuery(sort: .nameAscending))
    }

    private func call(_ authorizer: (any DeletionAuthorizer)?, ids: [Any], agent: String = "refbin-mcp/0.1.0")
        async throws -> (Int, [String: Any]) {
        let session = self.session
        let api = RefbinRESTAPI(applicationVersion: "1", buildVersion: "1", authorizer: authorizer) { session }
        let server = APIServer()
        let port = try await server.start(APIServerConfiguration(port: 0, token: token)) { await api.handle($0) }
        defer { server.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/item/deletePermanently")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["itemIds": ids])
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0,
                (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    @Test func refusalsDeleteNothing() async throws {
        let file = try root.writePNG("a.png")
        let id = try #require(try await indexed(1)[0].id)
        defer { Task { [session] in await session.stop() } }

        for (answer, status, reason) in [(DeletionAuthorization.denied, 403, "denied"), (.timedOut, 403, "timeout"),
                                         (.unavailable("no password"), 503, "unavailable")] {
            let (code, body) = try await call(MockAuthorizer(answer), ids: [String(id)])
            #expect(code == status && body["reason"] as? String == reason)
            #expect((body["message"] as? String)?.contains("Nothing was deleted") == true)
        }
        // No authorizer (tests, other hosts): the endpoint is unavailable, never unguarded.
        #expect(try await call(nil, ids: [String(id)]).0 == 501)
        // Bad requests.
        #expect(try await call(MockAuthorizer(.approved), ids: []).0 == 400)
        #expect(try await call(MockAuthorizer(.approved), ids: Array(repeating: String(id), count: 501)).0 == 400)

        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try await session.assets(matching: AssetQuery()).count == 1)
    }

    @Test func approvedDeletionRemovesFilesThumbnailsAndRecords() async throws {
        let a = try root.writePNG("Shots/a.png")
        let b = try root.writePNG("Shots/b.png")
        let keep = try root.writePNG("keep.png")
        let assets = try await indexed(3)
        defer { Task { [session] in await session.stop() } }
        let ids = assets.filter { $0.fileName != "keep.png" }.compactMap(\.id)
        // One of them is already in Refbin's trash: it can still be deleted for good.
        try await session.moveToTrash([ids[1]])
        let thumbnails = try await [session.thumbnailFile(for: ids[0], size: .small), session.thumbnailFile(for: ids[0])]
        #expect(thumbnails.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        let authorizer = MockAuthorizer(.approved)
        let (code, body) = try await call(authorizer, ids: ids.map(String.init), agent: "curl/8")
        #expect(code == 200)
        #expect(Set((body["data"] as? [String: Any])?["deleted"] as? [String] ?? []) == Set(ids.map(String.init)))
        #expect(await authorizer.requests == [DeletionRequest(count: 2, sampleNames: ["a.png", "b.png"], requester: .otherApp)])

        #expect(!FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(thumbnails.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(try await session.assets(matching: AssetQuery(scope: .all)).map(\.fileName) == ["keep.png"])
        #expect(try await session.assets(matching: AssetQuery(scope: .trash)).isEmpty)
    }

    @Test func foreignIDsAreRefusedBeforeAsking() async throws {
        let file = try root.writePNG("a.png")
        let id = try #require(try await indexed(1)[0].id)
        defer { Task { [session] in await session.stop() } }
        let authorizer = MockAuthorizer(.approved)
        let (code, body) = try await call(authorizer, ids: [String(id), "424242"])
        #expect(code == 404 && (body["message"] as? String)?.contains("424242") == true)
        #expect(await authorizer.requests.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try await call(authorizer, ids: ["not-an-id"]).0 == 400)
    }

    /// A symlink is removed itself; the file it points to, outside the library, is untouched.
    /// (The scanner skips links, but a record can still point at a path that became one.)
    @Test func symlinksAreUnlinkedNotFollowed() async throws {
        let target = try outside.writePNG("original.png")
        let link = root.url.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let real = try root.writePNG("real.png")
        let assets = try await indexed(1) + [Asset(id: 77, relativePath: "link.png", fileName: "link.png", fileExtension: "png",
                                                  kind: .image, folderID: nil, fileSize: 1, fileModifiedAt: .now)]
        defer { Task { [session] in await session.stop() } }

        let result = try await session.deletePermanently(assets)
        #expect(result.deleted.count == 2 && result.failed.isEmpty)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(!FileManager.default.fileExists(atPath: real.path))
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    /// An item reached through a symlinked folder that leads out of the library is refused.
    @Test func filesOutsideTheLibraryAreRefused() async throws {
        let target = try outside.writePNG("Elsewhere/x.png")
        try FileManager.default.createSymbolicLink(at: root.url.appendingPathComponent("Linked"),
                                                   withDestinationURL: target.deletingLastPathComponent())
        await session.start()
        defer { Task { [session] in await session.stop() } }
        let asset = Asset(id: 99, relativePath: "Linked/x.png", fileName: "x.png", fileExtension: "png",
                          kind: .image, folderID: nil, fileSize: 1, fileModifiedAt: .now)
        let escaping = try await session.deletePermanently([asset])
        #expect(escaping.deleted.isEmpty && escaping.failed[99] != nil)
        var dotted = asset
        dotted.relativePath = "../\(outside.url.lastPathComponent)/Elsewhere/x.png"
        #expect(try await session.deletePermanently([dotted]).failed[99] != nil)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }
}
