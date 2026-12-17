import Foundation
import GRDB

/// The app side of the plugin system: UI, selection, logging. Implemented by the app.
@MainActor
public protocol PluginEnvironment: AnyObject, Sendable {
    /// The open library (from `RefbinHostService.currentLibrary`).
    func pluginLibrary() -> LibrarySession?
    /// Selected item ids in gallery order.
    func pluginSelection() -> [AssetID]
    func pluginNotify(_ plugin: PluginDescriptor, title: String, message: String?)
    /// Returns `true` once the user asked to stop the command.
    func pluginProgress(_ plugin: PluginDescriptor, done: Int, total: Int, message: String?) -> Bool
    func pluginShowPanel(_ panel: PluginPanel)
    func pluginClosePanel(pluginID: String, panelID: String)
    func pluginOpenCanvas(_ request: PluginCanvasRequest)
    func pluginPostToCanvas(pluginID: String, message: JSONValue)
    func pluginCloseCanvas(pluginID: String)
    func pluginLog(_ plugin: PluginDescriptor, level: String, message: String)
}

/// The `refbin.*` API, shared by both engines: a method name plus JSON parameters in,
/// JSON out, with the permission check in one place.
public struct PluginHostAPI: Sendable {
    public let plugin: PluginDescriptor
    public let settings: PluginSettingsStore
    public let environment: any PluginEnvironment
    public let dataDirectory: URL
    public let appVersion: String

    public init(plugin: PluginDescriptor, settings: PluginSettingsStore, environment: any PluginEnvironment,
                dataDirectory: URL, appVersion: String) {
        self.plugin = plugin
        self.settings = settings
        self.environment = environment
        self.dataDirectory = dataDirectory
        self.appVersion = appVersion
    }

    /// Every method and the permission it needs (`nil` = always allowed).
    public static let methods: [String: PluginPermission?] = [
        "app.info": nil, "log": nil,
        "selection.get": .selection, "items.get": .selection, "items.update": .selection,
        "items.path": .files, "items.add": .files,
        "folders.list": nil,
        "net.fetch": .network,
        "ui.notify": nil, "ui.progress": nil, "ui.showPanel": nil, "ui.closePanel": nil,
        "canvas.open": nil, "canvas.post": nil, "canvas.close": nil,
        "storage.get": nil, "storage.set": nil,
    ]

