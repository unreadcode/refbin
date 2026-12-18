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
    /// Set when a pass was asked for while one was running: new work may have arrived after
    /// the running pass last looked, so it checks again when it ends even if it got nowhere.
    private var analysisRequestedWhileRunning = false
    /// Bumped whenever the running analysis pass is replaced, so the old one's finish is ignored.
    private var analysisGeneration = 0
    private var isPaused = false
    private var focusFolder: FolderID?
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

    /// Whether the library folder is there (its volume mounted) and may be read. Checked
    /// before trusting a scan or a read failure, which on an unplugged drive, or one the app
    /// has lost permission for, say nothing about the files.
    static func isReachable(_ rootURL: URL) -> Bool {
        DirectoryScanner.canList(rootURL)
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
        guard metadataTask == nil, !isPaused else { return }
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

    /// Stops the running pass (its in-flight images finish) and starts over with the
    /// library's current options and focus.
    func restartAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisGeneration += 1
        startAnalysisPassIfNeeded()
    }

    /// Pauses or resumes background work. Paused, nothing new is indexed or analysed except
    /// images queued by "Analyze Now"; the scanner still follows files coming and going.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused {
            let running = [metadataTask, analysisTask].compactMap { $0 }
            for task in running { task.cancel() }
            metadataTask = nil
            analysisTask = nil
            analysisGeneration += 1
            // Let the analyser helper exit once the images in flight are done.
            Task { [analyzer] in
                for task in running { await task.value }
                analyzer.relinquish()
            }
            requestAnalysis()  // "Analyze Now" items still run.
        } else {
            startMetadataPassIfNeeded()
        }
    }

    /// The folder being browsed; its images (and its subfolders') are analysed first.
    func setFocus(_ folder: FolderID?) {
        guard folder != focusFolder else { return }
        focusFolder = folder
        if analysisTask != nil { restartAnalysis() }
    }

    private func startAnalysisPassIfNeeded() {
        guard analysisTask == nil, metadataTask == nil else {
            if analysisTask != nil { analysisRequestedWhileRunning = true }
            return
        }
        analysisRequestedWhileRunning = false
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        let generation = analysisGeneration
        let pass = AnalysisPass(onlyQueued: isPaused, focus: focusFolder)
        analysisTask = Task(priority: .background) { [rootURL, writer, analyzer] in
            let progressed = await Self.runAnalysisPass(pass, rootURL: rootURL, writer: writer, analyzer: analyzer)
            self.analysisPassFinished(generation: generation, progressed: progressed)
        }
    }

    private func analysisPassFinished(generation: Int, progressed: Bool) {
        // Replaced by a restart or a pause meanwhile.
        guard generation == analysisGeneration else { return }
        analysisTask = nil
        guard Self.isReachable(rootURL) else { return waitForRoot() }
        // A pass that got nowhere (every image it tried failed to save) is not retried at
        // once, or it would spin; the next change to the library starts it again. Unless that
        // change came while it ran: then its request was turned away and must be honoured now.
        let requested = analysisRequestedWhileRunning
        analysisRequestedWhileRunning = false
        guard progressed || requested else { return }
        let onlyQueued = isPaused
        Task { [writer] in
            let remaining = (try? await writer.read { db in try Self.pendingAnalysisCount(db, onlyQueued: onlyQueued) }) ?? 0
            if remaining > 0 {
                self.startAnalysisPassIfNeeded()
            } else {
                // Vision work fragments the heap; hand the freed pages back so the idle
                // footprint returns to the browsing baseline instead of staying at the peak.
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    struct AnalysisPass: Sendable {
        /// Paused: only images queued by "Analyze Now".
        var onlyQueued: Bool
        var focus: FolderID?
    }

    static func pendingAnalysisCount(_ db: Database, onlyQueued: Bool = false) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE \(pendingFilter(onlyQueued: onlyQueued))") ?? 0
    }

    private static func pendingFilter(onlyQueued: Bool) -> String {
        onlyQueued
            ? "\(AnalysisScope.missingPartsSQL) AND asset.id IN (SELECT assetID FROM analysisQueue)"
            : AnalysisScope.pendingSQL
    }

    /// Analyses batches until nothing is pending. Each batch is fetched afresh, so images
    /// queued by "Analyze Now" come first, then the folder being browsed, then the rest in
    /// library order. Returns whether any image was saved.
    private static func runAnalysisPass(_ pass: AnalysisPass, rootURL: URL, writer: any DatabaseWriter,
                                        analyzer: any ImageAnalyzing) async -> Bool {
        var progressed = false
        // Images whose results could not be saved, so the next batch does not fetch them again.
        var stuck: Set<AssetID> = []
        while !Task.isCancelled {
            let batch: [(asset: Asset, done: AnalysisParts)]
            let options: AnalysisOptions
            do {
                (batch, options) = try await writer.read { [stuck] db in
                    var sql = "SELECT asset.* FROM asset WHERE \(pendingFilter(onlyQueued: pass.onlyQueued))"
                    var arguments: StatementArguments = []
                    if !stuck.isEmpty {
                        sql += " AND asset.id NOT IN (\(stuck.map(String.init).joined(separator: ",")))"
                    }
                    sql += " ORDER BY asset.id IN (SELECT assetID FROM analysisQueue) DESC"
                    if let focus = pass.focus {
                        sql += """
                            , asset.folderID IN (
                                WITH RECURSIVE sub(id) AS (
                                    SELECT ? UNION SELECT folder.id FROM folder JOIN sub ON folder.parentID = sub.id
                                )
                                SELECT id FROM sub) DESC
                            """
                        arguments += [focus]
                    }
                    sql += ", asset.id LIMIT \(analysisBatchSize)"
                    let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
                    let assets = try rows.map { row in
                        (try Asset(row: row), AnalysisParts(rawValue: row["analyzedParts"] ?? 0))
                    }
                    return (assets, try AnalysisScope.options(db))
                }
            } catch {
                return progressed
            }
            guard !batch.isEmpty else { return progressed }

            let saved = await withTaskGroup(of: (AssetID?, Bool).self) { group -> [(AssetID?, Bool)] in
                var results: [(AssetID?, Bool)] = []
                var iterator = batch.makeIterator()
                func add(_ item: (asset: Asset, done: AnalysisParts)) {
                    // Only the kinds this image is missing.
                    let missing = options.limited(to: options.parts.subtracting(item.done))
                    group.addTask {
                        (item.asset.id, await analyzeAndStore(item.asset, options: missing, rootURL: rootURL,
                                                              writer: writer, analyzer: analyzer))
                    }
                }
                for _ in 0..<visionConcurrency {
                    guard let asset = iterator.next() else { break }
                    add(asset)
                }
                while let result = await group.next() {
                    results.append(result)
                    if Task.isCancelled { continue }
                    if let asset = iterator.next() { add(asset) }
                }
                return results
            }
            for (id, ok) in saved {
                if ok { progressed = true } else if let id { stuck.insert(id) }
            }
            // The drive went away: stop here; the pass restarts when it is back.
            if !isReachable(rootURL) { return progressed }
        }
        return progressed
    }

    /// Analyses one asset and writes the kinds asked for, unless the file changed meanwhile.
    /// Returns whether the result was saved.
    private static func analyzeAndStore(_ asset: Asset, options: AnalysisOptions, rootURL: URL,
                                        writer: any DatabaseWriter, analyzer: any ImageAnalyzing) async -> Bool {
        guard let id = asset.id, let hash = asset.sha256, !Task.isCancelled else { return false }
        let url = rootURL.appendingPathComponent(asset.relativePath)
        let analysis = await analyzer.analyze(fileAt: url, format: asset.format, options: options)
        // Unreadable because the drive is gone, not because the file is bad: try again later.
        if analysis == nil, !isReachable(rootURL) { return false }
        do {
            try await writer.write { db in
                // The hash check makes a stale result (file edited during analysis) a no-op.
                guard try String.fetchOne(db, sql: "SELECT sha256 FROM asset WHERE id = ?", arguments: [id]) == hash else { return }
                try store(analysis, parts: options.parts, for: id, db)
            }
            return true
        } catch {
            return false
        }
    }

    /// Writes the kinds in `parts` and marks them done. Kinds not asked for keep what an
    /// earlier analysis found.
    static func store(_ analysis: ImageAnalysis?, parts: AnalysisParts = .all, for id: AssetID, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM analysisQueue WHERE assetID = ?", arguments: [id])
        guard let analysis else {
            try db.execute(sql: "UPDATE asset SET analysisState = ?, analyzedParts = analyzedParts | ? WHERE id = ?",
                           arguments: [AnalysisState.failed.rawValue, parts.rawValue, id])
            return
        }
        if parts.contains(.text) {
            let text = analysis.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                try db.execute(sql: "DELETE FROM assetOCR WHERE assetID = ?", arguments: [id])
            } else {
                try db.execute(sql: """
                    INSERT INTO assetOCR(assetID, text, recognizedAt) VALUES (?, ?, ?)
                    ON CONFLICT(assetID) DO UPDATE SET text = excluded.text, recognizedAt = excluded.recognizedAt
                    """, arguments: [id, text, Date()])
            }
        }
        if parts.contains(.colors) {
            try db.execute(sql: "DELETE FROM assetColor WHERE assetID = ?", arguments: [id])
            for (rank, dominant) in analysis.colors.enumerated() {
                let c = dominant.color
                try db.execute(sql: """
                    INSERT INTO assetColor(assetID, rank, l, a, b, ratio, bucket) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [id, rank, c.l, c.a, c.b, dominant.ratio, ColorBucket.id(for: c)])
            }
        }
        if parts.contains(.similarity) {
            try db.execute(sql: "DELETE FROM assetFeaturePrint WHERE assetID = ?", arguments: [id])
            if let print = analysis.featurePrint {
                try db.execute(sql: "INSERT INTO assetFeaturePrint(assetID, revision, data) VALUES (?, ?, ?)",
                               arguments: [id, print.revision, print.data])
            }
        }
        try db.execute(sql: "UPDATE asset SET analysisState = ?, analyzedParts = analyzedParts | ? WHERE id = ?",
                       arguments: [AnalysisState.ready.rawValue, parts.rawValue, id])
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
