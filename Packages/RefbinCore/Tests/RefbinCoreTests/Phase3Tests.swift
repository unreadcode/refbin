import CoreGraphics
import CoreText
import Foundation
import GRDB
import ImageIO
import Testing
import Vision
import UniformTypeIdentifiers
@testable import RefbinCore

// MARK: - Helpers

private func makeImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context)
    return context.makeImage()!
}

private func writeImage(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

/// Black text on white, large enough for reliable OCR.
private func textImage(_ text: String, width: Int = 1200, height: Int = 300) -> CGImage {
    makeImage(width: width, height: height) { context in
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("PingFang SC" as CFString, 96, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        context.textPosition = CGPoint(x: 40, y: 110)
        CTLineDraw(line, context)
    }
}

/// Fills `fraction` of the width with `left`, the rest with `right`.
private func splitImage(_ left: CGColor, _ right: CGColor, fraction: Double, size: Int = 200) -> CGImage {
    makeImage(width: size, height: size) { context in
        let split = CGFloat(Double(size) * fraction)
        context.setFillColor(left)
        context.fill(CGRect(x: 0, y: 0, width: split, height: CGFloat(size)))
        context.setFillColor(right)
        context.fill(CGRect(x: split, y: 0, width: CGFloat(size) - split, height: CGFloat(size)))
    }
}

/// Deterministic pseudo-random numbers for reproducible property tests.
private struct LCG {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

// MARK: - Colour science

@Suite struct ColorScienceTests {
    @Test func srgbToLab() {
        let red = LabColor(red: 1, green: 0, blue: 0)
        #expect(abs(red.l - 53.24) < 0.05)
        #expect(abs(red.a - 80.09) < 0.05)
        #expect(abs(red.b - 67.20) < 0.05)
        let white = LabColor(red: 1, green: 1, blue: 1)
        #expect(abs(white.l - 100) < 0.01 && abs(white.a) < 0.01 && abs(white.b) < 0.01)
    }

    @Test func hexRoundTrip() {
        for hex in ["#3366CC", "#000000", "#FFFFFF", "#C93227", "#7F7F7F"] {
            #expect(LabColor(hex: hex)?.hex == hex)
        }
        #expect(LabColor(hex: "zzz") == nil)
        #expect(LabColor(hex: "3366cc")?.hex == "#3366CC")
    }

    /// Reference pairs from Sharma, Wu & Dalal (2005), Table 1.
    @Test func ciede2000ReferenceValues() {
        let pairs: [(LabColor, LabColor, Double)] = [
            (LabColor(l: 50, a: 2.6772, b: -79.7751), LabColor(l: 50, a: 0, b: -82.7485), 2.0425),
            (LabColor(l: 50, a: 0, b: 0), LabColor(l: 50, a: -1, b: 2), 2.3669),
            (LabColor(l: 50, a: 2.5, b: 0), LabColor(l: 73, a: 25, b: -18), 27.1492),
            (LabColor(l: 60.2574, a: -34.0099, b: 36.2677), LabColor(l: 60.4626, a: -34.1751, b: 39.4387), 1.2644),
            (LabColor(l: 22.7233, a: 20.0904, b: -46.6940), LabColor(l: 23.0331, a: 14.9730, b: -42.5619), 2.0373),
        ]
        for (a, b, expected) in pairs {
            #expect(abs(a.deltaE2000(to: b) - expected) < 1e-4)
            #expect(abs(b.deltaE2000(to: a) - expected) < 1e-4) // symmetric
        }
    }

    /// The SQL pre-filter must never drop a colour that the exact ΔE₀₀ test would accept.
    @Test func bucketPrefilterIsComplete() {
        var random = LCG(state: 42)
        let tolerance = FilterCondition.defaultColorTolerance
        var checked = 0
        for _ in 0..<4000 {
            let query = LabColor(red: random.next(), green: random.next(), blue: random.next())
            let candidate = LabColor(
                l: query.l + (random.next() - 0.5) * 50,
                a: query.a + (random.next() - 0.5) * 80,
                b: query.b + (random.next() - 0.5) * 80)
            guard candidate.deltaE2000(to: query) <= tolerance else { continue }
            checked += 1
            let buckets = Set(ColorBucket.candidates(near: query, radius: ColorBucket.prefilterRadius(forTolerance: tolerance)))
            #expect(buckets.contains(ColorBucket.id(for: candidate)))
        }
        #expect(checked > 200)
    }

    @Test func dominantColorsOfTwoToneImage() {
        let red = CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        let blue = CGColor(srgbRed: 0.1, green: 0.2, blue: 0.8, alpha: 1)
        let colors = DominantColorExtractor.extract(from: splitImage(red, blue, fraction: 0.7))
        #expect(colors.count >= 2)
        #expect(colors[0].color.deltaE2000(to: LabColor(red: 0.85, green: 0.1, blue: 0.1)) < 3)
        #expect(abs(colors[0].ratio - 0.7) < 0.05)
        #expect(colors[1].color.deltaE2000(to: LabColor(red: 0.1, green: 0.2, blue: 0.8)) < 3)
        #expect(colors.count <= 5)
        #expect(colors == DominantColorExtractor.extract(from: splitImage(red, blue, fraction: 0.7))) // deterministic
    }

    @Test func dominantColorsIgnoreTransparentPixels() {
        let image = makeImage(width: 100, height: 100) { context in
            context.clear(CGRect(x: 0, y: 0, width: 100, height: 100))
            context.setFillColor(CGColor(srgbRed: 0, green: 0.7, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 30, height: 100))
        }
        let colors = DominantColorExtractor.extract(from: image)
        #expect(colors.count == 1)
        #expect(colors[0].ratio > 0.99)
    }
}

// MARK: - Vision

/// Whether Vision can read text here. GitHub's macOS runners are virtual machines where text
/// recognition comes back empty, so on CI the tests that need it are skipped after one try
/// (which logs Vision's error). Elsewhere they always run, so a real regression still fails.
enum TextRecognition {
    static let isAvailable: Bool = {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { return true }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = VisionAnalyzer.ocrLanguages
        do {
            try VNImageRequestHandler(cgImage: textImage("Refbin Phase 3"), options: [:]).perform([request])
        } catch {
            print("Vision text recognition failed on this machine: \(error)")
            return false
        }
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        print("Vision text recognition probe read: \(text.isEmpty ? "nothing" : text)")
        return text.localizedCaseInsensitiveContains("Refbin")
    }()
}

@Suite struct VisionTests {
    @Test(.enabled(if: TextRecognition.isAvailable, "Vision cannot read text on this machine"))
    func recognizesEnglishAndChineseText() {
        let english = VisionAnalyzer.recognizeText(in: textImage("Refbin Phase 3"))
        #expect(english.localizedCaseInsensitiveContains("Refbin"))
        let chinese = VisionAnalyzer.recognizeText(in: textImage("参考图库检索"))
        #expect(chinese.contains("参考图"))
    }

    @Test func featurePrintDistances() throws {
        let pattern = makeImage(width: 400, height: 300) { context in
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.9, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.3, alpha: 1))
            context.fillEllipse(in: CGRect(x: 60, y: 40, width: 220, height: 220))
        }
        let smaller = makeImage(width: 200, height: 150) { context in
            context.draw(pattern, in: CGRect(x: 0, y: 0, width: 200, height: 150))
        }
        let other = textImage("Completely different")
        let a = try #require(VisionAnalyzer.featurePrint(of: pattern))
        let b = try #require(VisionAnalyzer.featurePrint(of: smaller))
        let c = try #require(VisionAnalyzer.featurePrint(of: other))
        #expect(a.distance(to: a) < 1e-4)
        #expect(a.distance(to: b) < a.distance(to: c))
        #expect(a.distance(to: b) <= DuplicateFinder.similarDistance)

        // Storage round trip keeps the vector bit-for-bit.
        let restored = try #require(FeatureVector(revision: a.revision, data: a.data))
        #expect(restored == a)
        #expect(FeatureVector(revision: a.revision + 1, data: a.data)!.distance(to: a) == .infinity)
    }
}

// MARK: - Filters, smart folders, similarity, duplicates (database level)

@Suite struct FilterQueryTests {
    let database: LibraryDatabase
    let ids: [String: AssetID]

    init() throws {
        database = try LibraryDatabase.inMemory()
        var ids: [String: AssetID] = [:]
        try database.writer.write { db in
            func insert(_ path: String, rating: Int = 0, note: String = "", source: String? = nil, width: Int = 100, height: Int = 100, size: Int64 = 100, sha: String? = nil) throws {
                var asset = makeAsset(path, note: note, sourceURL: source)
                asset.rating = rating
                asset.width = width
                asset.height = height
                asset.fileSize = size
                asset.sha256 = sha
                asset.metadataState = .ready
                try asset.insert(db)
                ids[path] = asset.id
            }
            try insert("red.png", rating: 5, note: "poster idea", source: "https://example.com/red", width: 300, height: 100, size: 3_000_000, sha: "aaa")
            try insert("blue.jpg", rating: 3, source: "https://pinterest.com/pin/1", width: 100, height: 300, sha: "aaa")
            try insert("green.png", rating: 1, note: "", width: 100, height: 100, sha: "bbb")
            try insert("plain.webp", rating: 0, note: "   ", sha: "ccc")

            var group = TagGroup(name: "Style")
            try group.insert(db)
            var flat = Tag(name: "flat", groupID: group.id)
            try flat.insert(db)
            var logo = Tag(name: "logo")
            try logo.insert(db)
            try AssetTag(assetID: ids["red.png"]!, tagID: flat.id!).insert(db)
            try AssetTag(assetID: ids["red.png"]!, tagID: logo.id!).insert(db)
            try AssetTag(assetID: ids["blue.jpg"]!, tagID: logo.id!).insert(db)
            ids["#flat"] = flat.id
            ids["#logo"] = logo.id
            ids["#Style"] = group.id

            func color(_ path: String, _ lab: LabColor, ratio: Double, rank: Int = 0) throws {
                try db.execute(sql: "INSERT INTO assetColor(assetID, rank, l, a, b, ratio, bucket) VALUES (?,?,?,?,?,?,?)",
                               arguments: [ids[path]!, rank, lab.l, lab.a, lab.b, ratio, ColorBucket.id(for: lab)])
            }
            try color("red.png", LabColor(hex: "#D01818")!, ratio: 0.8)
            try color("blue.jpg", LabColor(hex: "#1830D0")!, ratio: 0.6)
            try color("blue.jpg", LabColor(hex: "#E01C1C")!, ratio: 0.02, rank: 1) // too small to count
            try color("green.png", LabColor(hex: "#20B040")!, ratio: 0.9)

            func vector(_ path: String, _ values: [Float]) throws {
                let v = FeatureVector(revision: 2, values: values)
                try db.execute(sql: "INSERT INTO assetFeaturePrint(assetID, revision, data) VALUES (?,?,?)", arguments: [ids[path]!, 2, v.data])
            }
            try vector("red.png", [1, 0, 0, 0])
            try vector("blue.jpg", [0.95, 0.1, 0, 0])
            try vector("green.png", [0.7, 0.7, 0, 0])
            try vector("plain.webp", [0, 0, 1, 0])
        }
        self.ids = ids
    }

    private func names(_ query: AssetQuery) throws -> [String] {
        try database.writer.read { db in try AssetRepository.fetchAssets(db, query: query) }.map(\.fileName)
    }

    private func names(_ conditions: FilterCondition..., match: AssetFilter.Match = .all) throws -> Set<String> {
        Set(try names(AssetQuery(filter: AssetFilter(match: match, conditions: conditions))))
    }

    @Test func ratingNoteAndSource() throws {
        #expect(try names(FilterCondition(field: .rating, op: .atLeast, number: 3)) == ["red.png", "blue.jpg"])
        #expect(try names(FilterCondition(field: .rating, op: .equals, number: 0)) == ["plain.webp"])
        #expect(try names(FilterCondition(field: .note, op: .isEmpty)) == ["blue.jpg", "green.png", "plain.webp"])
        #expect(try names(FilterCondition(field: .note, op: .contains, text: "POSTER")) == ["red.png"])
        #expect(try names(FilterCondition(field: .sourceURL, op: .contains, text: "pinterest")) == ["blue.jpg"])
        #expect(try names(FilterCondition(field: .sourceURL, op: .isNotEmpty)) == ["red.png", "blue.jpg"])
        #expect(try names(FilterCondition(field: .sourceURL, op: .notContains, text: "example")) == ["blue.jpg", "green.png", "plain.webp"])
    }

    @Test func tagsAndGroups() throws {
        let flat = ids["#flat"]!, logo = ids["#logo"]!
        #expect(try names(FilterCondition(field: .tags, op: .includesAny, ids: [flat, logo])) == ["red.png", "blue.jpg"])
        #expect(try names(FilterCondition(field: .tags, op: .includesAll, ids: [flat, logo])) == ["red.png"])
        #expect(try names(FilterCondition(field: .tags, op: .excludes, ids: [logo])) == ["green.png", "plain.webp"])
        #expect(try names(FilterCondition(field: .tags, op: .isEmpty)) == ["green.png", "plain.webp"])
        #expect(try names(FilterCondition(field: .tagGroup, op: .includesAny, ids: [ids["#Style"]!])) == ["red.png"])
    }

    @Test func formatSizeOrientationAndMatchAny() throws {
        #expect(try names(FilterCondition(field: .format, op: .includesAny, strings: ["PNG"])) == ["red.png", "green.png"])
        #expect(try names(FilterCondition(field: .fileSize, op: .atLeast, number: 2)) == ["red.png"])
        #expect(try names(FilterCondition(field: .orientation, text: "portrait")) == ["blue.jpg"])
        #expect(try names(FilterCondition(field: .orientation, text: "square")) == ["green.png", "plain.webp"])
        #expect(try names(
            FilterCondition(field: .rating, op: .atLeast, number: 5),
            FilterCondition(field: .format, op: .includesAny, strings: ["webp"]),
            match: .any) == ["red.png", "plain.webp"])
        // Conditions without a value are ignored rather than matching nothing.
        #expect(try names(FilterCondition(field: .tags, op: .includesAny)).count == 4)
    }

    @Test func colorSearchIsTwoStage() throws {
        let red = FilterCondition.color(LabColor(hex: "#C82020")!)
        // blue.jpg has a red cluster too, but under the minimum share.
        #expect(try names(red) == ["red.png"])
        #expect(try names(FilterCondition.color(LabColor(hex: "#1A2ECC")!)) == ["blue.jpg"])
        #expect(try names(FilterCondition.color(LabColor(hex: "#FFFF00")!)).isEmpty)
        // A tighter tolerance excludes a nearby but different shade.
        #expect(try names(FilterCondition.color(LabColor(hex: "#E04848")!, tolerance: 3)).isEmpty)
    }

    @Test func smartFolderScopeCombinesRulesAndText() throws {
        let id = try database.writer.write { db -> SmartFolderID in
            var folder = SmartFolder(
                name: "Rated logos",
                filter: AssetFilter(conditions: [
                    FilterCondition(field: .tags, op: .includesAny, ids: [ids["#logo"]!]),
                    FilterCondition(field: .rating, op: .atLeast, number: 3),
                ]))
            try folder.insert(db)
            return folder.id!
        }
        #expect(Set(try names(AssetQuery(scope: .smartFolder(id)))) == ["red.png", "blue.jpg"])
        #expect(try names(AssetQuery(scope: .smartFolder(id), sort: .ratingHighest)) == ["red.png", "blue.jpg"])

        // Stored as JSON and decoded back intact.
        let stored = try database.writer.read { db in try SmartFolder.fetchOne(db, key: id) }
        #expect(stored?.filter.conditions.count == 2)

        try database.writer.write { db in
            try db.execute(sql: "UPDATE smartFolder SET searchText = 'pinterest' WHERE id = ?", arguments: [id])
        }
        #expect(try names(AssetQuery(scope: .smartFolder(id))) == ["blue.jpg"])
        #expect(try names(AssetQuery(scope: .smartFolder(9999))).isEmpty)
    }

    @Test func similarityRanking() throws {
        let ranked = try names(AssetQuery(similarity: .asset(ids["red.png"]!)))
        // plain.webp is orthogonal (distance √2), beyond the cut-off.
        #expect(ranked == ["red.png", "blue.jpg", "green.png"])

        let external = FeatureVector(revision: 2, values: [0.6, 0.8, 0, 0])
        #expect(try names(AssetQuery(similarity: .vector(external))).first == "green.png")
        #expect(try names(AssetQuery(limit: 1, similarity: .vector(external))) == ["green.png"])
        // Filters still apply.
        let filtered = AssetQuery(filter: AssetFilter(conditions: [FilterCondition(field: .format, op: .includesAny, strings: ["jpg"])]),
                                  similarity: .asset(ids["red.png"]!))
        #expect(try names(filtered) == ["blue.jpg"])
        // Another revision is never compared.
        #expect(try names(AssetQuery(similarity: .vector(FeatureVector(revision: 1, values: [1, 0, 0, 0])))).isEmpty)
    }

    @Test func duplicateGroups() throws {
        let identical = try database.writer.read { db in try DuplicateFinder.identicalGroups(db) }
        #expect(identical.count == 1)
        #expect(Set(identical[0].assets.map(\.fileName)) == ["red.png", "blue.jpg"])
        // Highest resolution first (both 300×100 px here, so the larger file wins).
        #expect(identical[0].assets.first?.fileName == "red.png")

        let similar = try database.writer.read { db in try DuplicateFinder.similarGroups(db) }
        #expect(similar.count == 1)
        #expect(Set(similar[0].assets.map(\.fileName)) == ["red.png", "blue.jpg"])
    }

    @Test func closePairsMatchesBruteForce() {
        var random = LCG(state: 7)
        let n = 300, d = 16
        let vectors = (0..<n).map { i -> FeatureVector in
            // Clusters of 3 near-identical vectors plus noise.
            let base = (0..<d).map { k in Float(sin(Double((i / 3) * 31 + k))) }
            return FeatureVector(revision: 2, values: base.map { $0 + Float(random.next() - 0.5) * 0.05 })
        }
        let fast = DuplicateFinder.closePairs(matrix: vectors.flatMap(\.values), count: n, dimension: d, threshold: 0.3)
        var slow: [(Int, Int)] = []
        for i in 0..<n { for j in (i + 1)..<n where vectors[i].distance(to: vectors[j]) <= 0.3 { slow.append((i, j)) } }
        #expect(fast.map { "\($0.0)-\($0.1)" } == slow.map { "\($0.0)-\($0.1)" })
        #expect(!slow.isEmpty)
    }

    @Test func newContentResetsAnalysis() throws {
        let id = ids["green.png"]!
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET analysisState = 1 WHERE id = ?", arguments: [id])
            try db.execute(sql: "INSERT INTO assetOCR(assetID, text, recognizedAt) VALUES (?, 'hello world', ?)", arguments: [id, Date()])
        }
        #expect(try names(AssetQuery(text: "hello")) == ["green.png"])
        // A move/rename keeps the hash: analysis survives.
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET relativePath = 'moved.png', fileName = 'moved.png' WHERE id = ?", arguments: [id])
        }
        #expect(try names(AssetQuery(text: "hello")) == ["moved.png"])
        // New content: everything derived from the old pixels is dropped.
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET sha256 = 'zzz' WHERE id = ?", arguments: [id])
        }
        let state = try database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT analysisState FROM asset WHERE id = ?", arguments: [id])
        }
        #expect(state == 0)
        #expect(try names(AssetQuery(text: "hello")).isEmpty)
        let leftovers = try database.writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT (SELECT COUNT(*) FROM assetColor WHERE assetID = ?) + (SELECT COUNT(*) FROM assetFeaturePrint WHERE assetID = ?)
                """, arguments: [id, id])
        }
        #expect(leftovers == 0)
    }
}

// MARK: - Session level: background analysis, tag groups, smart folders

@Suite(.serialized) struct AnalysisPipelineTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url),
            rootURL: root.url,
            database: try LibraryDatabase.inMemory(),
            thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
    }

    @Test(.enabled(if: TextRecognition.isAvailable, "Vision cannot read text on this machine"))
    func backgroundPassAnalyzesNewFiles() async throws {
        try writeImage(textImage("Moodboard 2026"), to: root.url.appendingPathComponent("text.png"))
        let red = CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        let white = CGColor(gray: 1, alpha: 1)
        try writeImage(splitImage(red, white, fraction: 0.6), to: root.url.appendingPathComponent("a/red.png"))
        try writeImage(splitImage(red, white, fraction: 0.6), to: root.url.appendingPathComponent("b/red copy.png"))

        await session.start()
        defer { Task { [session] in await session.stop() } }

        let done = try await eventually(timeout: .seconds(60)) {
            let summary = try await session.writer.read { db in try AssetRepository.summary(db) }
            return summary.totalCount == 3 && summary.pendingIndexCount == 0 && summary.pendingAnalysisCount == 0
        }
        #expect(done)

        // OCR text is searchable through the same FTS index (trigram + short-term fallback).
        #expect(try await session.assets(matching: AssetQuery(text: "moodboard")).map(\.fileName) == ["text.png"])
        #expect(try await session.assets(matching: AssetQuery(text: "20")).map(\.fileName) == ["text.png"])

        let textAsset = try #require(try await session.assets(matching: AssetQuery(text: "moodboard")).first?.id)
        let info = try await session.writer.read { db in try LibrarySession.analysisInfo(db, asset: textAsset) }
        #expect(info.state == .ready)
        #expect(info.ocrText.contains("Moodboard"))
        #expect(info.hasFeaturePrint)
        #expect(!info.colors.isEmpty)

        // Colour search finds both red images, similarity ranks the copy next to the original.
        let reds = try await session.assets(matching: AssetQuery(filter: AssetFilter(conditions: [.color(LabColor(red: 0.85, green: 0.1, blue: 0.1))])))
        #expect(Set(reds.map(\.fileName)) == ["red.png", "red copy.png"])
        let original = try #require(reds.first(where: { $0.fileName == "red.png" })?.id)
        let similar = try await session.assets(matching: AssetQuery(similarity: .asset(original)))
        #expect(Array(similar.prefix(2).map(\.fileName)).sorted() == ["red copy.png", "red.png"])

        let identical = try await session.duplicateGroups(.identical)
        #expect(identical.count == 1 && identical[0].assets.count == 2)
        let lookalikes = try await session.duplicateGroups(.similar)
        #expect(lookalikes.contains { Set($0.assets.map(\.fileName)) == ["red.png", "red copy.png"] })

        // Re-analysis is queued and completes again.
        try await session.reanalyze([original])
        #expect(try await eventually(timeout: .seconds(30)) {
            try await session.writer.read { db in try LibraryIndexer.pendingAnalysisCount(db) } == 0
        })
    }

    @Test func tagGroupsAndSmartFolders() async throws {
        try root.writePNG("one.png")
        try root.writePNG("two.png")
        await session.rescan()
        let assets = try await session.assets(matching: AssetQuery(sort: .nameAscending))
        let one = try #require(assets.first?.id), two = try #require(assets.last?.id)
        try await session.setTags(["Logo", "Flat"], for: [one])
        try await session.setTags(["logo"], for: [two])

        let group = try await session.createTagGroup(named: "Style", color: "#FF8800")
        var catalog = try await session.writer.read { db in try LibrarySession.tagCatalog(db) }
        let flat = try #require(catalog.tags.first { $0.tag.name == "Flat" })
        let logo = try #require(catalog.tags.first { $0.tag.name == "Logo" })
        #expect(logo.count == 2 && flat.count == 1)
        try await session.moveTags([flat.tag.id!], toGroup: group.id)

        // Renaming onto an existing name merges.
        try await session.renameTag(flat.tag.id!, to: "logo")
        catalog = try await session.writer.read { db in try LibrarySession.tagCatalog(db) }
        #expect(catalog.tags.map(\.tag.name) == ["Logo"])
        #expect(catalog.tags.first?.count == 2)

        try await session.deleteTagGroup(group.id!)
        catalog = try await session.writer.read { db in try LibrarySession.tagCatalog(db) }
        #expect(catalog.groups.isEmpty)

        var folder = try await session.saveSmartFolder(SmartFolder(
            name: "  Logos  ",
            filter: AssetFilter(conditions: [FilterCondition(field: .tags, op: .includesAny, ids: [logo.tag.id!])])))
        #expect(folder.name == "Logos")
        #expect(try await session.assets(matching: AssetQuery(scope: .smartFolder(folder.id!))).count == 2)

        folder.filter.conditions.append(FilterCondition(field: .name, op: .contains, text: "one"))
        folder = try await session.saveSmartFolder(folder)
        #expect(try await session.assets(matching: AssetQuery(scope: .smartFolder(folder.id!))).map(\.fileName) == ["one.png"])

        try await session.deleteSmartFolder(folder.id!)
        #expect(try await session.assets(matching: AssetQuery(scope: .smartFolder(folder.id!))).isEmpty)
        await #expect(throws: RefbinError.self) {
            _ = try await session.saveSmartFolder(SmartFolder(name: " ", filter: AssetFilter()))
        }
    }
}
