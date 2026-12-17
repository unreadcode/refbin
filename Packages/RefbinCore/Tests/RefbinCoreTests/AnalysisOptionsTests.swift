import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import RefbinCore

/// Records what it was asked to analyse and returns only the kinds asked for, without Vision.
final class RecordingAnalyzer: ImageAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(name: String, options: AnalysisOptions)] = []

    var recorded: [(name: String, options: AnalysisOptions)] {
        lock.withLock { calls }
    }

    func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis? {
        let name = url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
        lock.withLock { calls.append((name, options)) }
        return ImageAnalysis(
            ocrText: options.ocr == .off ? "" : "text of \(url.lastPathComponent)",
            featurePrint: options.similarity ? FeatureVector(revision: 1, values: [1, 0, 0]) : nil,
            colors: options.colors ? [DominantColor(color: LabColor(l: 50, a: 0, b: 0), ratio: 1)] : [])
    }

    func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        await analyze(fileAt: url, format: format, options: AnalysisOptions())
    }

    func featurePrint(fileAt url: URL) async -> FeatureVector? { nil }
    func featurePrint(imageData: Data) async -> FeatureVector? { nil }
    func removeBackground(fileAt url: URL) async -> CutoutOutcome { .unreadable }
    func detectCodes(fileAt url: URL) async -> [DetectedCode]? { nil }
}

