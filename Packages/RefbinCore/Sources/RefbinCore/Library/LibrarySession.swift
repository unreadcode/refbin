import Foundation
import GRDB
import UniformTypeIdentifiers

/// An open library: database, thumbnail cache and indexer, behind the service protocols.
public final class LibrarySession: Sendable {
    public let descriptor: LibraryDescriptor
    public let rootURL: URL
    public let thumbnails: ThumbnailService
    let database: LibraryDatabase
    let indexer: LibraryIndexer
    /// Runs OCR / feature prints / colours (in a helper process in the app).
    public let analyzer: any ImageAnalyzing

    var writer: any DatabaseWriter { database.writer }

    /// Opens the library's store. Call `start()` to begin scanning and watching.
    public convenience init(
        descriptor: LibraryDescriptor,
        rootURL: URL,
        applicationSupport: URL = RefbinPaths.applicationSupport,
        analyzer: any ImageAnalyzing = InProcessImageAnalyzer()
    ) throws {
        let store = descriptor.storeURL(applicationSupport: applicationSupport)
        try self.init(
            descriptor: descriptor,
            rootURL: rootURL,
            database: LibraryDatabase.open(at: store.appendingPathComponent("library.sqlite")),
            thumbnailDirectory: store.appendingPathComponent("thumbnails", isDirectory: true),
            analyzer: analyzer
        )
    }

    init(
        descriptor: LibraryDescriptor,
        rootURL: URL,
        database: LibraryDatabase,
        thumbnailDirectory: URL,
        analyzer: any ImageAnalyzing = InProcessImageAnalyzer()
    ) {
        self.descriptor = descriptor
        self.rootURL = URL(fileURLWithPath: RefbinPaths.canonicalPath(rootURL), isDirectory: true)
        self.database = database
        self.analyzer = analyzer
        self.thumbnails = ThumbnailService(rootURL: self.rootURL, cacheDirectory: thumbnailDirectory)
        self.indexer = LibraryIndexer(rootURL: self.rootURL, writer: database.writer, thumbnails: thumbnails, analyzer: analyzer)
    }

    /// Initial scan + FSEvents watching + background metadata pass.
    public func start() async {
        await pruneChangeLog()
        await indexer.start()
    }

    public func stop() async {
        await indexer.stop()
        thumbnails.purgeMemory()
    }

    /// Rescans the whole library (or a subtree) and waits for the database to be updated.
    public func rescan(relativePath: String = "") async {
        await indexer.scanNow(scope: relativePath)
    }

    // MARK: - Observation helper

    /// Shortest pause between two fetches of one observation.
    static let minimumObservationInterval: Duration = .milliseconds(250)

