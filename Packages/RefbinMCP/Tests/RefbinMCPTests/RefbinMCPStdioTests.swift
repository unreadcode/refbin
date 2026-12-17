import Foundation
import Testing
@testable import RefbinCore
@testable import RefbinMCPKit

/// End-to-end: the real `refbin-mcp` binary over stdio, talking to a real Refbin REST API.
@Suite(.serialized) struct RefbinMCPStdioTests {
    static let expectedTools: Set<String> = [
        "search_assets", "find_similar_assets", "get_asset_info", "list_folders", "list_tags", "list_smart_folders",
        "import_from_path", "import_from_url", "create_folder", "update_asset", "update_assets", "move_to_trash", "delete_permanently",
    ]

    /// Every line on stdout must be a JSON-RPC 2.0 message: nothing else may ever go there.
    private func expectCleanStdout(_ mcp: MCPProcess) {
        for line in mcp.stdoutLines {
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            #expect(object?["jsonrpc"] as? String == "2.0", "Non-protocol output on stdout: \(line)")
        }
    }

    @Test func initializeAndListTools() async throws {
        // Verbose logging must still stay on stderr.
        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": "http://127.0.0.1:9", "REFBIN_MCP_LOG": "trace"])
        let initialized = try await mcp.initialize()
        let result = try #require(initialized["result"] as? [String: Any])
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "refbin")
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)

        let list = try await mcp.request("tools/list")
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == Self.expectedTools)
        // The only removals: the reversible trash, and permanent deletion behind the user's password.
        #expect(names.filter { $0.contains("delete") || $0.contains("remove") || $0.contains("trash") || $0.contains("empty") }
            == Set(["move_to_trash", "delete_permanently"]))
        let permanent = try #require(tools.first { $0["name"] as? String == "delete_permanently" })
        let description = permanent["description"] as? String ?? ""
        #expect(description.contains("IRREVERSIBLE") && description.contains("explicitly asked") && description.contains("Touch ID"))
        for tool in tools {
            let name = tool["name"] as? String ?? ""
            let annotations = tool["annotations"] as? [String: Any] ?? [:]
            let schema = tool["inputSchema"] as? [String: Any] ?? [:]
            #expect(schema["type"] as? String == "object", "\(name) schema")
            let readOnly = name.hasPrefix("search") || name.hasPrefix("find") || name.hasPrefix("get") || name.hasPrefix("list")
            #expect((annotations["readOnlyHint"] as? Bool ?? false) == readOnly, "\(name) readOnlyHint")
            #expect((annotations["destructiveHint"] as? Bool ?? false) == (name == "move_to_trash" || name == "delete_permanently"),
                    "\(name) destructiveHint")
        }
        #expect(mcp.stderrText.contains("Using http://127.0.0.1:9/api/v1"))
        expectCleanStdout(mcp)

        // Closing stdin ends the server.
        try mcp.closeInput()
        #expect(await eventually(timeout: .seconds(5)) { !mcp.process.isRunning })
        #expect(mcp.process.terminationStatus == 0)
    }

    /// Fast clients write `initialize`, `initialized` and `tools/list` at once; every request must be answered.
    @Test func answersMessagesSentInOneWrite() async throws {
        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": "http://127.0.0.1:9"])
        let (initID, initialize) = mcp.makeRequest("initialize", [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "t", "version": "1"],
        ])
        let (listID, list) = mcp.makeRequest("tools/list")
        let (callID, call) = mcp.makeRequest("tools/call", ["name": "list_tags", "arguments": [String: Any]()])
        try mcp.sendBatched([initialize, ["jsonrpc": "2.0", "method": "notifications/initialized"], list, call])
        _ = try await mcp.response(id: initID)
        let tools = try await mcp.response(id: listID)
        #expect(((tools["result"] as? [String: Any])?["tools"] as? [Any])?.count == Self.expectedTools.count)
        _ = try await mcp.response(id: callID)
        expectCleanStdout(mcp)
    }

    @Test func explainsWhenRefbinIsNotReachable() async throws {
        // Port 9 (discard) is never served on a Mac.
        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": "http://127.0.0.1:9"])
        _ = try await mcp.initialize()
        let result = try await mcp.callTool("search_assets", ["query": "poster"])
        #expect(result.isError)
        #expect(result.text.contains("Refbin is not running, or its Local REST API is turned off"))
        expectCleanStdout(mcp)
    }

    @Test func refusesTokensForOtherHosts() async throws {
        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": "http://example.com:42800", "REFBIN_API_TOKEN": "secret"])
        #expect(await eventually(timeout: .seconds(5)) { !mcp.process.isRunning })
        #expect(mcp.process.terminationStatus == 1)
        #expect(mcp.stderrText.contains("must point to this Mac"))
        #expect(mcp.stdoutLines.isEmpty)
    }

    @Test func safeCRUDWorkflow() async throws {
        let library = try LibraryFixture()
        try await library.start()
        defer { Task { await library.stop() } }

        // Two files already in the mounted folder.
        try library.root.writePNG("Posters/red.png", red: 0.9, green: 0.1, blue: 0.1)
        try library.root.writePNG("Posters/blue.png", red: 0.1, green: 0.2, blue: 0.9)
        _ = await library.session.rescan()
        #expect(await eventually { (try? await library.session.assets(matching: AssetQuery()).count) == 2 })
        // Inject analysis results only after the library's own metadata and analysis passes are
        // done; otherwise they would overwrite the test's OCR text, colours and feature prints.
        #expect(await eventually {
            (try? await library.session.assets(matching: AssetQuery()).allSatisfy {
                $0.metadataState != .pending && $0.analysisState.rawValue != 0
            }) == true
        })
        let existing = try await library.session.assets(matching: AssetQuery(sort: .nameAscending))
        let blueID = try #require(existing.first?.id), redID = try #require(existing.last?.id)
        try await library.storeAnalysis(redID, ocr: "SUMMER SALE", red: 0.9, green: 0.1, blue: 0.1, print: [1, 0, 0, 0])
        try await library.storeAnalysis(blueID, ocr: "", red: 0.1, green: 0.2, blue: 0.9, print: [0.95, 0.12, 0.05, 0])

        // A wrong token is reported clearly.
        let wrong = try MCPProcess(environment: ["REFBIN_API_URL": library.apiURL, "REFBIN_API_TOKEN": "nope"])
        _ = try await wrong.initialize()
        let rejected = try await wrong.callTool("list_folders")
        #expect(rejected.isError && rejected.text.contains("rejected the API token"))

        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": library.apiURL + "/api/v1", "REFBIN_API_TOKEN": library.token])
        _ = try await mcp.initialize()

        // Read: folders, search by OCR / colour / keyword.
        let folders = try await mcp.callJSON("list_folders")["folders"] as? [[String: Any]]
        let posters = try #require(folders?.first { $0["name"] as? String == "Posters" })
        #expect(posters["item_count"] as? Int == 2)
        let byOCR = try await mcp.callJSON("search_assets", ["ocr_text": "summer"])
        #expect((byOCR["items"] as? [[String: Any]])?.map { $0["name"] as? String } == ["red.png"])
        let byColor = try await mcp.callJSON("search_assets", ["color": "#1E3AE6"])
        #expect((byColor["items"] as? [[String: Any]])?.map { $0["name"] as? String } == ["blue.png"])
        let byKeyword = try await mcp.callJSON("search_assets", ["query": "sale"]) // OCR text is part of the keyword index
        #expect(byKeyword["count"] as? Int == 1)

        // Similar images.
        let similar = try await mcp.callJSON("find_similar_assets", ["id": String(redID)])
        #expect((similar["items"] as? [[String: Any]])?.first?["id"] as? String == String(blueID))

        // Create: folder, then import a file from outside into it with metadata.
        let created = try await mcp.callJSON("create_folder", ["name": "Moodboard"])
        let folderID = try #require((created["folder"] as? [String: Any])?["id"] as? String)
        let source = try library.outside.writePNG("hero.png", red: 0.2, green: 0.7, blue: 0.3, width: 120, height: 90)
        let imported = try await mcp.callJSON("import_from_path", [
            "paths": [source.path, "/nonexistent/missing.png"], "folder_id": folderID,
            "tags": ["hero", "green"], "rating": 4, "note": "from MCP", "source_url": "https://example.com/hero",
        ])
        #expect(imported["imported"] as? Int == 1)
        let results = try #require(imported["results"] as? [[String: Any]])
        let heroID = try #require(results.first?["id"] as? String)
        #expect(results.last?["error"] != nil)
        #expect(FileManager.default.fileExists(atPath: source.path)) // the original is left alone

        // Read it back, with a thumbnail image.
        #expect(await eventually { (try? await library.session.asset(id: Int64(heroID)!))?.width != nil })
        let info = try await mcp.callTool("get_asset_info", ["id": heroID, "include_thumbnail": true])
        #expect(!info.isError)
        let details = try #require(try JSONSerialization.jsonObject(with: Data(info.text.utf8)) as? [String: Any])
        #expect(details["name"] as? String == "hero.png" && details["rating"] as? Int == 4)
        #expect(details["tags"] as? [String] == ["green", "hero"] && details["note"] as? String == "from MCP")
        #expect(details["source_url"] as? String == "https://example.com/hero" && details["folder_id"] as? String == folderID)
        #expect(details["dimensions"] as? String == "120×90")
        let filePath = try #require(details["file_path"] as? String)
        #expect(FileManager.default.fileExists(atPath: filePath))
        #expect(URL(fileURLWithPath: filePath).resolvingSymlinksInPath().path
            == library.root.url.appendingPathComponent("Moodboard/hero.png").resolvingSymlinksInPath().path)
        #expect(info.content.last?["type"] as? String == "image")
        #expect((info.content.last?["data"] as? String).flatMap { Data(base64Encoded: $0) }?.isEmpty == false)

        // Update: add/remove tags, rating, note.
        let updated = try await mcp.callJSON("update_asset", [
            "id": heroID, "add_tags": ["approved"], "remove_tags": ["green"], "rating": 5, "note": "final pick",
        ])
        let item = try #require(updated["item"] as? [String: Any])
        #expect(item["tags"] as? [String] == ["approved", "hero"] && item["rating"] as? Int == 5 && item["note"] as? String == "final pick")
        let tags = try await mcp.callJSON("list_tags")["tags"] as? [[String: Any]]
        #expect(tags?.first { $0["name"] as? String == "approved" }?["count"] as? Int == 1)
        let rated = try await mcp.callJSON("search_assets", ["min_rating": 5, "tags": ["hero"]])
        #expect((rated["items"] as? [[String: Any]])?.map { $0["id"] as? String } == [heroID])

        // Batch update: one call, one recorded change in the history, attributed to the AI client.
        let batch = try await mcp.callJSON("update_assets", ["ids": [heroID, String(redID)], "add_tags": ["batch"], "rating": 3])
        #expect(batch["updated"] as? Int == 2)
        let changeID = try #require((batch["change_id"] as? String).flatMap(Int64.init))
        let recorded = try #require(try await library.session.changeSet(id: changeID))
        #expect(recorded.source.kind == .assistant && recorded.source.name == "refbin-mcp-tests" && recorded.source.session != nil)
        #expect(recorded.itemCount == 2 && Set(recorded.fields) == [.tags, .rating])
        let latest = try await library.session.changeSets(limit: 5)
        #expect(latest.first?.id == changeID)
        #expect(latest.dropFirst().first?.source.kind == .assistant) // update_asset is recorded too
        let again = try await mcp.callJSON("update_assets", ["ids": [heroID, String(redID)], "add_tags": ["batch"]])
        #expect(again["updated"] as? Int == 0 && again["change_id"] is NSNull)
        let undone = try await library.session.undoChangeSet(changeID)
        #expect(undone.restored == 4 && undone.skipped.isEmpty)
        #expect(try await library.session.tagNames(for: [Int64(heroID)!])[Int64(heroID)!] == ["approved", "hero"])
        #expect(try await library.session.asset(id: Int64(heroID)!)?.rating == 5)
        let unknown = try await mcp.callTool("update_assets", ["ids": [heroID, "999999"], "rating": 1])
        #expect(unknown.isError && unknown.text.contains("999999"))
        #expect(try await library.session.asset(id: Int64(heroID)!)?.rating == 5) // nothing applied

        // Smart folders.
        let smart = try await library.session.saveSmartFolder(SmartFolder(
            name: "Five Stars", filter: AssetFilter(match: .all, conditions: [FilterCondition(field: .rating, op: .atLeast, number: 5)])))
        let smartFolders = try await mcp.callJSON("list_smart_folders")["smart_folders"] as? [[String: Any]]
        #expect(smartFolders?.map { $0["name"] as? String } == ["Five Stars"])
        let inSmart = try await mcp.callJSON("search_assets", ["smart_folder_id": String(smart.id!)])
        #expect(inSmart["count"] as? Int == 1)

        // Bad arguments come back as tool errors the model can fix.
        let bad = try await mcp.callTool("update_asset", ["id": heroID, "rating": 9])
        #expect(bad.isError && bad.text.contains("`rating`"))
        let nothing = try await mcp.callTool("update_asset", ["id": heroID])
        #expect(nothing.isError && nothing.text.contains("Nothing to change"))
        let missing = try await mcp.callTool("get_asset_info", ["id": "999999"])
        #expect(missing.isError && missing.text.contains("No item"))

        // Delete = trash only: the file stays on disk and the item can be restored.
        let trashed = try await mcp.callJSON("move_to_trash", ["ids": [heroID]])
        #expect(trashed["moved_to_trash"] as? Int == 1)
        #expect(try await library.session.asset(id: Int64(heroID)!)?.isTrashed == true)
        #expect(FileManager.default.fileExists(atPath: filePath))
        let afterTrash = try await mcp.callJSON("search_assets", ["tags": ["hero"]])
        #expect(afterTrash["count"] as? Int == 0)

        expectCleanStdout(mcp)
        try mcp.closeInput()
    }
}