    public func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try await ChangeContext.$source.withValue(ChangeSource(kind: .plugin, name: plugin.name, session: plugin.id)) {
            try await dispatch(method, params)
        }
    }

    private func dispatch(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        guard let entry = Self.methods[method] else { throw PluginError.unknownMethod(method) }
        if let permission = entry { try require(permission) }
        guard settings.isEnabled(plugin.id) else { throw PluginError.disabled }

        switch method {
        case "app.info":
            return [
                "name": "Refbin", "version": .string(appVersion), "apiVersion": .number(Double(PluginManifest.supportedAPIVersion)),
                "language": .string(PluginLanguage.current), "pluginID": .string(plugin.id),
                "permissions": .array(settings.granted(plugin.id).sorted().map { .string($0.rawValue) }),
            ]
        case "log":
            let message = params["message"]?.string ?? params.string ?? params.jsonString
            let level = params["level"]?.string ?? "info"
            await environment.pluginLog(plugin, level: level, message: message)
            return .null
        case "selection.get":
            let ids = await environment.pluginSelection()
            return try await items(ids)
        case "items.get":
            return try await items(try ids(params))
        case "items.update":
            return try await update(params)
        case "items.path":
            guard let id = params["id"]?.int64 else { throw PluginError.invalidParams("\"id\" is required") }
            let session = try await library()
            guard let asset = try await session.asset(id: id) else { throw PluginError.invalidParams("no item \(id)") }
            return .string(session.fileURL(for: asset).path)
        case "items.add":
            return try await add(params)
        case "folders.list":
            let tree = try await library().folderTree()
            return try JSONValue.parse(RefbinRESTAPI.encode(tree.map(RefbinRESTAPI.folderJSON)))
        case "net.fetch":
            return try await fetch(params)
        case "ui.notify":
            let title = params["title"]?.string ?? plugin.name
            await environment.pluginNotify(plugin, title: title, message: params["message"]?.string)
            return .null
        case "ui.progress":
            let cancelled = await environment.pluginProgress(plugin, done: params["done"]?.int ?? 0, total: params["total"]?.int ?? 0,
                                                             message: params["message"]?.string)
            return ["cancelled": .bool(cancelled)]
        case "ui.showPanel":
            let id = params["id"]?.string ?? UUID().uuidString
            let panel = try PluginPanel(id: id, pluginID: plugin.id, schema: params)
            await environment.pluginShowPanel(panel)
            return .string(id)
        case "ui.closePanel":
            guard let id = params["id"]?.string ?? params.string else { throw PluginError.invalidParams("\"id\" is required") }
            await environment.pluginClosePanel(pluginID: plugin.id, panelID: id)
            return .null
        case "canvas.open":
            guard let entry = plugin.canvasURL else {
                throw PluginError.unsupported(String(localized: "This plugin does not declare a canvas.", bundle: .module))
            }
            let canvas = plugin.manifest.canvas
            await environment.pluginOpenCanvas(PluginCanvasRequest(
                pluginID: plugin.id, entryURL: entry, readAccessURL: plugin.directory,
                title: params["title"]?.string ?? plugin.name,
                width: params["width"]?.double ?? canvas?.width ?? 720,
                height: params["height"]?.double ?? canvas?.height ?? 520,
                allowsNetwork: settings.granted(plugin.id).contains(.network)))
            return .null
        case "canvas.post":
            await environment.pluginPostToCanvas(pluginID: plugin.id, message: params["message"] ?? params)
            return .null
        case "canvas.close":
            await environment.pluginCloseCanvas(pluginID: plugin.id)
            return .null
        case "storage.get":
            guard let key = params["key"]?.string else { throw PluginError.invalidParams("\"key\" is required") }
            return PluginStorage.shared.read(dataDirectory)[key] ?? .null
        case "storage.set":
            guard let key = params["key"]?.string else { throw PluginError.invalidParams("\"key\" is required") }
            try PluginStorage.shared.write(dataDirectory, key: key, value: params["value"] ?? .null)
            return .null
        default:
            throw PluginError.unknownMethod(method)
        }
    }

    func require(_ permission: PluginPermission) throws {
        guard settings.granted(plugin.id).contains(permission) else { throw PluginError.permissionDenied(permission) }
    }

    private func library() async throws -> LibrarySession {
        guard let session = await environment.pluginLibrary() else {
            throw PluginError.unsupported(String(localized: "No library is open.", bundle: .module))
        }
        return session
    }

    private func ids(_ params: JSONValue) throws -> [AssetID] {
        if let id = params["id"]?.int64 { return [id] }
        guard let array = params["ids"]?.array ?? params.array else { throw PluginError.invalidParams("\"ids\" is required") }
        return try array.map {
            guard let id = $0.int64 else { throw PluginError.invalidParams("ids must be numbers or numeric strings") }
            return id
        }
    }

    /// Item objects as in the Local REST API, plus `path` when the plugin may read files.
    private func items(_ ids: [AssetID]) async throws -> JSONValue {
        guard !ids.isEmpty else { return [] }
        let session = try await library()
        let withPaths = settings.granted(plugin.id).contains(.files)
        let root = session.rootURL
        let data = try await session.writer.read { db -> Data in
            let assets = try Asset.fetchAll(db, keys: ids)
            var items = try RefbinRESTAPI.items(db, assets: assets)
            if withPaths {
                for index in items.indices {
                    items[index]["path"] = root.appendingPathComponent(assets[index].relativePath).path
                }
            }
            return RefbinRESTAPI.encode(items)
        }
        // Keep the caller's order.
        guard case let .array(list) = try JSONValue.parse(data) else { return [] }
        let byID = Dictionary(list.compactMap { item in item["id"]?.string.map { ($0, item) } }, uniquingKeysWith: { a, _ in a })
        return .array(ids.compactMap { byID[String($0)] })
    }

    private func update(_ params: JSONValue) async throws -> JSONValue {
        let ids = try ids(params)
        let session = try await library()
        var change = AssetChange()
        if let rating = params["rating"]?.int ?? params["star"]?.int { change.rating = min(max(rating, 0), 5) }
        if let note = params["note"]?.string ?? params["annotation"]?.string { change.note = note }
        if let url = params["url"] ?? params["sourceURL"] { change.sourceURL = .some(url.string.flatMap { $0.isEmpty ? nil : $0 }) }
        try await session.recordingChanges(.edit) {
            if change != AssetChange() { try await session.update(ids, with: change) }
            if let tags = params["tags"]?.array {
                try await session.setTags(tags.compactMap(\.string), for: ids)
            }
            let add = params["addTags"]?.array?.compactMap(\.string) ?? []
            let remove = params["removeTags"]?.array?.compactMap(\.string) ?? []
            if !add.isEmpty || !remove.isEmpty {
                try await session.modifyTags(adding: add, removing: remove, for: ids)
            }
        }
        return try await items(ids)
    }

    private func add(_ params: JSONValue) async throws -> JSONValue {
        let session = try await library()
        let options = AddItemOptions(
            name: params["name"]?.string, sourceURL: params["website"]?.string ?? params["sourceURL"]?.string,
            note: params["note"]?.string ?? params["annotation"]?.string,
            tags: params["tags"]?.array?.compactMap(\.string) ?? [], rating: params["rating"]?.int)
        let folder = params["folderId"]?.int64
        let id: AssetID
        if let path = params["path"]?.string {
            guard path.hasPrefix("/") else { throw PluginError.invalidParams("\"path\" must be absolute") }
            id = try await session.addItem(fileAt: URL(fileURLWithPath: path), options: options, into: folder)
        } else if let string = params["url"]?.string, let url = URL(string: string) {
            if url.scheme?.lowercased() != "data" { try require(.network) }
            id = try await session.addItem(from: url, options: options, into: folder)
        } else {
            throw PluginError.invalidParams("\"path\" or \"url\" is required")
        }
        return .string(String(id))
    }

    static let maxFetchBytes = 32 << 20

    private func fetch(_ params: JSONValue) async throws -> JSONValue {
        guard let string = params["url"]?.string, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { throw PluginError.invalidParams("\"url\" must be an http(s) URL") }
        var request = URLRequest(url: url, timeoutInterval: params["timeout"]?.double ?? 30)
        request.httpMethod = params["method"]?.string?.uppercased() ?? "GET"
        for (name, value) in params["headers"]?.object ?? [:] { request.setValue(value.string, forHTTPHeaderField: name) }
        if let body = params["body"] {
            request.httpBody = body.string.map { Data($0.utf8) } ?? body.data
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard data.count <= Self.maxFetchBytes else { throw URLError(.dataLengthExceedsMaximum) }
        let http = response as? HTTPURLResponse
        var headers: [String: JSONValue] = [:]
        for (name, value) in http?.allHeaderFields ?? [:] { headers[String(describing: name).lowercased()] = .string(String(describing: value)) }
        let body: JSONValue = switch params["responseType"]?.string ?? "text" {
        case "base64": .string(data.base64EncodedString())
        case "json": (try? JSONValue.parse(data)) ?? .null
        default: .string(String(decoding: data, as: UTF8.self))
        }
        return ["status": .number(Double(http?.statusCode ?? 0)), "headers": .object(headers), "body": body]
    }
}