    /// Emits `fetch`'s value now and again after each commit, at a bounded rate.
    ///
    /// Indexing a large folder commits a batch every few hundred milliseconds. Re-running
    /// every fetch on every commit (a `ValueObservation`) re-read the whole asset list each
    /// time and queued every copy for the main actor, which could not keep up: a 30 GB
    /// folder grew the app past 8 GB. Here commits only mark the value stale; it is fetched
    /// again at most once per pause, the pause grows with the fetch's own cost (≤ 20 % of
    /// the time is spent fetching), and only the newest value waits for the consumer.
    ///
    /// Commits anywhere mark every observation stale, so values that did not change are
    /// dropped here (the sidebar re-diffs thousands of folder rows for each one it gets).
    func observe<Value: Sendable & Equatable>(
        every minimumInterval: Duration = minimumObservationInterval,
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, Error> {
        let writer = self.writer
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let (changes, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let task = Task.detached(priority: .userInitiated) {
                // Watch before the first read, so a commit in between is not missed.
                let watch = DatabaseRegionObservation(tracking: DatabaseRegion.fullDatabase).start(
                    in: writer,
                    onError: { _ in signal.finish() },
                    onChange: { _ in signal.yield() }
                )
                defer { watch.cancel() }
                let clock = ContinuousClock()
                var pause = minimumInterval
                var lastFetch = clock.now
                var previous: Value?
                do {
                    func emit() async throws {
                        let start = clock.now
                        let value = try await writer.read(fetch)
                        lastFetch = clock.now
                        pause = max(minimumInterval, (lastFetch - start) * 4)
                        guard value != previous else { return }
                        previous = value
                        continuation.yield(value)
                    }
                    try await emit()
                    for await _ in changes {
                        let wait = lastFetch + pause - clock.now
                        if wait > .zero { try await Task.sleep(for: wait) }
                        try await emit()
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                signal.finish()
            }
        }
    }
}

// MARK: - AssetService

extension LibrarySession: AssetService {
    public func assets(matching query: AssetQuery) async throws -> [Asset] {
        try await writer.read { db in try AssetRepository.fetchAssets(db, query: query) }
    }

    public func asset(id: AssetID) async throws -> Asset? {
        try await writer.read { db in try Asset.fetchOne(db, key: id) }
    }

    public func observeAssets(matching query: AssetQuery) -> AsyncThrowingStream<[Asset], Error> {
        observe { db in try AssetRepository.fetchAssets(db, query: query) }
    }

    public func observeSummary() -> AsyncThrowingStream<LibrarySummary, Error> {
        observe(every: .seconds(1)) { db in try AssetRepository.summary(db) }
    }

    public func update(_ ids: [AssetID], with change: AssetChange) async throws {
        try await recordingChanges(change.fileName != nil ? .rename : .edit) {
            if let name = change.fileName {
                guard ids.count == 1, let id = ids.first else { return }
                try await rename(id, to: name)
            }
            var fields = Set<ChangeField>()
            if change.rating != nil { fields.insert(.rating) }
            if change.note != nil { fields.insert(.note) }
            if change.sourceURL != nil { fields.insert(.sourceURL) }
            guard !fields.isEmpty else { return }
            try await recordedWrite(.edit, fields: fields, ids: ids) { db in
                for id in ids {
                    guard var asset = try Asset.fetchOne(db, key: id) else { continue }
                    if let rating = change.rating { asset.rating = min(max(rating, 0), 5) }
                    if let note = change.note { asset.note = note }
                    if let sourceURL = change.sourceURL { asset.sourceURL = sourceURL }
                    try asset.update(db)
                }
            }
        }
    }

    /// Renames the file on disk, then the record (so the indexer sees a known path).
    func rename(_ id: AssetID, to newName: String) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix(".") else {
            throw RefbinError.invalidName(newName)
        }
        guard let asset = try await asset(id: id), asset.fileName != trimmed else { return }
        let source = rootURL.appendingPathComponent(asset.relativePath)
        let destination = source.deletingLastPathComponent().appendingPathComponent(trimmed)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw RefbinError.folderAlreadyExists(name: trimmed)
        }
        // Update the row first so the FSEvents rescan finds the new path already known.
        let parent = RefbinPaths.parent(of: asset.relativePath)
        let newRelative = parent.isEmpty ? trimmed : parent + "/" + trimmed
        let newExtension = (trimmed as NSString).pathExtension.lowercased()
        try await recordedWrite(.rename, fields: [.fileName], ids: [id]) { db in
            try db.execute(
                sql: "UPDATE asset SET relativePath = ?, fileName = ?, fileExtension = ? WHERE id = ?",
                arguments: [newRelative, trimmed, newExtension, id]
            )
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            try await writer.write { db in
                try db.execute(
                    sql: "UPDATE asset SET relativePath = ?, fileName = ?, fileExtension = ? WHERE id = ?",
                    arguments: [asset.relativePath, asset.fileName, asset.fileExtension, id]
                )
            }
            throw error
        }
    }

    public func moveToTrash(_ ids: [AssetID]) async throws {
        try await setDeleted(ids, at: Date(), action: .trash)
    }

    public func restoreFromTrash(_ ids: [AssetID]) async throws {
        try await setDeleted(ids, at: nil, action: .restore)
    }

    private func setDeleted(_ ids: [AssetID], at date: Date?, action: ChangeAction) async throws {
        _ = try await recordedWrite(action, fields: [.trashed], ids: ids) { db in
            try Asset
                .filter(ids: ids)
                .updateAll(db, Asset.Columns.deletedAt.set(to: date))
        }
    }

    public func emptyTrash() async throws -> Int {
        let trashed = try await writer.read { db in
            try Asset.filter(Asset.Columns.deletedAt != nil).fetchAll(db)
        }
        var removed: [AssetID] = []
        for asset in trashed {
            guard let id = asset.id else { continue }
            let url = fileURL(for: asset)
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                removed.append(id)
            } catch {
                // Keep the record if the file could not be moved; it stays in Refbin's trash.
            }
        }
        try await writer.write { [removed] db in
            _ = try Asset.deleteAll(db, keys: removed)
            // A scan may have noticed the files leaving first; these are gone for good.
            _ = try AssetTombstone.filter(removed.contains(Column("assetID"))).deleteAll(db)
        }
        return removed.count
    }