extension RefbinMCPStdioTests {
    /// delete_permanently goes through the app's authorizer (mocked here): refused or timed-out
    /// prompts delete nothing; an approved one removes files, thumbnails and records.
    @Test func permanentDeletionNeedsTheUsersApproval() async throws {
        let library = try LibraryFixture()
        try await library.start()
        defer { Task { await library.stop() } }
        let files = try ["a.png", "b.png", "c.png", "keep.png"].map {
            try library.root.writePNG("Shots/\($0)", red: 0.5, green: 0.5, blue: 0.5)
        }
        await library.session.rescan()
        #expect(await eventually { (try? await library.session.assets(matching: AssetQuery()).count) == 4 })
        let assets = try await library.session.assets(matching: AssetQuery(sort: .nameAscending))
        let ids = assets.prefix(3).compactMap { $0.id.map(String.init) }
        let thumbnail = try await library.session.thumbnailFile(for: assets[0].id!)
        #expect(FileManager.default.fileExists(atPath: thumbnail.path))

        let mcp = try MCPProcess(environment: ["REFBIN_API_URL": library.apiURL, "REFBIN_API_TOKEN": library.token])
        _ = try await mcp.initialize()

        // Cancelled / failed authentication.
        await library.authorizer.setAnswer(.denied)
        let denied = try await mcp.callTool("delete_permanently", ["ids": ids])
        #expect(denied.isError && denied.text.contains("did not approve") && denied.text.contains("Nothing was deleted"))
        // Timed out.
        await library.authorizer.setAnswer(.timedOut)
        let timedOut = try await mcp.callTool("delete_permanently", ["ids": ids])
        #expect(timedOut.isError && timedOut.text.contains("in time"))
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        #expect(try await library.session.assets(matching: AssetQuery()).count == 4)

        // The prompt names the request: count, up to three names, and that an AI assistant asked.
        let asked = await library.authorizer.requests
        #expect(asked.count == 2)
        #expect(asked.first == DeletionRequest(count: 3, sampleNames: ["a.png", "b.png", "c.png"], requester: .aiAssistant))

        // Ids that are not in this library are refused before anyone is asked.
        let foreign = try await mcp.callTool("delete_permanently", ["ids": [ids[0], "987654"]])
        #expect(foreign.isError && foreign.text.contains("987654"))
        #expect(await library.authorizer.requests.count == 2)

        // Approved.
        await library.authorizer.setAnswer(.approved)
        let approved = try await mcp.callJSON("delete_permanently", ["ids": ids])
        #expect(approved["deleted_permanently"] as? Int == 3)
        #expect(files.prefix(3).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(FileManager.default.fileExists(atPath: files[3].path))
        #expect(!FileManager.default.fileExists(atPath: thumbnail.path))
        let remaining = try await library.session.assets(matching: AssetQuery(scope: .all))
        #expect(remaining.map(\.fileName) == ["keep.png"])
        // Not in Refbin's trash either: the records are gone.
        #expect(try await library.session.assets(matching: AssetQuery(scope: .trash)).isEmpty)
        try mcp.closeInput()
    }
}

