import Foundation
import GRDB
import UniformTypeIdentifiers

/// Metadata applied to a newly added item (local API, plugins).
public struct AddItemOptions: Sendable, Hashable {
    /// File name without extension; the source's name when `nil`.
    public var name: String?
    public var sourceURL: String?
    public var note: String?
    public var tags: [String]
    public var rating: Int?

    public init(name: String? = nil, sourceURL: String? = nil, note: String? = nil, tags: [String] = [], rating: Int? = nil) {
        self.name = name
        self.sourceURL = sourceURL
        self.note = note
        self.tags = tags
        self.rating = rating
    }
}

extension LibrarySession {
    // MARK: - Adding items

    /// Copies local files into a folder, indexes them once, applies metadata, and returns
    /// the new asset ids in order (`nil` for a file that could not be added).
    public func addItems(_ entries: [(file: URL, options: AddItemOptions)], into folder: FolderID?) async throws -> [Result<AssetID, Error>] {
        let directoryPath = try await directoryPath(of: folder)
        let directory = rootURL.appendingPathComponent(directoryPath, isDirectory: true)
        var placed: [Result<(String, AddItemOptions), Error>] = []
        for (file, options) in entries {
            do {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                    throw RefbinError.fileNotFound(file.path)
                }
                let ext = file.pathExtension.lowercased()
                guard SupportedFormat.forExtension(ext) != nil else { throw RefbinError.unsupportedFormat(file.lastPathComponent) }
                let base = options.name.map { Self.sanitizedComponent($0, fallback: "Untitled") }
                    ?? file.deletingPathExtension().lastPathComponent
                let name = base.lowercased().hasSuffix("." + ext) ? base : "\(base).\(ext)"
                let target = Self.uniqueDestination(for: name, in: directory)
                try FileManager.default.copyItem(at: file, to: target)
                placed.append(.success((RefbinPaths.join(directoryPath, target.lastPathComponent), options)))
            } catch {
                placed.append(.failure(error))
            }
        }
        await indexer.scanNow(scope: directoryPath)