    public func fileURL(for asset: Asset) -> URL {
        rootURL.appendingPathComponent(asset.relativePath)
    }
}

// MARK: - FolderService

extension LibrarySession: FolderService {
    public func folderTree() async throws -> [FolderNode] {
        try await writer.read { db in try AssetRepository.folderTree(db) }
    }

    public func observeFolderTree() -> AsyncThrowingStream<[FolderNode], Error> {
        observe(every: .seconds(1)) { db in try AssetRepository.folderTree(db) }
    }

    public func createFolder(named name: String, parent: FolderID?) async throws -> Folder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix(".") else {
            throw RefbinError.invalidName(name)
        }
        let parentPath = try await directoryPath(of: parent)
        let relative = parentPath.isEmpty ? trimmed : parentPath + "/" + trimmed
        let url = rootURL.appendingPathComponent(relative, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw RefbinError.folderAlreadyExists(name: trimmed)
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        await indexer.scanNow(scope: relative)
        guard let folder = try await writer.read({ db in
            try Folder.filter(sql: "relativePath = ?", arguments: [relative]).fetchOne(db)
        }) else { throw RefbinError.libraryRootMissing(path: url.path) }
        return folder
    }

    /// Relative directory path of a folder; `""` for the root.
    func directoryPath(of folderID: FolderID?) async throws -> String {
        guard let folderID else { return "" }
        let folder = try await writer.read { db in try Folder.fetchOne(db, key: folderID) }
        guard let path = folder?.relativePath else { throw RefbinError.virtualFolderHasNoDirectory }
        return path
    }
}

// MARK: - TagService

extension LibrarySession: TagService {
    public func allTags() async throws -> [Tag] {
        try await writer.read { db in try Tag.order(sql: "name COLLATE NOCASE").fetchAll(db) }
    }

    public func tags(for asset: AssetID) async throws -> [Tag] {
        try await writer.read { db in
            try Tag.fetchAll(db, sql: """
                SELECT tag.* FROM tag JOIN assetTag ON assetTag.tagID = tag.id
                WHERE assetTag.assetID = ? ORDER BY tag.name COLLATE NOCASE
                """, arguments: [asset])
        }
    }

    public func setTags(_ names: [String], for assets: [AssetID]) async throws {
        try await recordedWrite(.edit, fields: [.tags], ids: assets) { db in
            for assetID in assets {
                try Self.replaceTags(db, names: names, for: assetID)
            }
        }
    }

    /// Makes `names` the item's tags (case-insensitive; missing tags are created).
    static func replaceTags(_ db: Database, names: [String], for assetID: AssetID) throws {
        let cleaned = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        // Tag names are case-insensitive: "Logo" and "logo" are the same tag.
        var tagIDs = Set<TagID>()
        for name in cleaned {
            if let existing = try Tag.filter(sql: "name = ? COLLATE NOCASE", arguments: [name]).fetchOne(db),
               let id = existing.id {
                tagIDs.insert(id)
            } else {
                var tag = Tag(name: name)
                try tag.insert(db)
                if let id = tag.id { tagIDs.insert(id) }
            }
        }
        try db.execute(sql: "DELETE FROM assetTag WHERE assetID = ?", arguments: [assetID])
        for tagID in tagIDs {
            try AssetTag(assetID: assetID, tagID: tagID).insert(db)
        }
    }
}

// MARK: - ImportService

extension LibrarySession: ImportService {
    public func importItems(at urls: [URL], into folder: FolderID?) async throws -> ImportResult {
        try await importItems(urls.map { ImportItem(url: $0) }, into: folder)
    }

    public func importItems(_ items: [ImportItem], into folder: FolderID?) async throws -> ImportResult {
        let directoryPath = try await directoryPath(of: folder)
        let destination = rootURL.appendingPathComponent(directoryPath, isDirectory: true)
        var result = ImportResult()
        var scopes: [String] = []
        /// Relative path of each copied file → source URL to record once it is indexed.
        var sources: [String: String] = [:]

        for item in items {
            let url = item.url
            if let relative = RefbinPaths.relativePath(of: url, in: rootURL) {
                // Already inside the library: just make sure it is indexed.
                scopes.append(RefbinPaths.parent(of: relative))
                result.skipped.append(url)
                continue
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                result.failures.append(url)
                continue
            }
            guard isDirectory.boolValue || SupportedFormat.forURL(url) != nil else {
                result.skipped.append(url)
                continue
            }
            do {
                let target = Self.uniqueDestination(for: url.lastPathComponent, in: destination)
                try FileManager.default.copyItem(at: url, to: target)
                result.importedCount += 1
                if let source = item.sourceURL?.absoluteString, !isDirectory.boolValue,
                   let relative = RefbinPaths.relativePath(of: target, in: rootURL) {
                    sources[relative] = source
                }
            } catch {
                result.failures.append(url)
            }
        }

        let scope = scopes.reduce(directoryPath) { RefbinPaths.commonAncestor($0, $1) }
        await indexer.scanNow(scope: scope)

        if !sources.isEmpty {
            try await writer.write { [sources] db in
                for (path, source) in sources {
                    try db.execute(
                        sql: "UPDATE asset SET sourceURL = ? WHERE relativePath = ? AND sourceURL IS NULL",
                        arguments: [source, path])
                }
            }
        }
        return result
    }

