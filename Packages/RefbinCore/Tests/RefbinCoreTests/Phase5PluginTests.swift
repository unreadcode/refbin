import Foundation
import Testing
@testable import RefbinCore

// MARK: - Test environment

@MainActor
final class FakePluginEnvironment: PluginEnvironment {
    var session: LibrarySession?
    var selection: [AssetID] = []
    var notifications: [(title: String, message: String?)] = []
    var progress: [(done: Int, total: Int)] = []
    var cancelAfter: Int?
    var panels: [String: PluginPanel] = [:]
    var closedPanels: [String] = []
    var canvases: [PluginCanvasRequest] = []
    var canvasMessages: [JSONValue] = []
    var canvasClosed = 0
    var logs: [(level: String, message: String)] = []

    nonisolated init() {}

    func pluginLibrary() -> LibrarySession? { session }
    func pluginSelection() -> [AssetID] { selection }
    func pluginNotify(_ plugin: PluginDescriptor, title: String, message: String?) { notifications.append((title, message)) }
    func pluginProgress(_ plugin: PluginDescriptor, done: Int, total: Int, message: String?) -> Bool {
        progress.append((done, total))
        return cancelAfter.map { progress.count > $0 } ?? false
    }
    func pluginShowPanel(_ panel: PluginPanel) { panels[panel.id] = panel }
    func pluginClosePanel(pluginID: String, panelID: String) {
        panels[panelID] = nil
        closedPanels.append(panelID)
    }
    func pluginOpenCanvas(_ request: PluginCanvasRequest) { canvases.append(request) }
    func pluginPostToCanvas(pluginID: String, message: JSONValue) { canvasMessages.append(message) }
    func pluginCloseCanvas(pluginID: String) { canvasClosed += 1 }
    func pluginLog(_ plugin: PluginDescriptor, level: String, message: String) { logs.append((level, message)) }
}

/// Test fixtures: one plugin per engine, exercising the whole plugin API — JavaScriptCore
/// with a native panel (smart-tagger) and a stdio JSON-RPC program with a web canvas
/// (palette-board). Refbin itself ships these features natively; the fixtures keep the
/// plugin runtime covered.
let samplePluginsURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().appendingPathComponent("Fixtures/Plugins", isDirectory: true)

let pythonAvailable: Bool = {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return false }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-c", "import json"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}()

/// A library with three images (landscape, portrait, square) and a plugin harness.
final class PluginFixture: @unchecked Sendable {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession
    let settings: PluginSettingsStore
    let environment = FakePluginEnvironment()
    var ids: [AssetID] = []

    init() async throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
        settings = PluginSettingsStore(url: store.url.appendingPathComponent("plugins.json"))
        _ = try root.writePNG("wide.png", width: 200, height: 100)
        _ = try root.writePNG("tall.png", width: 100, height: 200)
        _ = try root.writePNG("even.png", width: 120, height: 120)
        await session.start()
        await session.indexer.scanNow()
        let session = self.session
        // Dimensions come from the background metadata pass.
        _ = try await eventually {
            try await session.assets(matching: AssetQuery(sort: .nameAscending)).allSatisfy { $0.width != nil }
        }
        let assets = try await session.assets(matching: AssetQuery(sort: .nameAscending))
        ids = assets.compactMap(\.id) // even, tall, wide
        let ids = self.ids
        await MainActor.run { [environment] in
            environment.session = session
            environment.selection = ids
        }
    }

    func api(_ plugin: PluginDescriptor, grant: [PluginPermission]? = nil) -> PluginHostAPI {
        settings.grant(grant ?? plugin.permissions, to: plugin.id)
        return PluginHostAPI(plugin: plugin, settings: settings, environment: environment,
                             dataDirectory: store.url.appendingPathComponent("data/\(plugin.id)"), appVersion: "0.5.0")
    }

    func tags(_ id: AssetID) async throws -> [String] {
        try await session.tags(for: id).map(\.name)
    }

    func stop() async { await session.stop() }
}

