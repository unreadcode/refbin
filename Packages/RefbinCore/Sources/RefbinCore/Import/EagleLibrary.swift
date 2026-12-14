import Foundation
import GRDB

/// Read-only model of an Eagle `.library` package.
///
/// Layout:
/// ```
/// Foo.library/
///   metadata.json            folders (tree), tagsGroups, smartFolders
///   tags.json                historyTags, starredTags
///   images/<ID>.info/
///     metadata.json          name, ext, tags, folders, star, annotation, url, btime, isDeleted
///     <name>.<ext>           the original
///     <name>_thumbnail.png   Eagle's cache (ignored)
/// ```
public struct EagleLibrary: Sendable {
    public let url: URL
    public let name: String
    /// Folders in Eagle's display order, parents before children.
    public let folders: [Folder]
    public let tagGroups: [TagGroup]
    public let starredTags: [String]
    public let smartFolderCount: Int

    public struct Folder: Sendable, Hashable {
        public var id: String
        public var name: String
        public var parentID: String?
        /// Position among its siblings in Eagle.
        public var order: Int
    }

    public struct TagGroup: Sendable, Hashable {
        public var name: String
        public var tags: [String]
        public var color: String?
    }

    /// One `images/<ID>.info` entry.
    public struct Item: Sendable, Hashable {
        public var id: String
        public var name: String
        public var fileExtension: String
        public var tags: [String]
        public var folderIDs: [String]
        public var rating: Int
        public var annotation: String
        public var sourceURL: String?
        public var addedAt: Date?
        public var isDeleted: Bool
        /// The original file inside the `.info` directory, if present.
        public var fileURL: URL?
    }

    public enum LoadError: LocalizedError {
        case notAnEagleLibrary(String)
        case destinationInsideLibrary

        public var errorDescription: String? {
            switch self {
            case let .notAnEagleLibrary(path):
                String(localized: "“\(path)” is not an Eagle library.", bundle: .module)
            case .destinationInsideLibrary:
                String(localized: "The Refbin library cannot be inside the Eagle library or contain it. Choose a different location.", bundle: .module)
            }
        }
    }