    /// Downloads remote images (e.g. dragged from a browser) and imports them,
    /// recording the original URL as the source.
    public func importRemoteImages(_ urls: [URL], into folder: FolderID?) async throws -> ImportResult {
        let staging = try Self.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        var items: [ImportItem] = []
        var failures: [URL] = []
        for url in urls {
            do {
                let (temporary, response) = try await URLSession.shared.download(from: url)
                let name = Self.fileName(for: url, response: response)
                let target = Self.uniqueDestination(for: name, in: staging)
                try FileManager.default.moveItem(at: temporary, to: target)
                items.append(ImportItem(url: target, sourceURL: url))
            } catch {
                failures.append(url)
            }
        }
        var result = try await importItems(items, into: folder)
        result.failures += failures
        return result
    }

    /// Imports raw image data (e.g. a TIFF/PNG on the pasteboard with no file behind it).
    public func importImageData(_ data: Data, suggestedName: String, sourceURL: URL?, into folder: FolderID?) async throws -> ImportResult {
        let staging = try Self.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let target = staging.appendingPathComponent(suggestedName)
        try data.write(to: target)
        return try await importItems([ImportItem(url: target, sourceURL: sourceURL)], into: folder)
    }

    static func makeStagingDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RefbinImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// File name for a download: the URL's last component, with an extension from the MIME type if missing.
    static func fileName(for url: URL, response: URLResponse) -> String {
        var name = response.suggestedFilename ?? url.lastPathComponent
        if name.isEmpty || name == "/" { name = "image" }
        if SupportedFormat.forExtension((name as NSString).pathExtension) == nil,
           let mime = response.mimeType,
           let ext = UTType(mimeType: mime)?.preferredFilenameExtension,
           SupportedFormat.forExtension(ext) != nil {
            name = (name as NSString).deletingPathExtension + "." + ext
        }
        return name
    }

    /// `name.png`, `name 2.png`, `name 3.png`, … — Finder's convention.
    public static func uniqueDestination(for fileName: String, in directory: URL) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }
}

// MARK: - Batch operations

extension LibrarySession: BatchService {
    public func batchRename(_ ids: [AssetID], template: RenameTemplate) async throws -> BatchRenameResult {
        let assets = try await writer.read { db in
            try ids.compactMap { try Asset.fetchOne(db, key: $0) }
        }
        var result = BatchRenameResult()
        let now = Date()
        try await recordingChanges(.rename) {
            for (index, asset) in assets.enumerated() {
                guard let id = asset.id else { continue }
                let desired = template.fileName(for: asset, index: index, now: now)
                guard !desired.isEmpty, desired != asset.fileName,
                      !(desired as NSString).deletingPathExtension.isEmpty
                else {
                    result.unchanged += 1
                    continue
                }
                let directory = fileURL(for: asset).deletingLastPathComponent()
                let finalName = Self.uniqueDestination(for: desired, in: directory).lastPathComponent
                do {
                    try await rename(id, to: finalName)
                    result.renamed += 1
                } catch {
                    result.failures.append(asset.fileName)
                }
            }
        }
        return result
    }

    public func export(
        _ ids: [AssetID],
        options: ExportOptions,
        to directory: URL,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> ExportResult {
        let assets = try await writer.read { db in
            try ids.compactMap { try Asset.fetchOne(db, key: $0) }
        }
        var result = ExportResult()
        for (index, asset) in assets.enumerated() {
            try Task.checkCancellation()
            let source = fileURL(for: asset)
            do {
                result.exported.append(try await ImageExporter.export(source, to: directory, options: options))
            } catch {
                result.failures.append(source)
            }
            progress?(index + 1, assets.count)
        }
        return result
    }
}