/// Writes a throw-away plugin folder.
func makePlugin(in directory: URL, folder: String = "p", manifest: [String: Any], files: [String: String] = [:],
                executable: [String] = []) throws -> URL {
    let url = directory.appendingPathComponent(folder)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: manifest).write(to: url.appendingPathComponent("manifest.json"))
    for (name, contents) in files {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }
    for name in executable {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent(name).path)
    }
    return url
}

func jsManifest(_ id: String = "com.example.test", permissions: [String] = ["selection"], commands: [String] = ["run"]) -> [String: Any] {
    ["id": id, "name": "Test", "version": "1", "engine": "javascript", "main": "main.js", "permissions": permissions,
     "commands": commands.map { ["id": $0, "title": $0] }]
}

// MARK: - Catalog & settings

@Suite struct PluginCatalogTests {
    @Test func loadsTheSamplePlugins() throws {
        let result = PluginCatalog.scan([(samplePluginsURL, .builtIn)])
        #expect(result.issues.isEmpty, "\(result.issues.map(\.message))")
        let byID = Dictionary(uniqueKeysWithValues: result.plugins.map { ($0.id, $0) })
        let tagger = try #require(byID["org.refbin.samples.smart-tagger"])
        #expect(tagger.manifest.engine == .javascript && tagger.permissions == [.selection])
        #expect(tagger.manifest.name.resolved(for: "zh-Hans") == "智能标签")
        #expect(tagger.manifest.name.resolved(for: "zh-Hant") == "智慧標籤")
        #expect(tagger.manifest.name.resolved(for: "fr") == "Smart Tagger")
        #expect(tagger.commands.map(\.id) == ["orientation-tags", "tag-panel"])
        let board = try #require(byID["org.refbin.samples.palette-board"])
        #expect(board.manifest.engine == .process && board.permissions == [.selection, .cli])
        #expect(board.interpreterURL?.path == "/usr/bin/python3")
        #expect(board.canvasURL?.lastPathComponent == "index.html")
    }

    @Test func rejectsUnsafeOrBrokenManifests() throws {
        let dir = try TemporaryDirectory()
        func issue(_ manifest: [String: Any], files: [String: String] = ["main.js": ""], executable: [String] = []) throws -> String {
            let folder = UUID().uuidString
            let url = try makePlugin(in: dir.url, folder: folder, manifest: manifest, files: files, executable: executable)
            do {
                _ = try PluginCatalog.load(url, source: .user)
                return ""
            } catch {
                return error.localizedDescription
            }
        }
        var bad = jsManifest()
        bad["id"] = "Not An ID"
        #expect(try issue(bad).contains("com.example"))
        bad = jsManifest()
        bad["main"] = "../outside.js"
        #expect(try issue(bad).contains("inside the plugin folder"))
        bad = jsManifest()
        bad["main"] = "/usr/lib/libz.dylib"
        #expect(try issue(bad).contains("inside the plugin folder"))
        bad = jsManifest()
        bad["main"] = "native.dylib"
        #expect(try issue(bad, files: ["native.dylib": "x"]).contains("native libraries"))
        bad = jsManifest()
        bad["engine"] = "node"
        #expect(try issue(bad).contains("Node.js"))
        bad = jsManifest()
        bad["permissions"] = ["everything"]
        #expect(!(try issue(bad).isEmpty))
        bad = jsManifest()
        bad["main"] = "missing.js"
        #expect(try issue(bad).contains("not found"))
        bad = jsManifest()
        bad["apiVersion"] = 99
        #expect(try issue(bad).contains("newer version"))

        var process: [String: Any] = ["id": "com.example.proc", "name": "P", "version": "1", "engine": "process", "main": "run.sh"]
        #expect(try issue(process, files: ["run.sh": "#!/bin/sh\n"]).contains("not executable"))
        #expect(try issue(process, files: ["run.sh": "#!/bin/sh\n"], executable: ["run.sh"]).isEmpty)
        process["process"] = ["interpreter": "/usr/bin/env"]
        #expect(try issue(process, files: ["run.sh": ""]).contains("not an allowed interpreter"))
        process["process"] = ["interpreter": "/usr/local/bin/node"]
        #expect(try issue(process, files: ["run.sh": ""]).contains("not an allowed interpreter"))
        process["process"] = ["interpreter": "/bin/sh"]
        process["canvas"] = ["entry": "../x.html"]
        #expect(try issue(process, files: ["run.sh": ""]).contains("inside the plugin folder"))

        // A symlink that escapes the folder.
        let linked = try makePlugin(in: dir.url, folder: "linked", manifest: jsManifest(), files: [:])
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("main.js"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: PluginError.self) { try PluginCatalog.load(linked, source: .user) }
    }

