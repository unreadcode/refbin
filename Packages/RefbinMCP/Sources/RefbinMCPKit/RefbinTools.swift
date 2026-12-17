import Foundation
import MCP

/// The MCP tools refbin-mcp exposes. Every tool maps to a Refbin Local REST API call.
///
/// Safety: `move_to_trash` is the normal way to remove items (reversible). `delete_permanently`
/// is irreversible and only goes through after the user confirms with Touch ID or their Mac
/// password in a prompt shown by Refbin.app itself; refbin-mcp cannot bypass it.
public enum RefbinTools {
    // MARK: - Definitions

    public static let all: [Tool] = [
        Tool(
            name: "search_assets",
            description: """
                Search the library open in Refbin. All filters are combined with AND. `query` matches file \
                names, notes, source URLs, tags and text recognised in images (OCR); `ocr_text` searches only \
                text in images. Returns compact item summaries, newest first unless `sort` is given.
                """,
            inputSchema: schema([
                "query": string("Words to look for in names, notes, source URLs, tags and OCR text."),
                "ocr_text": string("Only items whose recognised in-image text contains this."),
                "tags": array(of: string("Tag name"), "Items must have all of these tags."),
                "color": string("Dominant colour as hex, e.g. #1E88E5."),
                "color_tolerance": number("How close the colour must be (ΔE 2000, 1–60, default 15)."),
                "min_rating": integer("Minimum star rating, 1–5.", minimum: 0, maximum: 5),
                "folder_id": string("Only items in this folder (ids from list_folders)."),
                "smart_folder_id": string("Only items matching this smart folder (ids from list_smart_folders)."),
                "extensions": array(of: string("File extension without dot"), "e.g. [\"png\", \"jpg\"]."),
                "sort": enumeration(["newest", "oldest", "name", "modified", "size", "rating"], "Sort order."),
                "limit": integer("Maximum results (1–200, default 30).", minimum: 1, maximum: 200),
                "offset": integer("Skip this many results, for paging.", minimum: 0, maximum: nil),
            ]),
            annotations: .init(title: "Search Assets", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "find_similar_assets",
            description: "Items that look similar to the given item, most similar first (uses Refbin's on-device image analysis).",
            inputSchema: schema([
                "id": string("Item id."),
                "limit": integer("Maximum results (1–100, default 20).", minimum: 1, maximum: 100),
            ], required: ["id"]),
            annotations: .init(title: "Find Similar Assets", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "get_asset_info",
            description: "Full details of one item: file path, size, dimensions, tags, rating, note, source URL, colours. Set include_thumbnail to also receive a small preview image.",
            inputSchema: schema([
                "id": string("Item id."),
                "include_thumbnail": boolean("Also return the item's thumbnail image."),
            ], required: ["id"]),
            annotations: .init(title: "Get Asset Info", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "list_folders",
            description: "The library's folder tree with ids and item counts.",
            inputSchema: schema([:]),
            annotations: .init(title: "List Folders", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "list_tags",
            description: "All tags with how many items use them and their tag group.",
            inputSchema: schema([:]),
            annotations: .init(title: "List Tags", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "list_smart_folders",
            description: "Saved smart folders (saved searches) with their ids.",
            inputSchema: schema([:]),
            annotations: .init(title: "List Smart Folders", readOnlyHint: true, openWorldHint: false)
        ),
        Tool(
            name: "import_from_path",
            description: "Add image files from this Mac to the library (the files are copied into managed libraries; mounted folders keep them in place).",
            inputSchema: schema(importProperties.merging([
                "paths": array(of: string("Absolute file path"), "Absolute paths of the files to import (max 100)."),
            ]) { $1 }, required: ["paths"]),
            annotations: .init(title: "Import Files", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
        ),
        Tool(
            name: "import_from_url",
            description: "Download an image from the web into the library. The page or image URL is kept as the item's source.",
            inputSchema: schema(importProperties.merging([
                "url": string("http(s) URL of the image."),
            ]) { $1 }, required: ["url"]),
            annotations: .init(title: "Import from URL", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true)
        ),
        Tool(
            name: "create_folder",
            description: "Create a folder (optionally inside another folder).",
            inputSchema: schema([
                "name": string("Folder name."),
                "parent_id": string("Parent folder id; omit for the top level."),
            ], required: ["name"]),
            annotations: .init(title: "Create Folder", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
        ),
        Tool(
            name: "update_asset",
            description: "Change an item's tags, rating, note or source URL. Use add_tags/remove_tags to edit tags without replacing the others; `tags` replaces them all. To make the same change to several items, use update_assets instead. Every change is recorded in Refbin's History, where the user can review and undo it.",
            inputSchema: schema([
                "id": string("Item id."),
                "tags": array(of: string("Tag name"), "Replace all tags with these."),
                "add_tags": array(of: string("Tag name"), "Tags to add."),
                "remove_tags": array(of: string("Tag name"), "Tags to remove."),
                "rating": integer("Star rating 0–5 (0 clears it).", minimum: 0, maximum: 5),
                "note": string("Note text (replaces the existing note)."),
                "source_url": string("Source URL; an empty string clears it."),
            ], required: ["id"]),
            annotations: .init(title: "Update Asset", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
        ),
        Tool(
            name: "update_assets",
            description: """
                Make the same change to many items at once (up to 500): add or remove tags, replace all tags, set the rating, \
                note or source URL. The whole call is recorded as ONE entry in Refbin's History (Window > History), where the \
                user can see every item it touched, with before and after values, and undo it in one step. Prefer this to \
                calling update_asset in a loop. Tell the user what you changed; the result's change_id names the entry.
                """,
            inputSchema: schema([
                "ids": array(of: string("Item id"), "Items to change (max 500)."),
                "tags": array(of: string("Tag name"), "Replace all tags of every item with these."),
                "add_tags": array(of: string("Tag name"), "Tags to add."),
                "remove_tags": array(of: string("Tag name"), "Tags to remove."),
                "rating": integer("Star rating 0–5 (0 clears it).", minimum: 0, maximum: 5),
                "note": string("Note text (replaces the existing note)."),
                "source_url": string("Source URL; an empty string clears it."),
            ], required: ["ids"]),
            annotations: .init(title: "Update Assets", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
        ),
        Tool(
            name: "move_to_trash",
            description: "Move items to Refbin's trash. This is reversible: the user can restore them in Refbin. Nothing is permanently deleted.",
            inputSchema: schema([
                "ids": array(of: string("Item id"), "Items to move to the trash (max 500)."),
            ], required: ["ids"]),
            annotations: .init(title: "Move to Trash", readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false)
        ),
        Tool(
            name: "delete_permanently",
            description: """
                Permanently delete items AND their files from disk. IRREVERSIBLE. Only call this when the user has                 explicitly asked to delete permanently (or to skip the trash); otherwise use move_to_trash. Refbin                 shows the user a macOS password / Touch ID prompt naming the files; if they cancel or do not answer                 within 45 seconds, nothing is deleted and this tool returns an error. Do not retry a refusal unless                 the user asks you to.
                """,
            inputSchema: schema([
                "ids": array(of: string("Item id"), "Items to delete permanently (max 500)."),
            ], required: ["ids"]),
            annotations: .init(title: "Delete Permanently", readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
        ),
    ]

    private static let importProperties: [String: Value] = [
        "folder_id": string("Folder to put the items in; omit for the library root."),
        "name": string("Item name (without extension)."),
        "tags": array(of: string("Tag name"), "Tags to add."),
        "rating": integer("Star rating 1–5.", minimum: 0, maximum: 5),
        "note": string("Note."),
        "source_url": string("Where the image came from."),
    ]

    // MARK: - Calls

    /// Runs a tool. Errors become `isError` results with a message the model can act on.
    public static func call(_ name: String, arguments: [String: Value], client: RefbinAPIClient) async -> CallTool.Result {
        do {
            return try await dispatch(name, Arguments(arguments), client: client)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
        }
    }

    private static func dispatch(_ name: String, _ args: Arguments, client: RefbinAPIClient) async throws -> CallTool.Result {
        switch name {
        case "search_assets":
            let limit = try args.int("limit", in: 1...200) ?? 30
            let query: [String: String?] = [
                "keyword": try args.string("query"),
                "ocr": try args.string("ocr_text"),
                "tags": try args.strings("tags")?.joined(separator: ","),
                "color": try args.string("color"),
                "colorTolerance": try args.double("color_tolerance").map { String($0) },
                "star": try args.int("min_rating", in: 0...5).map(String.init),
                "folders": try args.id("folder_id"),
                "smartFolder": try args.id("smart_folder_id"),
                "ext": try args.strings("extensions")?.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.joined(separator: ","),
                "orderBy": try sortKey(args.string("sort")),
                "limit": String(limit),
                "offset": try args.int("offset", in: 0...1_000_000).map(String.init),
            ]
            let items = try await client.get("item/list", query: query).arrayValue ?? []
            return json(["count": .int(items.count), "items": .array(items.map(summary))])

        case "find_similar_assets":
            let id = try args.requiredID("id")
            let limit = try args.int("limit", in: 1...100) ?? 20
            let items = try await client.get("item/similar", query: ["id": id, "limit": String(limit)]).arrayValue ?? []
            return json(["count": .int(items.count), "items": .array(items.map(summary))])

        case "get_asset_info":
            let id = try args.requiredID("id")
            let item = try await client.get("item/info", query: ["id": id])
            var content: [Tool.Content] = [.text(text: encode(details(item)), annotations: nil, _meta: nil)]
            if try args.bool("include_thumbnail") == true {
                let data = try await client.data("item/thumbnail", query: ["id": id, "raw": "1"])
                let png = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
                content.append(.image(data: data.base64EncodedString(), mimeType: png ? "image/png" : "image/jpeg", annotations: nil, _meta: nil))
            }
            return .init(content: content, isError: false)

        case "list_folders":
            let tree = try await client.get("folder/list").arrayValue ?? []
            return json(["folders": .array(tree.map(folder))])

        case "list_tags":
            return json(["tags": try await client.get("tag/list")])

        case "list_smart_folders":
            return json(["smart_folders": try await client.get("smartFolder/list")])

        case "import_from_path":
            guard let paths = try args.strings("paths"), !paths.isEmpty else { throw RefbinMCPError.invalidArgument("`paths` must list at least one absolute path.") }
            guard paths.count <= 100 else { throw RefbinMCPError.invalidArgument("Import at most 100 files per call.") }
            var items: [Value] = []
            for path in paths {
                let expanded = (path as NSString).expandingTildeInPath
                guard expanded.hasPrefix("/") else { throw RefbinMCPError.invalidArgument("\"\(path)\" is not an absolute path.") }
                var entry = try importOptions(args)
                entry["path"] = .string(expanded)
                items.append(.object(entry))
            }
            var body: [String: Value] = ["items": .array(items)]
            if let folder = try args.id("folder_id") { body["folderId"] = .string(folder) }
            let ids = try await client.post("item/addFromPaths", body: body).arrayValue ?? []
            let results = zip(paths, ids).map { path, id -> Value in
                id == .null ? .object(["path": .string(path), "error": .string("Could not import this file.")])
                    : .object(["path": .string(path), "id": id])
            }
            let imported = ids.filter { $0 != .null }.count
            return .init(content: [.text(text: encode(["imported": .int(imported), "results": .array(results)]), annotations: nil, _meta: nil)], isError: imported == 0)

        case "import_from_url":
            guard let url = try args.string("url"), let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased()) else {
                throw RefbinMCPError.invalidArgument("`url` must be an http(s) URL.")
            }
            var body = try importOptions(args)
            body["url"] = .string(url)
            if body["website"] == nil { body["website"] = .string(url) }
            if let folder = try args.id("folder_id") { body["folderId"] = .string(folder) }
            let id = try await client.post("item/addFromURL", body: body)
            return json(["id": id])

        case "create_folder":
            guard let name = try args.string("name"), !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw RefbinMCPError.invalidArgument("`name` is required.")
            }
            var body: [String: Value] = ["folderName": .string(name)]
            if let parent = try args.id("parent_id") { body["parent"] = .string(parent) }
            return json(["folder": folder(try await client.post("folder/create", body: body))])

        case "update_asset":
            let id = try args.requiredID("id")
            var body: [String: Value] = ["id": .string(id)]
            if let tags = try args.strings("tags") { body["tags"] = .array(tags.map(Value.string)) }
            if let add = try args.strings("add_tags") { body["addTags"] = .array(add.map(Value.string)) }
            if let remove = try args.strings("remove_tags") { body["removeTags"] = .array(remove.map(Value.string)) }
            if let rating = try args.int("rating", in: 0...5) { body["star"] = .int(rating) }
            if let note = try args.string("note") { body["annotation"] = .string(note) }
            if let url = try args.string("source_url") { body["url"] = .string(url) }
            guard body.count > 1 else { throw RefbinMCPError.invalidArgument("Nothing to change: give tags, add_tags, remove_tags, rating, note or source_url.") }
            return json(["item": details(try await client.post("item/update", body: body))])

        case "update_assets":
            guard let ids = try args.strings("ids"), !ids.isEmpty else { throw RefbinMCPError.invalidArgument("`ids` must list at least one item id.") }
            guard ids.count <= 500 else { throw RefbinMCPError.invalidArgument("Update at most 500 items per call.") }
            for id in ids where Int64(id) == nil { throw RefbinMCPError.invalidArgument("\"\(id)\" is not a Refbin item id.") }
            var body: [String: Value] = ["itemIds": .array(ids.map(Value.string))]
            if let tags = try args.strings("tags") { body["tags"] = .array(tags.map(Value.string)) }
            if let add = try args.strings("add_tags") { body["addTags"] = .array(add.map(Value.string)) }
            if let remove = try args.strings("remove_tags") { body["removeTags"] = .array(remove.map(Value.string)) }
            if let rating = try args.int("rating", in: 0...5) { body["star"] = .int(rating) }
            if let note = try args.string("note") { body["annotation"] = .string(note) }
            if let url = try args.string("source_url") { body["url"] = .string(url) }
            guard body.count > 1 else { throw RefbinMCPError.invalidArgument("Nothing to change: give tags, add_tags, remove_tags, rating, note or source_url.") }
            let result = try await client.post("item/updateMany", body: body)
            let changed = result.objectValue?["updated"] ?? .int(0)
            let changeID = result.objectValue?["changeId"] ?? .null
            return json([
                "updated": changed,
                "change_id": changeID,
                "note": .string(changeID == .null
                    ? "Nothing changed: the items already had these values."
                    : "Recorded in Refbin's History (Window > History); the user can undo this change there."),
            ])

        case "move_to_trash":
            guard let ids = try args.strings("ids"), !ids.isEmpty else { throw RefbinMCPError.invalidArgument("`ids` must list at least one item id.") }
            guard ids.count <= 500 else { throw RefbinMCPError.invalidArgument("Move at most 500 items per call.") }
            for id in ids where Int64(id) == nil { throw RefbinMCPError.invalidArgument("\"\(id)\" is not a Refbin item id.") }
            _ = try await client.post("item/moveToTrash", body: ["itemIds": .array(ids.map(Value.string))])
            return json([
                "moved_to_trash": .int(ids.count),
                "note": .string("The items are in Refbin's trash and can be restored there."),
            ])

        case "delete_permanently":
            guard let ids = try args.strings("ids"), !ids.isEmpty else { throw RefbinMCPError.invalidArgument("`ids` must list at least one item id.") }
            guard ids.count <= 500 else { throw RefbinMCPError.invalidArgument("Delete at most 500 items per call.") }
            for id in ids where Int64(id) == nil { throw RefbinMCPError.invalidArgument("\"\(id)\" is not a Refbin item id.") }
            let result = try await client.post("item/deletePermanently", body: ["itemIds": .array(ids.map(Value.string))])
            let deleted = result.objectValue?["deleted"]?.arrayValue ?? []
            var out: [String: Value] = [
                "deleted_permanently": .int(deleted.count),
                "deleted_ids": .array(deleted),
                "note": .string("The user confirmed with their Mac password or Touch ID. These files are gone and cannot be restored."),
            ]
            if let failed = result.objectValue?["failed"], failed != .null { out["failed"] = failed }
            return json(out)

        default:
            throw RefbinMCPError.invalidArgument("Unknown tool \(name).")
        }
    }

    // MARK: - Result shapes

    /// A compact item for lists (keeps results small for the model's context).
    static func summary(_ item: Value) -> Value {
        guard let object = item.objectValue else { return item }
        var out: [String: Value] = [:]
        out["id"] = object["id"]
        out["name"] = .string(fileName(object))
        if let width = object["width"], let height = object["height"] { out["dimensions"] = .string("\(width.intValue ?? 0)×\(height.intValue ?? 0)") }
        if let tags = object["tags"]?.arrayValue, !tags.isEmpty { out["tags"] = .array(tags) }
        if let star = object["star"]?.intValue, star > 0 { out["rating"] = .int(star) }
        if let folders = object["folders"]?.arrayValue, let first = folders.first { out["folder_id"] = first }
        let colors = palette(object)
        if !colors.isEmpty { out["colors"] = .array(Array(colors.prefix(3))) }
        if let url = object["url"]?.stringValue, !url.isEmpty { out["source_url"] = .string(url) }
        return .object(out)
    }

    /// Everything useful about one item.
    static func details(_ item: Value) -> Value {
        guard let object = item.objectValue else { return item }
        var out = summary(item).objectValue ?? [:]
        out["file_path"] = object["filePath"]
        out["size_bytes"] = object["size"]
        out["format"] = object["ext"]
        out["tags"] = object["tags"] ?? .array([])
        out["rating"] = .int(object["star"]?.intValue ?? 0)
        out["note"] = object["annotation"] ?? .string("")
        out["source_url"] = object["url"] ?? .string("")
        out["colors"] = .array(palette(object))
        out["in_trash"] = object["isDeleted"] ?? .bool(false)
        if let ms = object["btime"]?.doubleValue ?? object["btime"]?.intValue.map(Double.init) {
            out["added_at"] = .string(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: ms / 1000)))
        }
        return .object(out)
    }

    static func folder(_ value: Value) -> Value {
        guard let object = value.objectValue else { return value }
        var out: [String: Value] = ["id": object["id"] ?? .null, "name": object["name"] ?? .null, "item_count": object["imageCount"] ?? .int(0)]
        if let children = object["children"]?.arrayValue, !children.isEmpty { out["children"] = .array(children.map(folder)) }
        return .object(out)
    }

    private static func fileName(_ object: [String: Value]) -> String {
        let name = object["name"]?.stringValue ?? ""
        let ext = object["ext"]?.stringValue ?? ""
        return ext.isEmpty ? name : "\(name).\(ext)"
    }

    private static func palette(_ object: [String: Value]) -> [Value] {
        (object["palettes"]?.arrayValue ?? []).compactMap { entry in
            guard let rgb = entry.objectValue?["color"]?.arrayValue?.compactMap(\.intValue), rgb.count == 3 else { return nil }
            return .string(String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2]))
        }
    }

    private static func importOptions(_ args: Arguments) throws -> [String: Value] {
        var entry: [String: Value] = [:]
        if let name = try args.string("name") { entry["name"] = .string(name) }
        if let tags = try args.strings("tags") { entry["tags"] = .array(tags.map(Value.string)) }
        if let rating = try args.int("rating", in: 0...5) { entry["star"] = .int(rating) }
        if let note = try args.string("note") { entry["annotation"] = .string(note) }
        if let source = try args.string("source_url") { entry["website"] = .string(source) }
        return entry
    }

    private static func sortKey(_ sort: String?) throws -> String? {
        switch sort {
        case nil, "newest": nil
        case "oldest": "CREATEDATE"
        case "name": "NAME"
        case "modified": "MTIME"
        case "size": "FILESIZE"
        case "rating": "STAR"
        case let other?: throw RefbinMCPError.invalidArgument("Unknown sort \"\(other)\".")
        }
    }

    private static func json(_ object: [String: Value]) -> CallTool.Result {
        .init(content: [.text(text: encode(.object(object)), annotations: nil, _meta: nil)], isError: false)
    }

    static func encode(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "null"
    }

    // MARK: - JSON Schema helpers

    private static func schema(_ properties: [String: Value], required: [String] = []) -> Value {
        var object: [String: Value] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { object["required"] = .array(required.map(Value.string)) }
        return .object(object)
    }

    private static func string(_ description: String) -> Value { ["type": "string", "description": .string(description)] }
    private static func number(_ description: String) -> Value { ["type": "number", "description": .string(description)] }
    private static func boolean(_ description: String) -> Value { ["type": "boolean", "description": .string(description)] }

    private static func integer(_ description: String, minimum: Int?, maximum: Int?) -> Value {
        var object: [String: Value] = ["type": "integer", "description": .string(description)]
        if let minimum { object["minimum"] = .int(minimum) }
        if let maximum { object["maximum"] = .int(maximum) }
        return .object(object)
    }

    private static func array(of items: Value, _ description: String) -> Value {
        ["type": "array", "items": items, "description": .string(description)]
    }

    private static func enumeration(_ cases: [String], _ description: String) -> Value {
        ["type": "string", "enum": .array(cases.map(Value.string)), "description": .string(description)]
    }
}

/// Typed access to tool arguments with clear errors for the model.
struct Arguments {
    let values: [String: Value]
    init(_ values: [String: Value]) { self.values = values }

    private func present(_ key: String) -> Value? {
        guard let value = values[key], value != .null else { return nil }
        return value
    }

    func string(_ key: String) throws -> String? {
        guard let value = present(key) else { return nil }
        if let string = value.stringValue { return string }
        if let int = value.intValue { return String(int) }
        throw RefbinMCPError.invalidArgument("`\(key)` must be a string.")
    }

    func strings(_ key: String) throws -> [String]? {
        guard let value = present(key) else { return nil }
        if let array = value.arrayValue {
            return try array.map { element in
                if let string = element.stringValue { return string }
                if let int = element.intValue { return String(int) }
                throw RefbinMCPError.invalidArgument("`\(key)` must be a list of strings.")
            }
        }
        if let string = value.stringValue { return [string] }
        throw RefbinMCPError.invalidArgument("`\(key)` must be a list of strings.")
    }

    func int(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value = present(key) else { return nil }
        let number = value.intValue ?? value.doubleValue.flatMap { $0.rounded() == $0 ? Int($0) : nil } ?? value.stringValue.flatMap { Int($0) }
        guard let number, range.contains(number) else {
            throw RefbinMCPError.invalidArgument("`\(key)` must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }

    func double(_ key: String) throws -> Double? {
        guard let value = present(key) else { return nil }
        if let number = value.doubleValue ?? value.intValue.map(Double.init) ?? value.stringValue.flatMap(Double.init) { return number }
        throw RefbinMCPError.invalidArgument("`\(key)` must be a number.")
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = present(key) else { return nil }
        if let bool = value.boolValue { return bool }
        throw RefbinMCPError.invalidArgument("`\(key)` must be true or false.")
    }

    /// Ids are strings in the REST API; numbers are accepted too.
    func id(_ key: String) throws -> String? {
        guard let raw = try string(key)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        guard Int64(raw) != nil else { throw RefbinMCPError.invalidArgument("`\(key)` must be a Refbin id such as \"12\".") }
        return raw
    }

    func requiredID(_ key: String) throws -> String {
        guard let id = try id(key) else { throw RefbinMCPError.invalidArgument("`\(key)` is required.") }
        return id
    }
}