        let ready: [(String, AddItemOptions)] = placed.compactMap { try? $0.get() }
        let ids: [String: AssetID] = try await writer.write { db in
            var ids: [String: AssetID] = [:]
            for (path, options) in ready {
                guard let id = try AssetID.fetchOne(db, sql: "SELECT id FROM asset WHERE relativePath = ?", arguments: [path]) else { continue }
                ids[path] = id
                try Self.apply(options, to: id, db)
            }
            return ids
        }
        return placed.map { entry in
            entry.flatMap { path, _ in
                ids[path].map { .success($0) } ?? .failure(RefbinError.fileNotFound(path))
            }
        }
    }

    public func addItem(fileAt file: URL, options: AddItemOptions = AddItemOptions(), into folder: FolderID?) async throws -> AssetID {
        try await addItems([(file, options)], into: folder)[0].get()
    }

    /// Downloads (http/https) or decodes (`data:` URL) an image and adds it.
    public func addItem(from url: URL, headers: [String: String] = [:], options: AddItemOptions = AddItemOptions(), into folder: FolderID?) async throws -> AssetID {
        try await addItems(fromURLs: [(url, headers, options)], into: folder)[0].get()
    }

    public func addItems(fromURLs entries: [(url: URL, headers: [String: String], options: AddItemOptions)], into folder: FolderID?) async throws -> [Result<AssetID, Error>] {
        let staging = try Self.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        var files: [Result<(URL, AddItemOptions), Error>] = []
        for entry in entries {
            do {
                files.append(.success((try await Self.fetch(entry.url, headers: entry.headers, into: staging), entry.options)))
            } catch {
                files.append(.failure(error))
            }
        }
        let fetched = files.compactMap { try? $0.get() }
        var added = try await addItems(fetched.map { ($0.0, $0.1) }, into: folder).makeIterator()
        return files.map { file in
            switch file {
            case let .failure(error): .failure(error)
            case .success: added.next() ?? .failure(CancellationError())
            }
        }
    }

    static let maxDownloadBytes: Int64 = 512 << 20

    static func fetch(_ url: URL, headers: [String: String], into staging: URL) async throws -> URL {
        if url.scheme?.lowercased() == "data" {
            return try decodeDataURL(url.absoluteString, into: staging)
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw RefbinError.unsupportedFormat(url.absoluteString)
        }
        var request = URLRequest(url: url, timeoutInterval: 60)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (temporary, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= maxDownloadBytes else { throw URLError(.dataLengthExceedsMaximum) }
        let target = uniqueDestination(for: fileName(for: url, response: response), in: staging)
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }

    /// `data:image/png;base64,…`
    static func decodeDataURL(_ string: String, into staging: URL) throws -> URL {
        guard let comma = string.firstIndex(of: ","), string.lowercased().hasPrefix("data:") else {
            throw RefbinError.unsupportedFormat("data URL")
        }
        let header = string[string.index(string.startIndex, offsetBy: 5)..<comma]
        let payload = String(string[string.index(after: comma)...])
        let mime = header.split(separator: ";").first.map(String.init) ?? ""
        let data: Data? = header.contains(";base64")
            ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
            : payload.removingPercentEncoding.map { Data($0.utf8) }
        guard let data, let ext = UTType(mimeType: mime)?.preferredFilenameExtension, SupportedFormat.forExtension(ext) != nil else {
            throw RefbinError.unsupportedFormat(mime.isEmpty ? "data URL" : mime)
        }
        let target = staging.appendingPathComponent("image.\(ext)")
        try data.write(to: target)
        return target
    }

    static func apply(_ options: AddItemOptions, to id: AssetID, _ db: Database) throws {
        if let rating = options.rating {
            try db.execute(sql: "UPDATE asset SET rating = ? WHERE id = ?", arguments: [min(max(rating, 0), 5), id])
        }
        if let note = options.note {
            try db.execute(sql: "UPDATE asset SET note = ? WHERE id = ?", arguments: [note, id])
        }
        if let source = options.sourceURL?.trimmingCharacters(in: .whitespaces), !source.isEmpty {
            try db.execute(sql: "UPDATE asset SET sourceURL = ? WHERE id = ?", arguments: [source, id])
        }
        for name in options.tags {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            try db.execute(sql: "INSERT OR IGNORE INTO assetTag(assetID, tagID) VALUES (?, ?)",
                           arguments: [id, try findOrCreateTagID(trimmed, db)])
        }
    }

    static func findOrCreateTagID(_ name: String, _ db: Database) throws -> TagID {
        if let id = try TagID.fetchOne(db, sql: "SELECT id FROM tag WHERE name = ? COLLATE NOCASE", arguments: [name]) {
            return id
        }
        var tag = Tag(name: name)
        try tag.insert(db)
        return tag.id!
    }

    // MARK: - Folders

    /// Renames a folder's directory and rewrites the paths of everything inside it in the
    /// same transaction, so the file-system watcher finds the index already consistent.
    public func renameFolder(_ id: FolderID, to newName: String) async throws -> Folder {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":"), !trimmed.hasPrefix(".") else {
            throw RefbinError.invalidName(newName)
        }
        let rootURL = self.rootURL
        return try await writer.write { db in
            guard var folder = try Folder.fetchOne(db, key: id) else { throw RefbinError.fileNotFound(String(id)) }
            guard let oldPath = folder.relativePath else { throw RefbinError.virtualFolderHasNoDirectory }
            guard folder.name != trimmed else { return folder }
            let newPath = RefbinPaths.join(RefbinPaths.parent(of: oldPath), trimmed)
            let source = rootURL.appendingPathComponent(oldPath, isDirectory: true)
            let destination = rootURL.appendingPathComponent(newPath, isDirectory: true)
            // A case-only rename is the same directory on a case-insensitive volume.
            if trimmed.lowercased() != folder.name.lowercased(), FileManager.default.fileExists(atPath: destination.path) {
                throw RefbinError.folderAlreadyExists(name: trimmed)
            }
            try FileManager.default.moveItem(at: source, to: destination)
            do {
                let oldPrefix = oldPath + "/"
                let pattern = SearchIndex.escapeLike(oldPrefix) + "%"
                try db.execute(sql: """
                    UPDATE folder SET relativePath = ? || substr(relativePath, ?)
                    WHERE relativePath LIKE ? ESCAPE '\\'
                    """, arguments: [newPath + "/", oldPrefix.count + 1, pattern])
                try db.execute(sql: """
                    UPDATE asset SET relativePath = ? || substr(relativePath, ?)
                    WHERE relativePath LIKE ? ESCAPE '\\'
                    """, arguments: [newPath + "/", oldPrefix.count + 1, pattern])
                folder.name = trimmed
                folder.relativePath = newPath
                try folder.update(db)
            } catch {
                try? FileManager.default.moveItem(at: destination, to: source)
                throw error
            }
            return folder
        }
    }

    // MARK: - Thumbnails

    public func thumbnailFile(for id: AssetID, size: ThumbnailSize = .medium) async throws -> URL {
        guard let asset = try await asset(id: id) else { throw RefbinError.fileNotFound(String(id)) }
        return try await thumbnails.thumbnailFile(for: asset, size: size)
    }

    // MARK: - Metadata

    /// Adds and removes tags (by name, case-insensitive) without touching the others.
    public func modifyTags(adding add: [String], removing remove: [String], for ids: [AssetID]) async throws {
        try await recordedWrite(.edit, fields: [.tags], ids: ids) { db in
            for id in ids {
                try Self.apply(AddItemOptions(tags: add), to: id, db)
                for name in remove {
                    try db.execute(sql: """
                        DELETE FROM assetTag WHERE assetID = ? AND tagID IN (SELECT id FROM tag WHERE name = ? COLLATE NOCASE)
                        """, arguments: [id, name.trimmingCharacters(in: .whitespacesAndNewlines)])
                }
            }
        }
    }
}