    @Test func reportsDuplicatesAndIgnoresStrayFolders() throws {
        let a = try TemporaryDirectory(), b = try TemporaryDirectory()
        _ = try makePlugin(in: a.url, manifest: jsManifest(), files: ["main.js": ""])
        _ = try makePlugin(in: b.url, manifest: jsManifest(), files: ["main.js": ""])
        try FileManager.default.createDirectory(at: b.url.appendingPathComponent("not-a-plugin"), withIntermediateDirectories: true)
        let result = PluginCatalog.scan([(a.url, .builtIn), (b.url, .user)])
        #expect(result.plugins.count == 1 && result.plugins[0].source == .builtIn)
        #expect(result.issues.count == 1 && result.issues[0].message.contains("already installed"))
    }

    @Test func settingsPersistGrantsAndEnabledState() throws {
        let dir = try TemporaryDirectory()
        let url = dir.url.appendingPathComponent("plugins.json")
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("palette-board"), source: .builtIn)
        let store = PluginSettingsStore(url: url)
        #expect(store.missing(for: plugin) == [.selection, .cli] && store.isEnabled(plugin.id))
        store.grant([.cli], to: plugin.id)
        store.setEnabled(false, for: plugin.id)
        let reloaded = PluginSettingsStore(url: url)
        #expect(reloaded.missing(for: plugin) == [.selection] && !reloaded.isEnabled(plugin.id))
        reloaded.revoke(.cli, from: plugin.id)
        #expect(PluginSettingsStore(url: url).granted(plugin.id).isEmpty)
    }

    @Test func languageNormalization() {
        #expect(PluginLanguage.normalize("zh-Hans-CN") == "zh-Hans")
        #expect(PluginLanguage.normalize("zh-Hant-TW") == "zh-Hant")
        #expect(PluginLanguage.normalize("zh-HK") == "zh-Hant")
        #expect(PluginLanguage.normalize("de-DE") == "en")
    }
}

// MARK: - Host API

@Suite(.serialized) struct PluginHostAPITests {
    @Test func enforcesPermissionsAndServesItems() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let dir = try TemporaryDirectory()
        let plugin = try PluginCatalog.load(
            try makePlugin(in: dir.url, manifest: jsManifest(permissions: ["selection", "files"]), files: ["main.js": ""]), source: .user)

        let none = fixture.api(plugin, grant: [])
        await #expect(throws: PluginError.permissionDenied(.selection)) { _ = try await none.call("selection.get", .null) }
        await #expect(throws: PluginError.unknownMethod("fs.readFile")) { _ = try await none.call("fs.readFile", .null) }
        let info = try await none.call("app.info", .null)
        #expect(info["version"]?.string == "0.5.0" && info["permissions"]?.array == [])

        let api = fixture.api(plugin, grant: [.selection])
        let items = try #require(try await api.call("selection.get", .null).array)
        #expect(items.map { $0["name"]?.string } == ["even", "tall", "wide"])
        #expect(items[2]["width"]?.int == 200 && items[0]["path"] == nil)
        await #expect(throws: PluginError.permissionDenied(.files)) { _ = try await api.call("items.path", ["id": .string(String(fixture.ids[0]))]) }