    public static func isEagleLibrary(_ url: URL) -> Bool {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        return manager.fileExists(atPath: url.appendingPathComponent("metadata.json").path)
            && manager.fileExists(atPath: url.appendingPathComponent("images").path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    public init(url: URL) throws {
        guard Self.isEagleLibrary(url) else { throw LoadError.notAnEagleLibrary(url.lastPathComponent) }
        self.url = url
        let base = url.deletingPathExtension().lastPathComponent
        self.name = base.isEmpty ? url.lastPathComponent : base

        let data = try Data(contentsOf: url.appendingPathComponent("metadata.json"))
        let root = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        var folders: [Folder] = []
        func walk(_ nodes: [[String: Any]], parent: String?) {
            for (order, node) in nodes.enumerated() {
                guard let id = node["id"] as? String else { continue }
                folders.append(Folder(id: id, name: (node["name"] as? String) ?? "", parentID: parent, order: order))
                walk(node["children"] as? [[String: Any]] ?? [], parent: id)
            }
        }
        walk(root["folders"] as? [[String: Any]] ?? [], parent: nil)
        self.folders = folders

        self.tagGroups = (root["tagsGroups"] as? [[String: Any]] ?? []).compactMap { group in
            guard let name = group["name"] as? String else { return nil }
            return TagGroup(name: name, tags: group["tags"] as? [String] ?? [], color: group["color"] as? String)
        }
        self.smartFolderCount = (root["smartFolders"] as? [Any])?.count ?? 0

        if let tagData = try? Data(contentsOf: url.appendingPathComponent("tags.json")),
           let tags = (try? JSONSerialization.jsonObject(with: tagData)) as? [String: Any] {
            self.starredTags = tags["starredTags"] as? [String] ?? []
        } else {
            self.starredTags = []
        }
    }

    /// `.info` directories, sorted for a deterministic import order.
    public func itemDirectories() throws -> [URL] {
        let images = url.appendingPathComponent("images", isDirectory: true)
        return try FileManager.default
            .contentsOfDirectory(at: images, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "info" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Parses one `.info` directory. `nil` if its metadata is missing or unreadable.
    public static func item(at directory: URL) -> Item? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("metadata.json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        let id = (json["id"] as? String) ?? directory.deletingPathExtension().lastPathComponent
        let ext = ((json["ext"] as? String) ?? "").lowercased()
        let name = (json["name"] as? String) ?? id

        func number(_ key: String) -> Double? {
            (json[key] as? NSNumber)?.doubleValue
        }

        let added = number("btime") ?? number("modificationTime")
        let url = (json["url"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }

        return Item(
            id: id,
            name: name,
            fileExtension: ext,
            tags: json["tags"] as? [String] ?? [],
            folderIDs: json["folders"] as? [String] ?? [],
            rating: min(max(Int(number("star") ?? 0), 0), 5),
            annotation: (json["annotation"] as? String) ?? "",
            sourceURL: url,
            addedAt: added.map { Date(timeIntervalSince1970: $0 / 1000) },
            isDeleted: (json["isDeleted"] as? Bool) ?? false,
            fileURL: originalFile(in: directory, name: name, ext: ext))
    }

    private static func originalFile(in directory: URL, name: String, ext: String) -> URL? {
        let expected = directory.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
        if FileManager.default.fileExists(atPath: expected.path) { return expected }
        // Names Eagle had to sanitise on disk: take the one non-thumbnail file with the extension.
        let candidates = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return candidates.first { file in
            let fileName = file.lastPathComponent
            return fileName != "metadata.json"
                && !fileName.hasSuffix("_thumbnail.png")
                && (ext.isEmpty || file.pathExtension.lowercased() == ext)
        }
    }
}

/// Outcome of an Eagle migration.
public struct EagleImportResult: Sendable, Equatable {
    public var importedCount = 0
    /// Files already present from an earlier run of the same import (metadata re-applied).
    public var alreadyPresentCount = 0
    public var trashedCount = 0
    public var folderCount = 0
    public var tagCount = 0
    public var tagGroupCount = 0
    /// Items in more than one Eagle folder: placed in the first one.
    public var multiFolderCount = 0
    /// Extensions Refbin does not index, with counts.
    public var unsupported: [String: Int] = [:]
    /// `.info` entries without readable metadata or original file.
    public var missingCount = 0
    /// Eagle smart folders use rules that are not migrated.
    public var smartFolderCount = 0

    public init() {}

    public var unsupportedCount: Int { unsupported.values.reduce(0, +) }
}

public struct EagleImportProgress: Sendable {
    public enum Phase: Sendable {
        case copying
        case indexing
        case applyingMetadata
    }

    public var phase: Phase
    public var completed: Int
    public var total: Int

    public init(phase: Phase, completed: Int, total: Int) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }
}

extension LibrarySession {
    /// Copies an Eagle library into this library, recreating its folder tree as real
    /// folders and restoring tags (with groups and starred tags), ratings, notes, source
    /// URLs, import dates and trashed state. Eagle's files are only read.
    ///
    /// Re-running the same import is safe: files already copied by an earlier run are
    /// reused (same name and size in the same folder) and their metadata re-applied.
    public func importEagleLibrary(
        at libraryURL: URL,
        into folder: FolderID?,
        progress: @escaping @Sendable (EagleImportProgress) -> Void = { _ in }
    ) async throws -> EagleImportResult {
        let library = try EagleLibrary(url: libraryURL)
        // Copying into the source (or indexing the source as part of this library) would
        // modify the Eagle package or import it twice.
        let source = RefbinPaths.canonicalPath(library.url)
        let destination = RefbinPaths.canonicalPath(rootURL)
        if destination == source || destination.hasPrefix(source + "/") || source.hasPrefix(destination + "/") {
            throw EagleLibrary.LoadError.destinationInsideLibrary
        }
        let basePath = try await directoryPath(of: folder)
        let rootURL = self.rootURL
        var result = EagleImportResult()
        result.smartFolderCount = library.smartFolderCount

        // 1. Folder tree → directories.
        let folderPaths = Self.eagleFolderPaths(library.folders, base: basePath)
        for path in Set(folderPaths.values) {
            try FileManager.default.createDirectory(
                at: rootURL.appendingPathComponent(path, isDirectory: true), withIntermediateDirectories: true)
        }
        result.folderCount = folderPaths.count

        // 2. Copy originals.
        let directories = try library.itemDirectories()
        var placed: [String: EagleLibrary.Item] = [:]   // relative path → item
        var createdThisRun: Set<String> = []
        for (index, directory) in directories.enumerated() {
            try Task.checkCancellation()
            if index % 25 == 0 { progress(.init(phase: .copying, completed: index, total: directories.count)) }
            autoreleasepool {
                guard let item = EagleLibrary.item(at: directory), let source = item.fileURL else {
                    result.missingCount += 1
                    return
                }
                let ext = item.fileExtension.isEmpty ? source.pathExtension.lowercased() : item.fileExtension
                guard SupportedFormat.forExtension(ext) != nil else {
                    result.unsupported[ext.isEmpty ? "?" : ext, default: 0] += 1
                    return
                }
                let known = item.folderIDs.filter { folderPaths[$0] != nil }
                if known.count > 1 { result.multiFolderCount += 1 }
                let directoryPath = known.first.flatMap { folderPaths[$0] } ?? basePath
                let destinationDirectory = rootURL.appendingPathComponent(directoryPath, isDirectory: true)
                let fileName = Self.eagleFileName(item.name, ext: ext)

                let existing = destinationDirectory.appendingPathComponent(fileName)
                let relativeExisting = RefbinPaths.join(directoryPath, fileName)
                if !createdThisRun.contains(relativeExisting), placed[relativeExisting] == nil,
                   let existingSize = Self.fileSize(existing), existingSize == Self.fileSize(source) {
                    placed[relativeExisting] = item
                    result.alreadyPresentCount += 1
                    return
                }
                let target = Self.uniqueDestination(for: fileName, in: destinationDirectory)
                do {
                    // APFS clones the file, so a same-volume migration costs almost no space.
                    try FileManager.default.copyItem(at: source, to: target)
                } catch {
                    result.missingCount += 1
                    return
                }
                let relative = RefbinPaths.join(directoryPath, target.lastPathComponent)
                createdThisRun.insert(relative)
                placed[relative] = item
                result.importedCount += 1
            }
        }
        progress(.init(phase: .copying, completed: directories.count, total: directories.count))

        // 3. Index the copied files (creates asset and folder rows).
        progress(.init(phase: .indexing, completed: 0, total: placed.count))
        await indexer.scanNow(scope: basePath)

        // 4. Metadata, in batches so the UI stays live during large migrations.
        let tagGroups = library.tagGroups
        let starred = Set(library.starredTags.map { $0.lowercased() })
        let folderOrder = Dictionary(uniqueKeysWithValues: library.folders.compactMap { folder in
            folderPaths[folder.id].map { ($0, folder.order) }
        })
        let entries = Array(placed)
        var trashed = 0
        var tagNames: Set<String> = []
        let batchSize = 500
        for start in stride(from: 0, to: entries.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = Array(entries[start..<min(start + batchSize, entries.count)])
            trashed += try await writer.write { db in
                var tagIDs: [String: TagID] = [:]
                var trashedInBatch = 0
                for (path, item) in batch {
                    guard let assetID = try AssetID.fetchOne(
                        db, sql: "SELECT id FROM asset WHERE relativePath = ?", arguments: [path])
                    else { continue }
                    try db.execute(
                        sql: """
                            UPDATE asset SET rating = ?, note = ?, sourceURL = COALESCE(?, sourceURL),
                                importedAt = COALESCE(?, importedAt), deletedAt = ?
                            WHERE id = ?
                            """,
                        arguments: [item.rating, item.annotation, item.sourceURL, item.addedAt,
                                    item.isDeleted ? Date() : nil, assetID])
                    if item.isDeleted { trashedInBatch += 1 }
                    for name in item.tags {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        let tagID = try tagIDs[trimmed.lowercased()] ?? Self.findOrCreateTag(trimmed, db)
                        tagIDs[trimmed.lowercased()] = tagID
                        try db.execute(sql: "INSERT OR IGNORE INTO assetTag(assetID, tagID) VALUES (?, ?)",
                                       arguments: [assetID, tagID])
                    }
                }
                return trashedInBatch
            }
            for (_, item) in batch { tagNames.formUnion(item.tags.map { $0.lowercased() }) }
            progress(.init(phase: .applyingMetadata, completed: min(start + batchSize, entries.count), total: entries.count))
        }
        result.trashedCount = trashed

        // 5. Tag groups, starred tags and Eagle's folder order.
        let groupsCreated = try await writer.write { db in
            var groups = 0
            for (index, group) in tagGroups.enumerated() {
                let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var record = try RefbinCore.TagGroup.filter(sql: "name = ? COLLATE NOCASE", arguments: [name]).fetchOne(db)
                if record == nil {
                    var created = RefbinCore.TagGroup(name: name, color: Self.eagleColor(group.color), sortIndex: index)
                    try created.insert(db)
                    record = created
                    groups += 1
                }
                guard let groupID = record?.id else { continue }
                for tag in group.tags where !tag.trimmingCharacters(in: .whitespaces).isEmpty {
                    let tagID = try Self.findOrCreateTag(tag.trimmingCharacters(in: .whitespaces), db)
                    try db.execute(sql: "UPDATE tag SET groupID = ? WHERE id = ?", arguments: [groupID, tagID])
                }
            }
            for tag in starred {
                try db.execute(sql: "UPDATE tag SET isPinned = 1 WHERE name = ? COLLATE NOCASE", arguments: [tag])
            }
            for (path, order) in folderOrder {
                try db.execute(sql: "UPDATE folder SET sortIndex = ? WHERE relativePath = ?", arguments: [order, path])
            }
            return groups
        }
        result.tagGroupCount = groupsCreated
        result.tagCount = tagNames.count
        await indexer.requestAnalysis()
        return result
    }

    private static func findOrCreateTag(_ name: String, _ db: GRDB.Database) throws -> TagID {
        if let id = try TagID.fetchOne(db, sql: "SELECT id FROM tag WHERE name = ? COLLATE NOCASE", arguments: [name]) {
            return id
        }
        var tag = Tag(name: name)
        try tag.insert(db)
        return tag.id!
    }

    /// Eagle folder id → directory path relative to the library root. Names are made safe
    /// for the file system and unique among siblings (case-insensitively, as APFS is).
    static func eagleFolderPaths(_ folders: [EagleLibrary.Folder], base: String) -> [String: String] {
        var paths: [String: String] = [:]
        var usedNames: [String: Set<String>] = [:]   // parent path → lowercased child names
        for folder in folders {   // parents come before children
            let parentPath = folder.parentID.flatMap { paths[$0] } ?? base
            var name = sanitizedComponent(folder.name, fallback: String(localized: "Untitled Folder", bundle: .module))
            var used = usedNames[parentPath, default: []]
            if used.contains(name.lowercased()) {
                var counter = 2
                while used.contains("\(name) \(counter)".lowercased()) { counter += 1 }
                name = "\(name) \(counter)"
            }
            used.insert(name.lowercased())
            usedNames[parentPath] = used
            paths[folder.id] = RefbinPaths.join(parentPath, name)
        }
        return paths
    }

    static func eagleFileName(_ name: String, ext: String) -> String {
        let base = sanitizedComponent(name, fallback: "Untitled")
        guard !ext.isEmpty else { return base }
        // Eagle's `name` normally lacks the extension, but some importers keep it.
        return base.lowercased().hasSuffix("." + ext) ? base : "\(base).\(ext)"
    }

    static func sanitizedComponent(_ raw: String, fallback: String) -> String {
        var name = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Hidden names would be skipped by the scanner.
        while name.hasPrefix(".") { name.removeFirst() }
        if name.utf8.count > 240 { name = String(name.prefix(120)) }
        return name.isEmpty ? fallback : name
    }

    private static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// Eagle stores group colours as names.
    private static func eagleColor(_ name: String?) -> String? {
        switch name {
        case "red": "#E53935"
        case "orange": "#FB8C00"
        case "yellow": "#FDD835"
        case "green": "#43A047"
        case "aqua": "#00ACC1"
        case "blue": "#1E88E5"
        case "purple": "#8E24AA"
        case "pink": "#D81B60"
        default: nil
        }
    }
}
