import Foundation
import GRDB

/// The Refbin Local REST API.
///
/// Every endpoint is served under `/api/v1/…`; the unversioned `/api/…` form maps to the
/// same handlers. Responses use the envelope `{"status": "success", "data": …}` (or
/// `{"status": "error", "message": …}`); ids are Refbin's integer ids as strings.
public struct RefbinRESTAPI: Sendable {
    public typealias SessionProvider = @Sendable () async -> LibrarySession?

    let session: SessionProvider
    let applicationVersion: String
    let buildVersion: String
    /// Confirms permanent deletions with the user; `nil` disables `item/deletePermanently`.
    let authorizer: (any DeletionAuthorizer)?

    /// Most items one permanent deletion may cover.
    public static let maxPermanentDeletions = 500

    public init(applicationVersion: String, buildVersion: String, authorizer: (any DeletionAuthorizer)? = nil,
                session: @escaping SessionProvider) {
        self.session = session
        self.applicationVersion = applicationVersion
        self.buildVersion = buildVersion
        self.authorizer = authorizer
    }

    /// Endpoints that never need the token (they reveal nothing about the library).
    public static let publicPaths: Set<String> = ["/api/application/info"]

    /// `/api/v1/item/list` → `/api/item/list`.
    public static func canonicalPath(_ path: String) -> String {
        path.hasPrefix("/api/v1/") ? "/api/" + path.dropFirst("/api/v1/".count) : path
    }

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        var request = request
        request.path = Self.canonicalPath(request.path)
        do {
            return try await ChangeContext.$source.withValue(Self.changeSource(of: request)) {
                try await route(request)
            }
        } catch let error as HTTPError {
            return error.response
        } catch let error as RefbinError {
            return .error(400, error.localizedDescription)
        } catch {
            return .error(500, error.localizedDescription)
        }
    }

    /// Who the edits of a request are recorded as: refbin-mcp sends the AI client's name
    /// (`X-Refbin-Client`) and a per-process `X-Refbin-Session`; other callers are named by User-Agent.
    static func changeSource(of request: HTTPRequest) -> ChangeSource {
        let agent = request.headers["user-agent"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if agent.hasPrefix("refbin-mcp") {
            let client = request.headers["x-refbin-client"]?.trimmingCharacters(in: .whitespaces)
            return ChangeSource(kind: .assistant, name: client?.isEmpty == false ? client : nil,
                                session: request.headers["x-refbin-session"])
        }
        return ChangeSource(kind: .api, name: agent.isEmpty ? nil : agent)
    }

    private func route(_ request: HTTPRequest) async throws -> HTTPResponse {
        let get = request.method == "GET"
        let post = request.method == "POST"
        switch request.path {
        case "/api/application/info" where get:
            return .success([
                "application": "Refbin", "version": applicationVersion, "buildVersion": buildVersion,
                "prereleaseVersion": NSNull(), "platform": "darwin",
                "execPath": Bundle.main.bundlePath,
            ])
        case "/api/item/addFromURL" where post: return try await addFromURLs(request, single: true)
        case "/api/item/addFromURLs" where post: return try await addFromURLs(request, single: false)
        case "/api/item/addFromPath" where post: return try await addFromPaths(request, single: true)
        case "/api/item/addFromPaths" where post: return try await addFromPaths(request, single: false)
        case "/api/item/list" where get: return try await list(request)
        case "/api/item/info" where get: return try await info(request)
        case "/api/item/thumbnail" where get: return try await thumbnail(request)
        case "/api/item/similar" where get: return try await similar(request)
        case "/api/item/update" where post: return try await update(request)
        case "/api/item/updateMany" where post: return try await updateMany(request)
        case "/api/item/moveToTrash" where post: return try await moveToTrash(request)
        case "/api/item/deletePermanently" where post: return try await deletePermanently(request)
        case "/api/folder/list" where get: return try await folderList()
        case "/api/folder/create" where post: return try await folderCreate(request)
        case "/api/folder/rename" where post: return try await folderRename(request)
        case "/api/library/info" where get: return try await libraryInfo()
        case "/api/tag/list" where get: return try await tagList()
        case "/api/smartFolder/list" where get: return try await smartFolderList()
        default:
            let known = ["/api/application/info", "/api/item/addFromURL", "/api/item/addFromURLs", "/api/item/addFromPath",
                         "/api/item/addFromPaths", "/api/item/list", "/api/item/info", "/api/item/thumbnail", "/api/item/similar",
                         "/api/item/update", "/api/item/updateMany", "/api/item/moveToTrash", "/api/item/deletePermanently", "/api/folder/list", "/api/folder/create",
                         "/api/folder/rename", "/api/library/info", "/api/tag/list", "/api/smartFolder/list"]
            return known.contains(request.path)
                ? .error(405, "Method \(request.method) is not allowed for \(request.path).")
                : .error(404, "Unknown endpoint \(request.path).")
        }
    }

    private func library() async throws -> LibrarySession {
        guard let session = await session() else { throw HTTPError.unavailable("No library is open in Refbin.") }
        return session
    }

    // MARK: - Items

    private func options(_ json: [String: Any]) -> AddItemOptions {
        AddItemOptions(
            name: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            sourceURL: json["website"] as? String,
            note: json["annotation"] as? String,
            tags: json["tags"] as? [String] ?? [],
            rating: Self.int(json["star"]))
    }

    private func addFromURLs(_ request: HTTPRequest, single: Bool) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        let entries: [[String: Any]] = single ? [body] : (body["items"] as? [[String: Any]] ?? [])
        guard !entries.isEmpty else { throw HTTPError.badRequest("No items given.") }
        let folder = try Self.optionalID(body["folderId"])
        var prepared: [(URL, [String: String], AddItemOptions)] = []
        for entry in entries {
            guard let string = entry["url"] as? String, let url = URL(string: string) else {
                throw HTTPError.badRequest("Every item needs a \"url\".")
            }
            prepared.append((url, entry["headers"] as? [String: String] ?? [:], options(entry)))
        }
        let results = try await library().addItems(fromURLs: prepared, into: folder)
        return addResponse(results, single: single)
    }

    private func addFromPaths(_ request: HTTPRequest, single: Bool) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        let entries: [[String: Any]] = single ? [body] : (body["items"] as? [[String: Any]] ?? [])
        guard !entries.isEmpty else { throw HTTPError.badRequest("No items given.") }
        let folder = try Self.optionalID(body["folderId"])
        var prepared: [(URL, AddItemOptions)] = []
        for entry in entries {
            guard let path = entry["path"] as? String, path.hasPrefix("/") else {
                throw HTTPError.badRequest("Every item needs an absolute \"path\".")
            }
            prepared.append((URL(fileURLWithPath: path), options(entry)))
        }
        let results = try await library().addItems(prepared, into: folder)
        return addResponse(results, single: single)
    }

    private func addResponse(_ results: [Result<AssetID, Error>], single: Bool) -> HTTPResponse {
        if single {
            switch results[0] {
            case let .success(id): return .success(String(id))
            case let .failure(error): return .error(400, error.localizedDescription)
            }
        }
        let ids = results.map { result -> Any in (try? result.get()).map { String($0) } ?? NSNull() }
        let failures = results.compactMap { result -> String? in
            if case let .failure(error) = result { return error.localizedDescription }
            return nil
        }
        var response = HTTPResponse.success(ids)
        if !failures.isEmpty, var object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] {
            object["errors"] = failures
            response = .json(object)
        }
        return response
    }

    private func info(_ request: HTTPRequest) async throws -> HTTPResponse {
        let id = try Self.requiredID(request.query["id"], name: "id")
        let session = try await library()
        guard let asset = try await session.asset(id: id) else { throw HTTPError.notFound("No item with id \(id).") }
        let filePath = session.fileURL(for: asset).path
        let item = try await session.writer.read { db in
            try Self.items(db, ids: [id]).first.map { item -> Data in
                var item = item
                item["filePath"] = filePath
                return Self.encode(item)
            }
        }
        guard let item else { throw HTTPError.notFound("No item with id \(id).") }
        return .success(raw: item)
    }

    private func list(_ request: HTTPRequest) async throws -> HTTPResponse {
        let query = request.query
        let limit = min(max(Int(query["limit"] ?? "") ?? 200, 1), 1000)
        let offset = max(Int(query["offset"] ?? "") ?? 0, 0)
        var conditions: [FilterCondition] = []
        if let ext = query["ext"], !ext.isEmpty {
            conditions.append(FilterCondition(field: .format, op: .includesAny, strings: ext.split(separator: ",").map { $0.lowercased() }))
        }
        if let folders = query["folders"], !folders.isEmpty {
            conditions.append(FilterCondition(field: .folder, op: .includesAny, ids: try folders.split(separator: ",").map { try Self.requiredID(String($0), name: "folders") }))
        }
        if let star = query["star"], !star.isEmpty {
            guard let minimum = Int(star), (0...5).contains(minimum) else { throw HTTPError.badRequest("\"star\" must be 0–5.") }
            conditions.append(FilterCondition(field: .rating, op: .atLeast, number: Double(minimum)))
        }
        if let hex = query["color"], !hex.isEmpty {
            guard let color = LabColor(hex: hex) else { throw HTTPError.badRequest("\"color\" must be a hex colour such as #3366FF.") }
            let tolerance = Double(query["colorTolerance"] ?? "").map { min(max($0, 1), 60) } ?? FilterCondition.defaultColorTolerance
            conditions.append(.color(color, tolerance: tolerance))
        }
        if let ocr = query["ocr"], !ocr.isEmpty {
            conditions.append(FilterCondition(field: .ocrText, op: .contains, text: ocr))
        }
        var scope = AssetQuery.Scope.all
        if let smart = query["smartFolder"], !smart.isEmpty {
            scope = .smartFolder(try Self.requiredID(smart, name: "smartFolder"))
        }
        let session = try await library()
        if let tags = query["tags"], !tags.isEmpty {
            let names = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let ids = try await session.writer.read { db in
                try names.map { try TagID.fetchOne(db, sql: "SELECT id FROM tag WHERE name = ? COLLATE NOCASE", arguments: [$0]) ?? -1 }
            }
            conditions.append(FilterCondition(field: .tags, op: .includesAll, ids: ids))
        }
        let assetQuery = AssetQuery(
            scope: scope,
            text: query["keyword"] ?? "",
            sort: Self.sort(query["orderBy"]),
            limit: offset + limit,
            filter: AssetFilter(match: .all, conditions: conditions))
        let assets = Array(try await session.assets(matching: assetQuery).dropFirst(offset))
        let items = try await session.writer.read { db in Self.encode(try Self.items(db, assets: assets)) }
        return .success(raw: items)
    }

    /// Items that look like `id`, most similar first (needs the item's on-device analysis).
    private func similar(_ request: HTTPRequest) async throws -> HTTPResponse {
        let id = try Self.requiredID(request.query["id"], name: "id")
        let limit = min(max(Int(request.query["limit"] ?? "") ?? 30, 1), 200)
        let session = try await library()
        guard try await session.asset(id: id) != nil else { throw HTTPError.notFound("No item with id \(id).") }
        let ranked = try await session.assets(matching: AssetQuery(limit: limit + 1, similarity: .asset(id)))
            .filter { $0.id != id }.prefix(limit)
        let items = try await session.writer.read { db in Self.encode(try Self.items(db, assets: Array(ranked))) }
        return .success(raw: items)
    }

    private func thumbnail(_ request: HTTPRequest) async throws -> HTTPResponse {
        let id = try Self.requiredID(request.query["id"], name: "id")
        let file = try await library().thumbnailFile(for: id)
        // The cached file's path by default; `raw=1` returns the image itself.
        if request.query["raw"] == "1" {
            let data = try Data(contentsOf: file)
            let type = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            return HTTPResponse(headers: ["Content-Type": type], body: data)
        }
        return .success(file.path)
    }

    private func update(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        let id = try Self.requiredID(body["id"], name: "id")
        let session = try await library()
        guard try await session.asset(id: id) != nil else { throw HTTPError.notFound("No item with id \(id).") }
        try await session.recordingChanges(.edit) { try await Self.applyEdit(body, to: [id], session) }
        let item = try await session.writer.read { db in Self.encode(try Self.items(db, ids: [id]).first ?? NSNull()) }
        return .success(raw: item)
    }

    /// Most items one `item/updateMany` request may change.
    public static let maxBatchUpdate = 500

    /// The same edit applied to many items, recorded as one batch in the change history.
    private func updateMany(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        guard let raw = body["itemIds"] as? [Any], !raw.isEmpty else { throw HTTPError.badRequest("\"itemIds\" must be a non-empty array.") }
        guard raw.count <= Self.maxBatchUpdate else {
            throw HTTPError.badRequest("Update at most \(Self.maxBatchUpdate) items per request.")
        }
        let ids = Array(Set(try raw.map { try Self.requiredID($0, name: "itemIds") })).sorted()
        guard ["tags", "addTags", "removeTags", "star", "annotation", "url"].contains(where: { body[$0] != nil }) else {
            throw HTTPError.badRequest("Nothing to change: give tags, addTags, removeTags, star, annotation or url.")
        }
        let session = try await library()
        let existing = try await session.writer.read { db in
            try Set(AssetID.fetchAll(db, sql: "SELECT id FROM asset WHERE id IN (SELECT value FROM json_each(?))",
                                     arguments: ["[" + ids.map(String.init).joined(separator: ",") + "]"]))
        }
        let missing = ids.filter { !existing.contains($0) }
        guard missing.isEmpty else {
            throw HTTPError.notFound("No item with id \(missing.map(String.init).joined(separator: ", ")). Nothing was changed.")
        }
        let changeID = try await session.recordingChanges(.edit) { try await Self.applyEdit(body, to: ids, session) }
        var changed = 0
        if let changeID { changed = try await session.changeSet(id: changeID)?.itemCount ?? 0 }
        return .success(["updated": changed, "changeId": changeID.map { String($0) } ?? NSNull()] as [String: Any])
    }

    /// Applies the edit fields of an `item/update` or `item/updateMany` body.
    static func applyEdit(_ body: [String: Any], to ids: [AssetID], _ session: LibrarySession) async throws {
        var change = AssetChange()
        if let note = body["annotation"] as? String { change.note = note }
        if let url = body["url"] as? String { change.sourceURL = .some(url.isEmpty ? nil : url) }
        if let star = Self.int(body["star"]) { change.rating = star }
        if change != AssetChange() { try await session.update(ids, with: change) }
        if let tags = body["tags"] as? [String] { try await session.setTags(tags, for: ids) }
        let add = body["addTags"] as? [String] ?? [], remove = body["removeTags"] as? [String] ?? []
        if !add.isEmpty || !remove.isEmpty { try await session.modifyTags(adding: add, removing: remove, for: ids) }
    }

    private func moveToTrash(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        guard let raw = body["itemIds"] as? [Any], !raw.isEmpty else { throw HTTPError.badRequest("\"itemIds\" must be a non-empty array.") }
        let ids = try raw.map { try Self.requiredID($0, name: "itemIds") }
        try await library().moveToTrash(ids)
        return .success()
    }

    /// Deletes items and their files for good, after the user confirms with their Mac
    /// password or Touch ID in Refbin. Nothing is deleted when they cancel or the prompt times out.
    private func deletePermanently(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        guard let raw = body["itemIds"] as? [Any], !raw.isEmpty else { throw HTTPError.badRequest("\"itemIds\" must be a non-empty array.") }
        guard raw.count <= Self.maxPermanentDeletions else {
            throw HTTPError.badRequest("Delete at most \(Self.maxPermanentDeletions) items per request.")
        }
        let ids = try raw.map { try Self.requiredID($0, name: "itemIds") }
        guard let authorizer else {
            return .error(501, "Permanent deletion is not available in this copy of Refbin. Nothing was deleted.")
        }
        let session = try await library()
        let assets: [Asset]
        do {
            assets = try await session.assetsForPermanentDeletion(ids)
        } catch let error as PermanentDeletionError {
            throw HTTPError.notFound(error.localizedDescription + " Nothing was deleted.")
        }

        let agent = request.headers["user-agent"] ?? ""
        let deletion = DeletionRequest(
            count: assets.count,
            sampleNames: assets.prefix(3).map(\.fileName),
            requester: agent.hasPrefix("refbin-mcp") ? .aiAssistant : .otherApp)
        switch await authorizer.authorize(deletion) {
        case .approved:
            break
        case .denied:
            return Self.refusal(403, "denied", "The user did not approve the permanent deletion (cancelled or authentication failed). Nothing was deleted.")
        case .timedOut:
            return Self.refusal(403, "timeout", "No one confirmed the permanent deletion in time. Nothing was deleted.")
        case let .unavailable(reason):
            return Self.refusal(503, "unavailable", "Permanent deletion needs the Mac password or Touch ID, which is unavailable (\(reason)). Nothing was deleted.")
        }

        // Items may have changed while the prompt was open: delete only those still here.
        let current = try await session.writer.read { db in try Asset.fetchAll(db, keys: ids) }
        let result = try await session.deletePermanently(current)
        var data: [String: Any] = ["deleted": result.deleted.map(String.init)]
        if !result.failed.isEmpty {
            data["failed"] = Dictionary(uniqueKeysWithValues: result.failed.map { (String($0.key), $0.value) })
        }
        return .success(data)
    }

    private static func refusal(_ status: Int, _ reason: String, _ message: String) -> HTTPResponse {
        .json(["status": "error", "reason": reason, "message": message], status: status)
    }

    // MARK: - Folders & library

    private func folderList() async throws -> HTTPResponse {
        let tree = try await library().folderTree()
        return .success(tree.map(Self.folderJSON))
    }

    private func folderCreate(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        guard let name = body["folderName"] as? String else { throw HTTPError.badRequest("\"folderName\" is required.") }
        let parent = try Self.optionalID(body["parent"])
        let folder = try await library().createFolder(named: name, parent: parent)
        return .success(Self.folderJSON(FolderNode(folder: folder, children: nil, assetCount: 0)))
    }

    private func folderRename(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try request.jsonBody()
        let id = try Self.requiredID(body["folderId"], name: "folderId")
        guard let name = body["newName"] as? String else { throw HTTPError.badRequest("\"newName\" is required.") }
        let folder = try await library().renameFolder(id, to: name)
        return .success(Self.folderJSON(FolderNode(folder: folder, children: nil, assetCount: 0)))
    }

    private func libraryInfo() async throws -> HTTPResponse {
        let session = try await library()
        let tree = try await session.folderTree()
        let catalog = try await session.writer.read { db in try LibrarySession.tagCatalog(db) }
        let smartFolders = try await session.writer.read { db in try SmartFolder.order(Column("sortIndex")).fetchAll(db) }
        let groups: [[String: Any]] = catalog.groups.map { group in
            [
                "id": String(group.id ?? 0), "name": group.name, "color": group.color ?? "",
                "tags": catalog.tags(in: group.id).map(\.tag.name),
            ]
        }
        return .success([
            "folders": tree.map(Self.folderJSON),
            "smartFolders": smartFolders.map { ["id": String($0.id ?? 0), "name": $0.name] },
            "quickAccess": [],
            "tagsGroups": groups,
            "modificationTime": Int64(Date().timeIntervalSince1970 * 1000),
            "applicationVersion": applicationVersion,
            "library": ["name": session.descriptor.name, "path": session.rootURL.path],
        ])
    }

    private func tagList() async throws -> HTTPResponse {
        let catalog = try await library().writer.read { db in try LibrarySession.tagCatalog(db) }
        let groupNames = Dictionary(catalog.groups.compactMap { group in group.id.map { ($0, group.name) } }) { first, _ in first }
        return .success(catalog.tags.map { usage -> [String: Any] in
            ["name": usage.tag.name, "count": usage.count, "group": usage.tag.groupID.flatMap { groupNames[$0] } ?? NSNull()]
        })
    }

    private func smartFolderList() async throws -> HTTPResponse {
        let folders = try await library().writer.read { db in try SmartFolder.order(Column("sortIndex")).fetchAll(db) }
        return .success(folders.map { ["id": String($0.id ?? 0), "name": $0.name] })
    }

    // MARK: - JSON shapes

    /// JSON bytes of a Foundation object (so non-Sendable dictionaries never cross actors).
    static func encode(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])) ?? Data("null".utf8)
    }

    static func folderJSON(_ node: FolderNode) -> [String: Any] {
        [
            "id": String(node.folder.id ?? 0),
            "name": node.folder.name,
            "description": "",
            "children": (node.children ?? []).map(folderJSON),
            "modificationTime": 0,
            "tags": [],
            "imageCount": node.assetCount,
        ]
    }

    static func items(_ db: Database, ids: [AssetID]) throws -> [[String: Any]] {
        try items(db, assets: Asset.fetchAll(db, keys: ids))
    }

    /// Item objects, with tags and palettes fetched in one query each.
    static func items(_ db: Database, assets: [Asset]) throws -> [[String: Any]] {
        let ids = assets.compactMap(\.id)
        guard !ids.isEmpty else { return [] }
        let idList = "(" + ids.map(String.init).joined(separator: ",") + ")"
        var tags: [AssetID: [String]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT assetTag.assetID AS id, tag.name AS name FROM assetTag JOIN tag ON tag.id = assetTag.tagID
            WHERE assetTag.assetID IN \(idList) ORDER BY tag.name COLLATE NOCASE
            """) {
            tags[row["id"], default: []].append(row["name"])
        }
        var palettes: [AssetID: [[String: Any]]] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT assetID, l, a, b, ratio FROM assetColor WHERE assetID IN \(idList) ORDER BY assetID, rank") {
            let rgb = LabColor(l: row["l"], a: row["a"], b: row["b"]).rgb
            let channel = { (value: Double) in Int((min(max(value, 0), 1) * 255).rounded()) }
            palettes[row["assetID"], default: []].append([
                "color": [channel(rgb.red), channel(rgb.green), channel(rgb.blue)],
                "ratio": Int(((row["ratio"] as Double) * 100).rounded()),
            ])
        }
        return assets.map { asset in
            let id = asset.id ?? 0
            var item: [String: Any] = [
                "id": String(id),
                "name": (asset.fileName as NSString).deletingPathExtension,
                "ext": asset.fileExtension,
                "size": asset.fileSize,
                "tags": tags[id] ?? [],
                "folders": asset.folderID.map { [String($0)] } ?? [],
                "isDeleted": asset.isTrashed,
                "url": asset.sourceURL ?? "",
                "annotation": asset.note,
                "btime": milliseconds(asset.importedAt),
                "mtime": milliseconds(asset.fileModifiedAt),
                "modificationTime": milliseconds(asset.fileModifiedAt),
                "lastModified": milliseconds(asset.fileModifiedAt),
                "palettes": palettes[id] ?? [],
                "noThumbnail": false,
            ]
            if let width = asset.width { item["width"] = width }
            if let height = asset.height { item["height"] = height }
            if asset.rating > 0 { item["star"] = asset.rating }
            return item
        }
    }

    // MARK: - Parsing helpers

    static func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: number.intValue
        case let string as String: Int(string)
        default: nil
        }
    }

    static func requiredID(_ value: Any?, name: String) throws -> Int64 {
        switch value {
        case let number as NSNumber: return number.int64Value
        case let string as String:
            if let id = Int64(string.trimmingCharacters(in: .whitespaces)) { return id }
        default: break
        }
        throw HTTPError.badRequest("\"\(name)\" must be a Refbin item or folder id.")
    }

    static func optionalID(_ value: Any?) throws -> Int64? {
        if value == nil || value is NSNull { return nil }
        if let string = value as? String, string.isEmpty { return nil }
        return try requiredID(value, name: "folderId")
    }

    static func sort(_ orderBy: String?) -> AssetQuery.Sort {
        switch orderBy?.uppercased() {
        case "CREATEDATE": .importedOldest
        case "NAME", "-NAME": .nameAscending
        case "FILESIZE", "-FILESIZE": .sizeLargest
        case "MTIME", "-MTIME": .modifiedNewest
        case "STAR", "-STAR": .ratingHighest
        default: .importedNewest
        }
    }
}