        let id = JSONValue.string(String(fixture.ids[0]))
        _ = try await api.call("items.update", ["ids": [id], "addTags": ["a", "b"], "rating": 4, "note": "hi"])
        let updated = try await api.call("items.update", ["id": id, "removeTags": ["A"]])
        #expect(updated.array?.first?["tags"]?.array == ["b"] && updated.array?.first?["star"]?.int == 4)
        #expect(updated.array?.first?["annotation"]?.string == "hi")

        fixture.settings.grant([.files], to: plugin.id)
        let path = try await api.call("items.path", ["id": id]).string
        #expect(path?.hasSuffix("/even.png") == true)
        #expect(try await api.call("selection.get", .null).array?.first?["path"]?.string == path)

        // Storage round trip, isolated per plugin.
        _ = try await api.call("storage.set", ["key": "count", "value": 3])
        #expect(try await api.call("storage.get", ["key": "count"]) == 3)
        #expect(try await api.call("storage.get", ["key": "other"]) == .null)

        // Turned-off plugins cannot call anything.
        fixture.settings.setEnabled(false, for: plugin.id)
        await #expect(throws: PluginError.disabled) { _ = try await api.call("app.info", .null) }
    }

    @Test func parsesPanelSchemas() throws {
        let schema: JSONValue = [
            "title": "T", "width": 2000,
            "body": [
                ["type": "textField", "id": "name", "value": "x"],
                ["type": "toggle", "id": "on", "value": true],
                ["type": "segmented", "id": "mode", "options": ["a", ["value": 2, "label": "Two"]]],
                ["type": "slider", "id": "size", "min": 1, "max": 5, "value": 9],
                ["type": "section", "title": "S", "children": [["type": "list", "id": "l", "selectable": true, "items": ["one"]]]],
                ["type": "buttons", "children": [["type": "button", "id": "ok", "title": "OK", "role": "primary"]]],
            ],
        ]
        let panel = try PluginPanel(id: "p", pluginID: "x", schema: schema)
        #expect(panel.width == 900 && panel.nodes.count == 6)
        #expect(panel.initialValues == ["name": "x", "on": true, "mode": "a", "size": 5, "l": []])
        #expect(throws: PluginError.self) { try PluginPanel(id: "p", pluginID: "x", schema: ["body": [["type": "iframe"]]]) }
        #expect(throws: PluginError.self) { try PluginPanel(id: "p", pluginID: "x", schema: ["body": [["type": "toggle"]]]) }
    }
}

// MARK: - Engine A (JavaScriptCore)

