import CoreGraphics
import Darwin
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RefbinCore

/// Physical footprint of the test process, in MB (what Activity Monitor shows as Memory).
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

func measure<T>(_ label: String, _ work: () async throws -> T) async rethrows -> (T, Double) {
    let start = ContinuousClock.now
    let value = try await work()
    let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
    print(String(format: "⏱ %@: %.1f ms", label, elapsed))
    return (value, elapsed)
}

private func randomVector(_ generator: inout SystemRandomNumberGenerator, dimension: Int) -> [Float] {
    (0..<dimension).map { _ in Float.random(in: -1...1, using: &generator) }
}

/// Database-level scale checks with 20 000 synthetic assets (always run; ~seconds).
@Suite(.serialized) struct DatabaseScaleTests {
    static let assetCount = 20_000
    static let dimension = 768

    /// 20 000 assets in 200 folders, each with tags, ratings, notes, 4 colours and a feature print.
    /// Every 100th asset gets a near-duplicate partner (small perturbation of its vector).
    static func populate(_ db: Database) throws {
        var generator = SystemRandomNumberGenerator()
        var folders: [FolderID] = []
        for index in 0..<200 {
            var folder = Folder(parentID: nil, name: "Folder \(index)", relativePath: "Folder \(index)")
            try folder.insert(db)
            folders.append(folder.id!)
        }
        var tags: [TagID] = []
        for index in 0..<300 {
            var tag = Tag(name: "tag-\(index)")
            try tag.insert(db)
            tags.append(tag.id!)
        }
        var previous: [Float] = []
        for index in 0..<assetCount {
            let folder = index % 200
            var asset = Asset(
                relativePath: "Folder \(folder)/img_\(index).png", fileName: "img_\(index).png", fileExtension: "png",
                kind: .image, folderID: folders[folder], fileSize: Int64(10_000 + index), width: 1000 + index % 500, height: 800,
                sha256: index % 1000 == 0 ? "dup-\(index / 2000)" : "hash-\(index)",
                fileModifiedAt: Date(timeIntervalSince1970: 1_600_000_000 + Double(index)),
                rating: index % 6, note: index % 50 == 0 ? "moodboard reference \(index)" : "",
                sourceURL: index % 2 == 0 ? "https://example.com/\(index)" : nil,
                metadataState: .ready, analysisState: .ready)
            try asset.insert(db)
            let id = asset.id!
            try db.execute(sql: "INSERT OR IGNORE INTO assetTag(assetID, tagID) VALUES (?, ?), (?, ?)",
                           arguments: [id, tags[index % 300], id, tags[(index * 7) % 300]])
            for rank in 0..<4 {
                let color = LabColor(l: Double((index * 13 + rank * 29) % 100), a: Double((index * 7 + rank * 41) % 200 - 100),
                                     b: Double((index * 11 + rank * 17) % 200 - 100))
                try db.execute(sql: "INSERT INTO assetColor(assetID, rank, l, a, b, ratio, bucket) VALUES (?, ?, ?, ?, ?, ?, ?)",
                               arguments: [id, rank, color.l, color.a, color.b, 0.25, ColorBucket.id(for: color)])
            }
            var values = randomVector(&generator, dimension: dimension)
            if index % 100 == 1 {
                // Near-duplicate of the previous asset.
                values = zip(previous, randomVector(&generator, dimension: dimension)).map { $0 + 0.05 * $1 }
            }
            previous = values
            let vector = FeatureVector(revision: 2, values: values)
            try db.execute(sql: "INSERT INTO assetFeaturePrint(assetID, revision, data) VALUES (?, ?, ?)",
                           arguments: [id, vector.revision, vector.data])
        }
    }

    @Test func queriesStayFastAt20kAssets() async throws {
        let database = try LibraryDatabase.inMemory()
        let writer = database.writer
        let before = footprintMB()
        _ = try await measure("populate 20k") { try await writer.write { db in try Self.populate(db) } }

        func run(_ label: String, _ query: AssetQuery) async throws -> (Int, Double) {
            let (assets, ms) = try await measure(label) { try await writer.read { db in try AssetRepository.fetchAssets(db, query: query) } }
            return (assets.count, ms)
        }

        let (all, allMS) = try await run("all, newest first", AssetQuery())
        #expect(all == Self.assetCount)
        #expect(allMS < 1500)

        let (named, namedMS) = try await run("text: img_1234", AssetQuery(text: "img_1234"))
        #expect(named >= 1 && namedMS < 300)

        let (notes, notesMS) = try await run("text: moodboard", AssetQuery(text: "moodboard"))
        #expect(notes == Self.assetCount / 50 && notesMS < 300)

        let (short, shortMS) = try await run("text (2 chars, LIKE path): 12", AssetQuery(text: "12"))
        #expect(short > 0 && shortMS < 800)

        let folder = try await writer.read { db in try FolderID.fetchOne(db, sql: "SELECT id FROM folder WHERE name = 'Folder 7'") }!
        let (inFolder, folderMS) = try await run("folder scope", AssetQuery(scope: .folder(folder, includeSubfolders: true)))
        #expect(inFolder == Self.assetCount / 200 && folderMS < 300)

        let combined = AssetFilter(match: .all, conditions: [
            FilterCondition(field: .rating, op: .atLeast, number: 4),
            FilterCondition(field: .sourceURL, op: .isNotEmpty),
            FilterCondition(field: .tags, op: .includesAny, ids: Array(1...10)),
        ])
        let (filtered, filterMS) = try await run("rating ≥4 + source + tags", AssetQuery(filter: combined))
        #expect(filtered > 0 && filterMS < 500)

        let color = AssetFilter(conditions: [.color(LabColor(l: 50, a: 20, b: -30))])
        let (byColor, colorMS) = try await run("colour ΔE00 ≤ 15", AssetQuery(filter: color))
        #expect(byColor > 0 && colorMS < 1500)

        let (similar, similarMS) = try await run("similar to asset 1", AssetQuery(similarity: .asset(1)))
        #expect(similar.self > 0 && similarMS < 1500)

        let (identical, identicalMS) = try await measure("identical duplicate groups") {
            try await writer.read { db in try DuplicateFinder.identicalGroups(db) }
        }
        #expect(identical.count == 10 && identicalMS < 500)

        let (visual, visualMS) = try await measure("visual duplicate groups (20k × 768)") {
            try await writer.read { db in try DuplicateFinder.similarGroups(db) }
        }
        #expect(visual.count == Self.assetCount / 100)
        #expect(visualMS < 30_000)
        print(String(format: "📦 footprint growth with 20k assets in memory DB: %.0f MB", footprintMB() - before))
    }
}