/// Small per-plugin key–value store (`storage.json` in the plugin's data folder).
final class PluginStorage: @unchecked Sendable {
    static let shared = PluginStorage()
    private let lock = NSLock()
    static let maxBytes = 4 << 20

    func read(_ directory: URL) -> [String: JSONValue] {
        lock.withLock { load(directory) }
    }

    func write(_ directory: URL, key: String, value: JSONValue) throws {
        try lock.withLock {
            var values = load(directory)
            values[key] = value.isNull ? nil : value
            let data = JSONValue.object(values).data
            guard data.count <= Self.maxBytes else { throw PluginError.invalidParams("storage is limited to 4 MB") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("storage.json"), options: .atomic)
        }
    }

    private func load(_ directory: URL) -> [String: JSONValue] {
        (try? JSONValue.parse(Data(contentsOf: directory.appendingPathComponent("storage.json"))))?.object ?? [:]
    }
}

/// What both engines implement.
public protocol PluginEngine: AnyObject, Sendable {
    /// Runs a manifest command. `context` carries `{"command", "selection": [ids]}`.
    func run(command: String, context: JSONValue) async throws -> JSONValue
    /// Delivers a UI event: `ui.action`, `ui.closed`, `canvas.message`, `canvas.closed`.
    func deliver(event: String, payload: JSONValue) async
    /// Asks the running command to stop.
    func cancel() async
    /// Releases everything (the JS context, or the process).
    func shutdown() async
    var isActive: Bool { get async }
}