@Suite(.serialized) struct JavaScriptEngineTests {
    @Test func smartTaggerBatchCommand() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("smart-tagger"), source: .builtIn)
        let engine = JavaScriptPluginEngine(api: fixture.api(plugin), idleTimeout: 0.3)

        let activeBefore = await engine.isActive, loadsBefore = await engine.loadCount
        #expect(!activeBefore && loadsBefore == 0) // lazy
        let result = try await engine.run(command: "orientation-tags", context: [:])
        #expect(result["tagged"]?.int == 3)
        let expected = ["en": ["square", "portrait", "landscape"], "zh-Hans": ["方形", "竖向", "横向"], "zh-Hant": ["方形", "直向", "橫向"]][PluginLanguage.current]!
        for (id, tag) in zip(fixture.ids, expected) {
            #expect(try await fixture.tags(id) == [tag])
        }
        let progress = await fixture.environment.progress
        #expect(progress.map(\.done) == [0, 1, 2, 3] && progress.allSatisfy { $0.total == 3 })
        #expect(await fixture.environment.notifications.count == 1)

        // Released after the idle timeout, reloaded on the next run.
        #expect(await eventually(timeout: .seconds(3)) { await engine.isActive == false })
        fixture.settings.revokeAll(from: plugin.id)
        await #expect(throws: PluginError.self) { _ = try await engine.run(command: "orientation-tags", context: [:]) }
        #expect(await engine.loadCount == 2)
        await #expect(throws: PluginError.unknownCommand("nope")) { _ = try await engine.run(command: "nope", context: [:]) }
    }

    @Test func batchStopsWhenCancelled() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("smart-tagger"), source: .builtIn)
        await MainActor.run { fixture.environment.cancelAfter = 1 }
        let engine = JavaScriptPluginEngine(api: fixture.api(plugin))
        let result = try await engine.run(command: "orientation-tags", context: [:])
        #expect(result["tagged"]?.int == 1)
        await engine.shutdown()
    }

    @Test func smartTaggerPanelRoundTrip() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("smart-tagger"), source: .builtIn)
        let engine = JavaScriptPluginEngine(api: fixture.api(plugin), idleTimeout: 0.2)

        let result = try await engine.run(command: "tag-panel", context: [:])
        let panelID = try #require(result["panel"]?.string)
        let panel = try #require(await fixture.environment.panels[panelID])
        #expect(panel.nodes.count == 6)
        guard case let .list(list) = panel.nodes[1] else { Issue.record("expected list"); return }
        #expect(list.items.map(\.title) == ["even.png", "tall.png", "wide.png"] && list.items[0].assetID == fixture.ids[0])
        #expect(panel.initialValues["rating"] == "keep")

        // An open panel keeps the context alive past the idle timeout.
        try await Task.sleep(for: .milliseconds(500))
        #expect(await engine.isActive)

        await engine.deliver(event: "ui.action", payload: [
            "panel": .string(panelID), "action": "apply",
            "values": ["tags": "mood, 蓝色，ref", "replace": false, "rating": "5"],
        ])
        for id in fixture.ids {
            #expect(try await fixture.tags(id) == ["mood", "ref", "蓝色"])
            #expect(try await fixture.session.asset(id: id)?.rating == 5)
        }
        #expect(await fixture.environment.closedPanels == [panelID])
        #expect(await fixture.environment.notifications.count == 1)
        #expect(await eventually(timeout: .seconds(3)) { await engine.isActive == false })
    }

    @Test func reportsScriptErrorsAndSandbox() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let dir = try TemporaryDirectory()
        let script = """
        refbin.commands.register('run', async (ctx) => {
          const globals = ['require', 'process', 'fetch', 'XMLHttpRequest', 'module'].filter((name) => typeof globalThis[name] !== 'undefined');
          let denied = '';
          try { await refbin.items.path(1); } catch (error) { denied = error.message; }
          await new Promise((resolve) => setTimeout(resolve, 10));
          console.log('hello', { a: 1 });
          return { globals, denied, echo: ctx.value, frozen: Object.isFrozen(refbin) };
        });
        refbin.commands.register('fail', () => { throw new Error('kaboom'); });
        """
        let plugin = try PluginCatalog.load(
            try makePlugin(in: dir.url, manifest: jsManifest(commands: ["run", "fail"]), files: ["main.js": script]), source: .user)
        let engine = JavaScriptPluginEngine(api: fixture.api(plugin))
        let result = try await engine.run(command: "run", context: ["value": "ok"])
        #expect(result["globals"] == [] && result["echo"] == "ok" && result["frozen"] == true)
        #expect(result["denied"]?.string?.contains(PluginPermission.files.title) == true)
        #expect(await fixture.environment.logs.contains { $0.message == #"hello {"a":1}"# })
        await #expect(throws: PluginError.script("kaboom (line 9)")) { _ = try await engine.run(command: "fail", context: [:]) }

        let broken = try PluginCatalog.load(
            try makePlugin(in: dir.url, folder: "broken", manifest: jsManifest("com.example.broken"), files: ["main.js": "function ("]),
            source: .user)
        let brokenEngine = JavaScriptPluginEngine(api: fixture.api(broken))
        await #expect(throws: PluginError.self) { _ = try await brokenEngine.run(command: "run", context: [:]) }
        await engine.shutdown()
    }
}

