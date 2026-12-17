import Darwin
import Foundation
import GRDB

/// Keeps a library's database in step with its folder on disk and fills in
/// per-asset metadata in the background.
///
/// Pipeline:
/// 1. `DirectoryScanner` walks the changed subtree (FSEvents tells us which).
/// 2. `LibrarySync` reconciles rows in one write transaction.
/// 3. The metadata pass (≤ 3 concurrent jobs) reads dimensions and SHA-256 and
///    pre-renders the grid thumbnail for every `.pending` asset.
/// 4. The analysis pass (background priority, ≤ 2 concurrent Vision jobs) runs OCR,
///    the feature print and dominant colours for every analysed-but-not-yet image.
actor LibraryIndexer {
    static let metadataConcurrency = 3
    private static let metadataBatchSize = 48
    /// Vision jobs are memory- and GPU-heavy; two at a time keeps the app responsive.
    static let visionConcurrency = 2
    private static let analysisBatchSize = 16

    private let rootURL: URL
    private let writer: any DatabaseWriter
    private let thumbnails: ThumbnailService
    private let analyzer: any ImageAnalyzing
    private var watcher: FileSystemWatcher?

    /// Subtree waiting to be scanned; `nil` = nothing pending. Requests merge to their common ancestor.
    private var pendingScope: String?
    private var isScanning = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var metadataTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    /// Polls for the library folder while its volume is unmounted (FSEvents does not say
    /// when an unplugged drive comes back).
    private var rootWaitTask: Task<Void, Never>?

    init(rootURL: URL, writer: any DatabaseWriter, thumbnails: ThumbnailService, analyzer: any ImageAnalyzing) {
        self.rootURL = rootURL
        self.writer = writer
        self.thumbnails = thumbnails
        self.analyzer = analyzer
    }

    func start() {
        guard watcher == nil else { return }
        let watcher = FileSystemWatcher(root: rootURL) { [weak self] batch in
            guard let self else { return }
            Task { await self.handle(batch) }
        }
        watcher.start()
        self.watcher = watcher
        requestScan(scope: "")
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        metadataTask?.cancel()
        metadataTask = nil
        analysisTask?.cancel()
        analysisTask = nil
        rootWaitTask?.cancel()
        rootWaitTask = nil
    }

    /// Scans a subtree now (merging with any pending request) and waits until the queue drains.
    ///
    /// If a scan is already running (e.g. started by a file-system event while an import was
    /// still copying), waits for the drain loop, which picks up this request before it ends.
    /// Returning early here would let callers apply metadata to rows that do not exist yet.
    func scanNow(scope: String = "") async {
        requestScan(scope: scope)
        if isScanning {
            await withCheckedContinuation { drainWaiters.append($0) }
        } else {
            await drainScans()
        }
    }

    // MARK: - Scanning

    private func handle(_ batch: FileSystemEventBatch) {
        if batch.requiresFullRescan {
            requestScan(scope: "")
            return
        }
        var scope: String?
        for path in batch.paths {
            guard let relative = RefbinPaths.relativePath(of: URL(fileURLWithPath: path), in: rootURL) else { continue }
            // Ignore Refbin's own store and other hidden entries.
            if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            // An event on X may mean X was created or removed; rescan its parent.
            let directory = RefbinPaths.parent(of: relative)
            scope = scope.map { RefbinPaths.commonAncestor($0, directory) } ?? directory
        }
        if let scope { requestScan(scope: scope) }
    }

    private func requestScan(scope: String) {
        pendingScope = pendingScope.map { RefbinPaths.commonAncestor($0, scope) } ?? scope
        if !isScanning {
            Task { await drainScans() }
        }
    }

    private func drainScans() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        while let requested = pendingScope {
            pendingScope = nil
            // A missing root (external drive unplugged, network share dropped) scans as an
            // empty folder, which would delete every record. Wait for it to come back.
            guard Self.isReachable(rootURL) else {
                waitForRoot()
                continue
            }
            let scope = nearestExistingDirectory(requested)
            do {
                let result = try DirectoryScanner.scan(root: rootURL, scope: scope)
                // Unplugged mid-scan: the listing stops short, and applying it would remove
                // every file it did not reach. Scan again once the drive is back.
                guard Self.isReachable(rootURL) else {
                    pendingScope = pendingScope.map { RefbinPaths.commonAncestor($0, scope) } ?? scope
                    waitForRoot()
                    break
                }
                let rootURL = self.rootURL
                _ = try await writer.write { db in
                    let changes = try LibrarySync.apply(result, to: db)
                    if scope.isEmpty { try AnalysisScope.decideIfNeeded(db, rootURL: rootURL) }
                    return changes
                }
            } catch {
                // A transient error (e.g. directory vanished mid-scan) is retried on the next event.
            }
        }
        let waiters = drainWaiters
        drainWaiters = []
        waiters.forEach { $0.resume() }
        startMetadataPassIfNeeded()
    }

    /// Rescans everything once the library folder is back.
    private func waitForRoot() {
        guard rootWaitTask == nil, watcher != nil else { return }
        rootWaitTask = Task { [rootURL] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Self.isReachable(rootURL) { break }
            }
            guard !Task.isCancelled else { return }
            self.rootReturned()
        }
    }

    private func rootReturned() {
        rootWaitTask = nil
        requestScan(scope: pendingScope ?? "")
    }

    /// Whether the library folder is there (its volume mounted). Checked before trusting a
    /// scan or a read failure, which on an unplugged drive say nothing about the files.
    static func isReachable(_ rootURL: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func nearestExistingDirectory(_ relative: String) -> String {
        var current = relative
        while !current.isEmpty {
            var isDirectory: ObjCBool = false
            let url = rootURL.appendingPathComponent(current, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return current
            }
            current = RefbinPaths.parent(of: current)
        }
        return ""
    }

    // MARK: - Metadata pass

    private func startMetadataPassIfNeeded() {
        guard metadataTask == nil else { return }
        // While the drive is away the pass would only fail; the rescan on its return restarts it.
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        metadataTask = Task(priority: .utility) { [rootURL, writer, thumbnails] in
            await Self.runMetadataPass(rootURL: rootURL, writer: writer, thumbnails: thumbnails)
            self.metadataPassFinished()
        }
    }

    private func metadataPassFinished() {
        metadataTask = nil
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        // New pending rows may have arrived while the pass was finishing.
        Task { [writer] in
            let remaining = (try? await writer.read { db in
                try Asset.filter(Asset.Columns.metadataState == MetadataState.pending.rawValue).fetchCount(db)
            }) ?? 0
            if remaining > 0 {
                self.startMetadataPassIfNeeded()
            } else {
                self.startAnalysisPassIfNeeded()
            }
        }
    }

    // MARK: - Analysis pass (OCR, feature print, colours)

    /// Starts analysing pending assets unless a pass is already running.
    func requestAnalysis() {
        startAnalysisPassIfNeeded()
    }

    private func startAnalysisPassIfNeeded() {
        guard analysisTask == nil, metadataTask == nil else { return }
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        analysisTask = Task(priority: .background) { [rootURL, writer, analyzer] in
            await Self.runAnalysisPass(rootURL: rootURL, writer: writer, analyzer: analyzer)
            self.analysisPassFinished()
        }
    }

    private func analysisPassFinished() {
        analysisTask = nil
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        Task { [writer] in
            let remaining = (try? await writer.read { db in try Self.pendingAnalysisCount(db) }) ?? 0
            if remaining > 0 {
                self.startAnalysisPassIfNeeded()
            } else {
                // Vision work fragments the heap; hand the freed pages back so the idle
                // footprint returns to the browsing baseline instead of staying at the peak.
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    /// Analysable images not analysed yet, limited to the turned-on folders when the
    /// library only analyses those.
    private static let pendingAnalysisFilter = """
        metadataState = 1 AND analysisState = 0 AND deletedAt IS NULL AND sha256 IS NOT NULL
        AND \(AnalysisScope.eligibleSQL)
        """

    static func pendingAnalysisCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE \(pendingAnalysisFilter)") ?? 0
    }

    private static func runAnalysisPass(rootURL: URL, writer: any DatabaseWriter, analyzer: any ImageAnalyzing) async {
        var lastSeenID: AssetID = 0
        while !Task.isCancelled {
            let batch: [Asset]
            do {
                batch = try await writer.read { [lastSeenID] db in
                    try Asset.fetchAll(db, sql: """
                        SELECT * FROM asset WHERE \(pendingAnalysisFilter) AND id > ?
                        ORDER BY id LIMIT \(analysisBatchSize)
                        """, arguments: [lastSeenID])
                }
            } catch {
                return
            }
            guard let last = batch.last?.id else { return }
            lastSeenID = last

            await withTaskGroup(of: Void.self) { group in
                var iterator = batch.makeIterator()
                for _ in 0..<visionConcurrency {
                    guard let asset = iterator.next() else { break }
                    group.addTask { await analyzeAndStore(asset, rootURL: rootURL, writer: writer, analyzer: analyzer) }
                }
                while await group.next() != nil {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let asset = iterator.next() {
                        group.addTask { await analyzeAndStore(asset, rootURL: rootURL, writer: writer, analyzer: analyzer) }
                    }
                }
            }
        }
    }

    /// Analyses one asset and writes the results, unless the file changed meanwhile.
    private static func analyzeAndStore(_ asset: Asset, rootURL: URL, writer: any DatabaseWriter, analyzer: any ImageAnalyzing) async {
        guard let id = asset.id, let hash = asset.sha256, !Task.isCancelled else { return }
        let url = rootURL.appendingPathComponent(asset.relativePath)
        let analysis = await analyzer.analyze(fileAt: url, format: asset.format)
        // Unreadable because the drive is gone, not because the file is bad: try again later.
        if analysis == nil, !isReachable(rootURL) { return }
        try? await writer.write { db in
            // The hash check makes a stale result (file edited during analysis) a no-op.
            guard try String.fetchOne(db, sql: "SELECT sha256 FROM asset WHERE id = ?", arguments: [id]) == hash else { return }
            try store(analysis, for: id, db)
        }
    }

    static func store(_ analysis: ImageAnalysis?, for id: AssetID, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM assetColor WHERE assetID = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM assetFeaturePrint WHERE assetID = ?", arguments: [id])
        guard let analysis else {
            try db.execute(sql: "DELETE FROM assetOCR WHERE assetID = ?", arguments: [id])
            try db.execute(sql: "UPDATE asset SET analysisState = ? WHERE id = ?", arguments: [AnalysisState.failed.rawValue, id])
            return
        }
        let text = analysis.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            try db.execute(sql: "DELETE FROM assetOCR WHERE assetID = ?", arguments: [id])
        } else {
            try db.execute(sql: """
                INSERT INTO assetOCR(assetID, text, recognizedAt) VALUES (?, ?, ?)
                ON CONFLICT(assetID) DO UPDATE SET text = excluded.text, recognizedAt = excluded.recognizedAt
                """, arguments: [id, text, Date()])
        }
        for (rank, dominant) in analysis.colors.enumerated() {
            let c = dominant.color
            try db.execute(sql: """
                INSERT INTO assetColor(assetID, rank, l, a, b, ratio, bucket) VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [id, rank, c.l, c.a, c.b, dominant.ratio, ColorBucket.id(for: c)])
        }
        if let print = analysis.featurePrint {
            try db.execute(sql: "INSERT INTO assetFeaturePrint(assetID, revision, data) VALUES (?, ?, ?)",
                           arguments: [id, print.revision, print.data])
        }
        try db.execute(sql: "UPDATE asset SET analysisState = ? WHERE id = ?", arguments: [AnalysisState.ready.rawValue, id])
    }

    private static func runMetadataPass(rootURL: URL, writer: any DatabaseWriter, thumbnails: ThumbnailService) async {
        var lastSeenID: AssetID = 0
        while !Task.isCancelled {
            let batch: [Asset]
            let prewarm: Bool
            do {
                // The basic index (`.selectedFolders`) makes thumbnails only when they are shown.
                prewarm = try await writer.read { db in try AnalysisScope.policy(db) != .selectedFolders }
                batch = try await writer.read { [lastSeenID] db in
                    try Asset
                        .filter(Asset.Columns.metadataState == MetadataState.pending.rawValue)
                        .filter(Asset.Columns.id > lastSeenID)
                        .order(Asset.Columns.id)
                        .limit(metadataBatchSize)
                        .fetchAll(db)
                }
            } catch {
                return
            }
            guard let last = batch.last?.id else { return }
            lastSeenID = last

            let results = await withTaskGroup(of: MetadataResult?.self) { group in
                var iterator = batch.makeIterator()
                var collected: [MetadataResult] = []
                for _ in 0..<metadataConcurrency {
                    guard let asset = iterator.next() else { break }
                    group.addTask { await extractMetadata(asset, rootURL: rootURL, thumbnails: thumbnails, prewarm: prewarm) }
                }
                while let result = await group.next() {
                    if let result { collected.append(result) }
                    if let asset = iterator.next() {
                        group.addTask { await extractMetadata(asset, rootURL: rootURL, thumbnails: thumbnails, prewarm: prewarm) }
                    }
                }
                return collected
            }
            // Reads failed because the drive went away: keep the rows pending, stop for now.
            guard isReachable(rootURL) else { return }

            do {
                try await writer.write { db in
                    for result in results {
                        // Only apply if the file was not changed again meanwhile.
                        try db.execute(
                            sql: """
                                UPDATE asset SET width = ?, height = ?, sha256 = ?, metadataState = ?
                                WHERE id = ? AND fileSize = ? AND fileModifiedAt = ?
                                """,
                            arguments: [result.width, result.height, result.sha256, result.state.rawValue,
                                        result.id, result.fileSize, result.fileModifiedAt]
                        )
                    }
                    // A copy of a file that vanished earlier gets its metadata back.
                    try AssetTombstone.restoreByContent(results.filter { $0.sha256 != nil }.map(\.id), db)
                }
            } catch {
                return
            }
        }
    }

    private struct MetadataResult: Sendable {
        var id: AssetID
        var fileSize: Int64
        var fileModifiedAt: Date
        var width: Int?
        var height: Int?
        var sha256: String?
        var state: MetadataState
    }

    private static func extractMetadata(_ asset: Asset, rootURL: URL, thumbnails: ThumbnailService, prewarm: Bool) async -> MetadataResult? {
        guard let id = asset.id, !Task.isCancelled else { return nil }
        let url = rootURL.appendingPathComponent(asset.relativePath)
        let size = await MediaProbe.dimensions(of: url, format: asset.format)
        let hash = try? MediaProbe.sha256(of: url)
        if hash != nil, prewarm {
            await thumbnails.prewarm(asset, size: .small)
        }
        return MetadataResult(
            id: id,
            fileSize: asset.fileSize,
            fileModifiedAt: asset.fileModifiedAt,
            width: size?.width,
            height: size?.height,
            sha256: hash,
            state: hash == nil ? .failed : .ready
        )
    }
}