/// Per-library analysis kinds, pausing, "Analyze Now" and the browsing-folder priority.
@Suite(.serialized) struct AnalysisOptionsTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let analyzer = RecordingAnalyzer()
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"),
            analyzer: analyzer)
    }

    /// Writes `count` images into two folders and indexes them under `policy` and `options`.
    private func indexed(_ count: Int, policy: AnalysisPolicy = .everything,
                         options: AnalysisOptions = AnalysisOptions()) async throws -> [Asset] {
        try await session.writer.write { db in
            try AnalysisScope.setPolicy(policy, db)
            try AnalysisScope.setOptions(options, db)
        }
        for index in 0..<count {
            _ = try root.writePNG("album\(index % 2)/\(index).png")
        }
        await session.start()
        await session.rescan()
        #expect(await eventually {
            let assets = (try? await session.assets(matching: AssetQuery())) ?? []
            return assets.count == count && assets.allSatisfy { $0.metadataState == .ready }
        })
        return try await session.assets(matching: AssetQuery())
    }

    private func parts(_ id: AssetID) async throws -> AnalysisParts {
        AnalysisParts(rawValue: try await session.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT analyzedParts FROM asset WHERE id = ?", arguments: [id]) ?? 0
        })
    }

    private func info(_ id: AssetID) async throws -> AssetAnalysisInfo {
        try await session.writer.read { db in try LibrarySession.analysisInfo(db, asset: id) }
    }

    private func pending() async throws -> Int {
        try await session.writer.read { db in try LibraryIndexer.pendingAnalysisCount(db) }
    }

    /// Off kinds are not run; turning one on later runs only that kind, keeping the rest.
    @Test func runsOnlyTheKindsTurnedOn() async throws {
        let assets = try await indexed(3, options: AnalysisOptions(ocr: .off, similarity: false, colors: true))
        defer { Task { [session] in await session.stop() } }
        let ids = assets.compactMap(\.id)
        #expect(await eventually { (try? await pending()) == 0 })
        for id in ids { #expect(try await parts(id) == .colors) }
        let first = try #require(ids.first)
        var found = try await info(first)
        #expect(found.colors.count == 1 && !found.hasFeaturePrint && found.ocrText.isEmpty)
        #expect(analyzer.recorded.allSatisfy { $0.options == AnalysisOptions(ocr: .off, similarity: false, colors: true) })

        // Similar-image search and fast OCR on: only those run, colours are kept.
        let before = analyzer.recorded.count
        try await session.setAnalysisOptions(AnalysisOptions(ocr: .fast, similarity: true, colors: true))
        #expect(await eventually { (try? await pending()) == 0 && analyzer.recorded.count == before + 3 })
        let second = analyzer.recorded.dropFirst(before)
        #expect(second.allSatisfy { $0.options == AnalysisOptions(ocr: .fast, similarity: true, colors: false) })
        for id in ids { #expect(try await parts(id) == .all) }
        found = try await info(first)
        #expect(found.colors.count == 1 && found.hasFeaturePrint && !found.ocrText.isEmpty)

        // Off again: nothing pending, nothing deleted.
        try await session.setAnalysisOptions(AnalysisOptions(ocr: .off, similarity: false, colors: false))
        #expect(try await pending() == 0)
        #expect(try await info(first).hasFeaturePrint)
        let settings = try await session.analysisSettings()
        #expect(settings.options == AnalysisOptions(ocr: .off, similarity: false, colors: false))
    }

    /// Paused, nothing new is indexed or analysed except what "Analyze Now" asks for.
    @Test func pausesAndStillAnalyzesOnRequest() async throws {
        let assets = try await indexed(4, policy: .selectedFolders)
        defer { Task { [session] in await session.stop() } }
        #expect(analyzer.recorded.isEmpty)
        await session.setBackgroundWorkPaused(true)

        let target = try #require(assets.first { $0.relativePath == "album1/1.png" }?.id)
        #expect(try await session.analyzeNow([target]) == 1)
        #expect(await eventually { (try? await parts(target)) == .all })
        #expect(analyzer.recorded.map(\.name) == ["album1/1.png"])

        // The whole library turned on while paused: it waits.
        try await session.setAnalysisPolicy(.everything)
        _ = try root.writePNG("album0/new.png")
        await session.rescan()
        try await Task.sleep(for: .milliseconds(600))
        #expect(analyzer.recorded.count == 1)
        let fresh = try await session.assets(matching: AssetQuery()).first { $0.fileName == "new.png" }
        #expect(fresh?.metadataState == .pending)
        #expect(try await pending() == 3)

        await session.setBackgroundWorkPaused(false)
        #expect(await eventually {
            let all = (try? await session.assets(matching: AssetQuery())) ?? []
            return all.count == 5 && all.allSatisfy { $0.analysisState == .ready }
        })
        #expect(analyzer.recorded.count == 5)
    }

    /// Queued images go first, then the folder being browsed, then the rest.
    @Test func analyzesQueuedThenBrowsedFolderFirst() async throws {
        let assets = try await indexed(6, policy: .selectedFolders)  // album0: 0 2 4, album1: 1 3 5
        defer { Task { [session] in await session.stop() } }
        await session.setBackgroundWorkPaused(true)
        let queued = try #require(assets.first { $0.relativePath == "album0/4.png" }?.id)
        let album1 = try #require(try await session.folderTree().first { $0.folder.name == "album1" }?.id)
        try await session.writer.write { db in
            try db.execute(sql: "INSERT INTO analysisQueue(assetID) VALUES (?)", arguments: [queued])
            try AnalysisScope.setPolicy(.everything, db)
        }
        await session.setAnalysisFocus(folder: album1)
        await session.setBackgroundWorkPaused(false)
        #expect(await eventually { analyzer.recorded.count == 6 })
        // Two images are analysed at a time, so the first two may start in either order.
        let order = analyzer.recorded.map(\.name)
        #expect(order.prefix(2).contains("album0/4.png"))
        #expect(Set(order.prefix(4)) == ["album0/4.png", "album1/1.png", "album1/3.png", "album1/5.png"])
    }

    /// Re-analysing runs every kind again, even under the basic index.
    @Test func reanalyzesUnderTheBasicIndex() async throws {
        let assets = try await indexed(2, policy: .selectedFolders)
        defer { Task { [session] in await session.stop() } }
        let id = try #require(assets.first?.id)
        try await session.reanalyze([id])
        #expect(await eventually { (try? await parts(id)) == .all })
        #expect(analyzer.recorded.count == 1)
        #expect(try await pending() == 0)
    }

    @Test func optionsSurviveTheWire() {
        for ocr in OCRMode.allCases {
            for similarity in [false, true] {
                for colors in [false, true] {
                    let options = AnalysisOptions(ocr: ocr, similarity: similarity, colors: colors)
                    #expect(AnalysisOptions(wireValue: options.wireValue) == options)
                }
            }
        }
    }
}