// MARK: - Engine B (process + JSON-RPC)

@Suite(.serialized) struct ProcessEngineTests {
    @Test(.enabled(if: pythonAvailable)) func paletteBoardSummaryAndCanvas() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("palette-board"), source: .builtIn)
        let engine = ProcessPluginEngine(api: fixture.api(plugin), idleTimeout: 0.5)
        #expect(await engine.isActive == false) // nothing runs until a command does

        let summary = try await engine.run(command: "summary", context: [:])
        #expect(summary["count"]?.int == 3 && summary["formats"] == ["PNG": 3])
        let note = try #require(await fixture.environment.notifications.last)
        #expect(note.message?.contains("PNG 3") == true)
        #expect(await fixture.environment.progress.last.map { $0.done == 3 && $0.total == 3 } == true)
        let active = await engine.isActive, launches = await engine.launchCount
        #expect(active && launches == 1)

        // Canvas: opened by the plugin, fed with the board, keeps the process alive.
        let board = try await engine.run(command: "palette-board", context: [:])
        let launchesAfterBoard = await engine.launchCount
        #expect(board["items"]?.int == 3 && launchesAfterBoard == 1)
        let canvas = try #require(await fixture.environment.canvases.first)
        #expect(canvas.entryURL.lastPathComponent == "index.html" && !canvas.allowsNetwork)
        let message = try #require(await fixture.environment.canvasMessages.first)
        #expect(message["type"] == "board" && message["items"]?.array?.count == 3)
        try await Task.sleep(for: .milliseconds(900))
        #expect(await engine.isActive)

        // A click in the canvas comes back as a notification and tags the item.
        let id = fixture.ids[1]
        await engine.deliver(event: "canvas.message", payload: ["type": "tag", "id": .string(String(id)), "tag": "blue"])
        #expect(await eventually(timeout: .seconds(5)) { (try? await fixture.tags(id)) == ["blue"] })
        #expect(await eventually(timeout: .seconds(5)) { await fixture.environment.canvasMessages.count == 2 })

        // Closing the canvas lets the process idle out: 0 MB while unused.
        await engine.deliver(event: "canvas.closed", payload: [:])
        #expect(await eventually(timeout: .seconds(5)) { await engine.isActive == false })
        _ = try await engine.run(command: "summary", context: [:])
        #expect(await engine.launchCount == 2)
        await engine.shutdown()
        #expect(await engine.isActive == false)
        #expect(await fixture.environment.logs.filter { $0.level == "error" }.isEmpty)
    }

    @Test(.enabled(if: pythonAvailable)) func cancelStopsBatchAndPermissionsAreChecked() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(samplePluginsURL.appendingPathComponent("palette-board"), source: .builtIn)
        await MainActor.run { fixture.environment.cancelAfter = 0 }
        let engine = ProcessPluginEngine(api: fixture.api(plugin))
        #expect(try await engine.run(command: "summary", context: [:])["stopped"] == 0)

        fixture.settings.revoke(.selection, from: plugin.id)
        await #expect(throws: PluginError.script(PluginError.permissionDenied(.selection).localizedDescription)) {
            _ = try await engine.run(command: "summary", context: [:])
        }
        await engine.shutdown()
    }

    @Test func crashIsIsolatedAndRecovers() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let dir = try TemporaryDirectory()
        let manifest: [String: Any] = ["id": "com.example.crashy", "name": "Crashy", "version": "1", "engine": "process",
                                       "main": "run.sh", "commands": [["id": "go", "title": "Go"]]]
        let script = "#!/bin/sh\nread line\necho 'segmentation fault (simulated)' >&2\nexit 3\n"
        let plugin = try PluginCatalog.load(
            try makePlugin(in: dir.url, manifest: manifest, files: ["run.sh": script], executable: ["run.sh"]), source: .user)
        let engine = ProcessPluginEngine(api: fixture.api(plugin))

        await #expect(throws: PluginError.crashed(status: 3, detail: "segmentation fault (simulated)")) {
            _ = try await engine.run(command: "go", context: [:])
        }
        #expect(await engine.isActive == false)
        await #expect(throws: PluginError.self) { _ = try await engine.run(command: "go", context: [:]) }
        #expect(await engine.launchCount == 2) // restarted on demand
        #expect(await fixture.environment.logs.contains { $0.level == "stderr" })
    }

    @Test func shutdownStopsAHangingProgram() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let dir = try TemporaryDirectory()
        let manifest: [String: Any] = ["id": "com.example.hang", "name": "Hang", "version": "1", "engine": "process",
                                       "main": "run.sh", "process": ["interpreter": "/bin/sh"], "commands": [["id": "go", "title": "Go"]]]
        let plugin = try PluginCatalog.load(
            try makePlugin(in: dir.url, manifest: manifest, files: ["run.sh": "trap '' TERM\nwhile true; do sleep 0.2; done\n"]),
            source: .user)
        let engine = ProcessPluginEngine(api: fixture.api(plugin))
        let run = Task { try await engine.run(command: "go", context: [:]) }
        #expect(await eventually(timeout: .seconds(3)) { await engine.isActive })
        let pid = try #require(await engine.processIdentifier)
        await engine.shutdown()
        await #expect(throws: PluginError.cancelled) { _ = try await run.value }
        #expect(await engine.isActive == false)
        // Really gone (and reaped), even though it ignored SIGTERM.
        #expect(await eventually(timeout: .seconds(3)) { kill(pid, 0) != 0 })
    }
}