/// File-based end-to-end scale run: 10 000 real PNGs plus a 3 000-item Eagle migration.
/// Slow (about a minute); run with `REFBIN_SCALE=1 swift test --filter FileScaleTests`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["REFBIN_SCALE"] != nil))
struct FileScaleTests {
    @Test func tenThousandFilesIndexAndQuery() async throws {
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        _ = try await measure("write 10 000 PNGs") {
            for index in 0..<10_000 {
                try root.writePNG("set \(index / 100)/img_\(index).png", width: 40 + index % 60, height: 40 + index % 37)
            }
        }
        let session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.open(at: store.url.appendingPathComponent("library.sqlite")),
            thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
        let baseline = footprintMB()
        let (_, indexMS) = try await measure("scan + metadata pass (hash, size, 256 px thumbnail)") {
            await session.start()
            _ = try await eventually(timeout: .seconds(600)) {
                let summary = try await session.writer.read { db in try AssetRepository.summary(db) }
                return summary.totalCount == 10_000 && summary.pendingIndexCount == 0
            }
        }
        await session.stop()
        print(String(format: "📈 %.0f files/s; footprint %.0f → %.0f MB", 10_000 / (indexMS / 1000), baseline, footprintMB()))
        let summary = try await session.writer.read { db in try AssetRepository.summary(db) }
        #expect(summary.totalCount == 10_000 && summary.pendingIndexCount == 0)

        let (all, allMS) = try await measure("query all") { try await session.assets(matching: AssetQuery()) }
        #expect(all.count == 10_000 && allMS < 1000)
        let (one, oneMS) = try await measure("search img_4321") { try await session.assets(matching: AssetQuery(text: "img_4321")) }
        #expect(one.map(\.fileName) == ["img_4321.png"] && oneMS < 200)
        let tree = try await session.folderTree()
        #expect(tree.count == 100)
    }

    @Test func threeThousandItemEagleMigration() async throws {
        let eagle = try TemporaryDirectory()
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        var folders: [[String: Any]] = []
        for index in 0..<30 {
            folders.append(["id": "F\(index)", "name": "Board \(index)",
                            "children": [["id": "F\(index)c", "name": "Picks", "children": []] as [String: Any]]])
        }
        let items = (0..<3_000).map { index in
            EagleFixture.Item(id: String(format: "K%05d", index), name: "ref \(index)", ext: "png",
                              tags: ["t\(index % 40)", "style \(index % 7)"],
                              folders: [index % 2 == 0 ? "F\(index % 30)" : "F\(index % 30)c"],
                              star: index % 6, annotation: index % 10 == 0 ? "note \(index)" : "",
                              url: "https://example.com/\(index)", isDeleted: index % 97 == 0)
        }
        let (fixture, _) = try await measure("build Eagle fixture (3 000 items)") {
            try EagleFixture(in: eagle.url, folders: folders,
                             tagGroups: [["id": "G", "name": "Styles", "tags": (0..<7).map { "style \($0)" }]], items: items)
        }
        let session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.open(at: store.url.appendingPathComponent("library.sqlite")),
            thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
        await session.start()
        defer { Task { [session] in await session.stop() } }
        let (result, ms) = try await measure("migrate 3 000 items") {
            try await session.importEagleLibrary(at: fixture.url, into: nil)
        }
        print(String(format: "📈 %.0f items/s", 3_000 / (ms / 1000)))
        #expect(result.importedCount == 3_000)
        #expect(result.trashedCount == (0..<3_000).filter { $0 % 97 == 0 }.count)
        #expect(result.tagCount == 47)
        let tagged = try await session.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assetTag") }
        #expect(tagged == 6_000)
        let rated = try await session.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE rating = 5") }
        #expect(rated == 500)
        #expect(try await session.folderTree().count == 30)
    }
}