@Suite struct EndpointTests {
    @Test func normalizesAndRestrictsToLoopback() throws {
        #expect(try Endpoint.normalize("http://127.0.0.1:42800").absoluteString == "http://127.0.0.1:42800/api/v1")
        #expect(try Endpoint.normalize("http://localhost:5000/api/").absoluteString == "http://localhost:5000/api/v1")
        #expect(try Endpoint.normalize("http://[::1]:42800/api/v1?x=1").absoluteString == "http://[::1]:42800/api/v1")
        #expect(throws: RefbinMCPError.self) { try Endpoint.normalize("http://192.168.1.2:42800") }
        #expect(throws: RefbinMCPError.self) { try Endpoint.normalize("https://127.0.0.1:42800") }
        #expect(throws: RefbinMCPError.self) { try Endpoint.normalize("file:///etc/passwd") }
    }

    @Test func readsRefbinsEndpointAndToken() throws {
        let support = try TemporaryDirectory()
        let api = support.url.appendingPathComponent("LocalAPI")
        try FileManager.default.createDirectory(at: api, withIntermediateDirectories: true)
        try Data("tok-123\n".utf8).write(to: api.appendingPathComponent("token"))
        try Data(#"{"port": 43210, "pid": 1}"#.utf8).write(to: api.appendingPathComponent("endpoint.json"))

        let fromFiles = try Endpoint.resolve(environment: ["REFBIN_SUPPORT_DIR": support.url.path])
        #expect(fromFiles.baseURL.absoluteString == "http://127.0.0.1:43210/api/v1")
        #expect(fromFiles.token == "tok-123" && fromFiles.source == "endpoint.json")

        let overridden = try Endpoint.resolve(environment: [
            "REFBIN_SUPPORT_DIR": support.url.path, "REFBIN_API_URL": "http://localhost:1234", "REFBIN_API_TOKEN": "env-token",
        ])
        #expect(overridden.baseURL.absoluteString == "http://localhost:1234/api/v1" && overridden.token == "env-token")
    }
}