// MARK: - Installing

@Suite struct PluginInstallerTests {
    func zip(_ folder: URL, to archive: URL, keepParent: Bool = true) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k"] + (keepParent ? ["--keepParent"] : []) + [folder.path, archive.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func installsFoldersAndArchivesAndUpdates() throws {
        let work = try TemporaryDirectory(), plugins = try TemporaryDirectory()
        let source = try makePlugin(in: work.url, folder: "My Plugin", manifest: jsManifest("com.example.one"), files: ["main.js": "// v1"])

        let first = try PluginInstaller.install(from: source, into: plugins.url)
        #expect(first.plugin.id == "com.example.one" && !first.replaced)
        #expect(FileManager.default.fileExists(atPath: plugins.url.appendingPathComponent("com.example.one/main.js").path))
        #expect(FileManager.default.fileExists(atPath: source.path)) // the source is left alone

        // A zip with the folder inside, as Finder's "Compress" makes it: an update.
        try "// v2".write(to: source.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let archive = work.url.appendingPathComponent("plugin.zip")
        try zip(source, to: archive)
        let second = try PluginInstaller.install(from: archive, into: plugins.url)
        #expect(second.replaced)
        #expect(try String(contentsOf: plugins.url.appendingPathComponent("com.example.one/main.js"), encoding: .utf8) == "// v2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: plugins.url.path) == ["com.example.one"])

        // A zip of the contents only, and a process plugin keeping its executable bit.
        let tool = try makePlugin(in: work.url, folder: "tool", manifest: [
            "id": "com.example.tool", "name": "Tool", "version": "1", "engine": "process", "main": "run.sh",
        ], files: ["run.sh": "#!/bin/sh\n"], executable: ["run.sh"])
        let flat = work.url.appendingPathComponent("flat.zip")
        try zip(tool, to: flat, keepParent: false)
        let third = try PluginInstaller.install(from: flat, into: plugins.url)
        #expect(third.plugin.manifest.engine == .process)
        #expect(FileManager.default.isExecutableFile(atPath: third.plugin.mainURL.path))
    }

    @Test func refusesUnsafeOrInvalidPlugins() throws {
        let work = try TemporaryDirectory(), plugins = try TemporaryDirectory()
        #expect(throws: PluginInstaller.InstallError.noManifest) {
            try PluginInstaller.install(from: work.url, into: plugins.url)
        }
        let bad = try makePlugin(in: work.url, folder: "bad", manifest: jsManifest("Bad ID"), files: ["main.js": ""])
        #expect(throws: PluginError.self) { try PluginInstaller.install(from: bad, into: plugins.url) }

        let linked = try makePlugin(in: work.url, folder: "linked", manifest: jsManifest("com.example.linked"), files: ["main.js": ""])
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("secrets"),
                                                   withDestinationURL: URL(fileURLWithPath: NSHomeDirectory()))
        #expect(throws: PluginInstaller.InstallError.unsafeLink("secrets")) {
            try PluginInstaller.install(from: linked, into: plugins.url)
        }

        let builtIn = try makePlugin(in: work.url, folder: "clone", manifest: jsManifest("org.refbin.samples.smart-tagger"), files: ["main.js": ""])
        #expect(throws: PluginInstaller.InstallError.reservedIdentifier("org.refbin.samples.smart-tagger")) {
            try PluginInstaller.install(from: builtIn, into: plugins.url, reservedIdentifiers: ["org.refbin.samples.smart-tagger"])
        }
        let garbage = work.url.appendingPathComponent("broken.zip")
        try Data("not a zip".utf8).write(to: garbage)
        #expect(throws: PluginInstaller.InstallError.unpackFailed) { try PluginInstaller.install(from: garbage, into: plugins.url) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: plugins.url.path).isEmpty)
    }
}

// MARK: - Agent Skill templates (skills/refbin-plugin)

/// `skills/refbin-plugin` at the repository root.
let skillURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("skills/refbin-plugin")

@Suite(.serialized) struct PluginSDKTests {
    @Test func templatesLoad() throws {
        let result = PluginCatalog.scan([(skillURL.appendingPathComponent("assets"), .user)])
        #expect(result.issues.isEmpty, "\(result.issues.map(\.message))")
        #expect(Set(result.plugins.map(\.id)) == ["com.example.hello-js", "com.example.hello-python"])
    }

    @Test func javaScriptTemplateRuns() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(skillURL.appendingPathComponent("assets/hello-js"), source: .user)
        let engine = JavaScriptPluginEngine(api: fixture.api(plugin))
        let result = try await engine.run(command: "count", context: ["selection": .array(fixture.ids.map { .string(String($0)) })])
        #expect(result["count"]?.int == 3)
        #expect(await fixture.environment.logs.contains { $0.message.hasPrefix("selection 3 items") })
        await engine.shutdown()
    }

    @Test(.enabled(if: pythonAvailable)) func pythonTemplateRunsWithHelper() async throws {
        let fixture = try await PluginFixture()
        defer { Task { await fixture.stop() } }
        let plugin = try PluginCatalog.load(skillURL.appendingPathComponent("assets/hello-python"), source: .user)
        let engine = ProcessPluginEngine(api: fixture.api(plugin))

        let count = try await engine.run(command: "count", context: [:])
        #expect(count["count"]?.int == 3)
        let tagged = try await engine.run(command: "tag-by-format", context: [:])
        #expect(tagged["tagged"]?.int == 3)
        #expect(try await fixture.tags(fixture.ids[0]) == ["PNG"])
        // stderr (the helper's log()) reaches the console.
        _ = await eventually { await fixture.environment.logs.contains { $0.level == "stderr" && $0.message.contains("count: 3") } }
        // An unknown command is an error, and the process keeps serving.
        await #expect(throws: (any Error).self) { try await engine.run(command: "missing", context: [:]) }
        #expect(try await engine.run(command: "count", context: [:])["count"]?.int == 3)
        #expect(await engine.launchCount == 1)
        await engine.shutdown()
    }
}
