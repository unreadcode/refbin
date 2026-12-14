import Foundation
import GRDB
import Testing
@testable import RefbinCore

@Suite("Directory scanning and database reconciliation")
struct LibrarySyncTests {
    let directory: TemporaryDirectory
    let database: LibraryDatabase

    init() throws {
        directory = try TemporaryDirectory()
        database = try LibraryDatabase.inMemory()
    }

    @discardableResult
    private func sync(scope: String = "") throws -> SyncChanges {
        let scan = try DirectoryScanner.scan(root: directory.url, scope: scope)
        return try database.writer.write { db in try LibrarySync.apply(scan, to: db) }
    }

    private func paths() throws -> [String] {
        try database.writer.read { db in try Asset.order(Asset.Columns.relativePath).fetchAll(db).map(\.relativePath) }
    }

    @Test func indexesSupportedFilesAndMirrorsFolders() throws {
        try directory.writePNG("a.png")
        try directory.writePNG("UI/Buttons/b.png")
        try directory.write("UI/readme.txt", contents: "ignored")
        try directory.write(".hidden/c.png", contents: "ignored")

        let changes = try sync()
        #expect(changes.inserted == 2)
        #expect(changes.foldersInserted == 2)
        #expect(try paths() == ["UI/Buttons/b.png", "a.png"])

        let tree = try database.writer.read { db in try AssetRepository.folderTree(db) }
        #expect(tree.map(\.folder.name) == ["UI"])
        #expect(tree.first?.children?.map(\.folder.name) == ["Buttons"])
        #expect(tree.first?.children?.first?.assetCount == 1)
    }

    @Test func secondScanWithoutChangesIsANoOp() throws {
        try directory.writePNG("a.png")
        try sync()
        #expect(try sync().isEmpty)
    }

    @Test func renameKeepsRecordAndUserMetadata() throws {
        try directory.writePNG("old.png")
        try sync()
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET rating = 5, note = 'keep me'")
        }
        let before = try database.writer.read { db in try Asset.fetchOne(db)! }

        try directory.makeDirectory("moved")
        try FileManager.default.moveItem(
            at: directory.url.appendingPathComponent("old.png"),
            to: directory.url.appendingPathComponent("moved/new.png"))

        let changes = try sync()
        #expect(changes.moved == 1)
        #expect(changes.removed == 0)
        let after = try database.writer.read { db in try Asset.fetchOne(db)! }
        #expect(after.id == before.id)
        #expect(after.relativePath == "moved/new.png")
        #expect(after.rating == 5)
        #expect(after.note == "keep me")
        #expect(after.folderID != nil)
    }

    @Test func deletedFilesAndFoldersAreRemoved() throws {
        try directory.writePNG("keep.png")
        try directory.writePNG("gone/x.png")
        try sync()
        try FileManager.default.removeItem(at: directory.url.appendingPathComponent("gone"))

        let changes = try sync()
        #expect(changes.removed == 1)
        #expect(changes.foldersRemoved == 1)
        #expect(try paths() == ["keep.png"])
    }

    @Test func modifiedFileIsResetToPending() throws {
        try directory.writePNG("a.png", width: 10, height: 10)
        try sync()
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET metadataState = 1, sha256 = 'x'")
        }
        try directory.writePNG("a.png", width: 300, height: 300)
        let changes = try sync()
        #expect(changes.updated == 1)
        let asset = try database.writer.read { db in try Asset.fetchOne(db)! }
        #expect(asset.metadataState == .pending)
        #expect(asset.sha256 == nil)
    }

    @Test func scopedScanOnlyTouchesItsSubtree() throws {
        try directory.writePNG("outside.png")
        try directory.writePNG("inside/a.png")
        try sync()

        // A file outside the scope disappears, but a scoped scan must not notice.
        try FileManager.default.removeItem(at: directory.url.appendingPathComponent("outside.png"))
        try directory.writePNG("inside/b.png")
        let changes = try sync(scope: "inside")
        #expect(changes.inserted == 1)
        #expect(changes.removed == 0)
        #expect(try paths() == ["inside/a.png", "inside/b.png", "outside.png"])
    }
}

@Suite("Path helpers")
struct RefbinPathsTests {
    @Test func commonAncestor() {
        #expect(RefbinPaths.commonAncestor("a/b/c", "a/b/d") == "a/b")
        #expect(RefbinPaths.commonAncestor("a/b", "x/b") == "")
        #expect(RefbinPaths.commonAncestor("", "a") == "")
        #expect(RefbinPaths.commonAncestor("a/b", "a/b") == "a/b")
    }

    @Test func relativePath() {
        let root = URL(fileURLWithPath: "/tmp/lib")
        #expect(RefbinPaths.relativePath(of: URL(fileURLWithPath: "/tmp/lib/x/y.png"), in: root) == "x/y.png")
        #expect(RefbinPaths.relativePath(of: URL(fileURLWithPath: "/tmp/lib"), in: root) == "")
        #expect(RefbinPaths.relativePath(of: URL(fileURLWithPath: "/tmp/library/y.png"), in: root) == nil)
    }

    @Test func thumbnailSizeBuckets() {
        #expect(ThumbnailSize.fitting(pixels: 100) == .small)
        #expect(ThumbnailSize.fitting(pixels: 256) == .small)
        #expect(ThumbnailSize.fitting(pixels: 300) == .medium)
        #expect(ThumbnailSize.fitting(pixels: 5000) == .large)
    }
}

// MARK: - Keeping metadata across renames and moves

@Suite("File identity: renames, moves and copies keep metadata")
struct FileIdentityTests {
    let directory: TemporaryDirectory
    let database: LibraryDatabase

    init() throws {
        directory = try TemporaryDirectory()
        database = try LibraryDatabase.inMemory()
    }

    @discardableResult
    private func sync(scope: String = "", now: Date = Date()) throws -> SyncChanges {
        let scan = try DirectoryScanner.scan(root: directory.url, scope: scope)
        return try database.writer.write { db in try LibrarySync.apply(scan, to: db, now: now) }
    }

    private func asset(_ path: String) throws -> Asset? {
        try database.writer.read { db in try Asset.filter(Asset.Columns.relativePath == path).fetchOne(db) }
    }

    private func tagNames(_ id: AssetID) throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT t.name FROM assetTag at JOIN tag t ON t.id = at.tagID WHERE at.assetID = ? ORDER BY t.name", arguments: [id])
        }
    }

    private func annotate(_ path: String) throws -> AssetID {
        let id = try #require(try asset(path)?.id)
        try database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET rating = 4, note = 'keep', sourceURL = 'https://example.com/a' WHERE id = ?", arguments: [id])
            try db.execute(sql: "INSERT INTO tag (name) VALUES ('blue'), ('ref')")
            try db.execute(sql: "INSERT INTO assetTag (assetID, tagID) SELECT ?, id FROM tag", arguments: [id])
        }
        return id
    }

    private func move(_ from: String, _ to: String) throws {
        let target = directory.url.appendingPathComponent(to)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: directory.url.appendingPathComponent(from), to: target)
    }

    private func expectAnnotated(_ path: String, id: AssetID? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let found = try #require(try asset(path), sourceLocation: sourceLocation)
        if let id { #expect(found.id == id, sourceLocation: sourceLocation) }
        #expect(found.rating == 4 && found.note == "keep" && found.sourceURL == "https://example.com/a", sourceLocation: sourceLocation)
        #expect(try tagNames(found.id!) == ["blue", "ref"], sourceLocation: sourceLocation)
    }

    @Test func scannerRecordsInodes() throws {
        try directory.writePNG("a.png")
        try sync()
        let inode = try FileManager.default.attributesOfItem(atPath: directory.url.appendingPathComponent("a.png").path)[.systemFileNumber] as? Int
        #expect(try asset("a.png")?.fileIdentifier == inode.map(Int64.init))
    }

    @Test func renameAmongIdenticalCopiesFollowsTheInode() throws {
        // Three byte-identical files with the same mtime: size + mtime cannot tell them apart.
        try directory.writePNG("a.png")
        for name in ["b.png", "c.png"] {
            try FileManager.default.copyItem(at: directory.url.appendingPathComponent("a.png"), to: directory.url.appendingPathComponent(name))
        }
        try sync()
        let id = try annotate("b.png")

        try move("b.png", "renamed/b-final.png")
        try move("a.png", "renamed/a-final.png")
        let changes = try sync()
        #expect(changes.moved == 2 && changes.removed == 0 && changes.inserted == 0)
        try expectAnnotated("renamed/b-final.png", id: id)
        #expect(try asset("renamed/a-final.png")?.rating == 0)
    }

    @Test func moveSplitAcrossTwoScansKeepsIdAndMetadata() throws {
        try directory.writePNG("in/a.png")
        try directory.makeDirectory("out")
        try sync()
        let id = try annotate("in/a.png")
        let importedAt = try #require(try asset("in/a.png")).importedAt

        try move("in/a.png", "out/a.png")
        // FSEvents reported the source folder first…
        let first = try sync(scope: "in")
        #expect(first.removed == 1)
        #expect(try asset("in/a.png") == nil)
        // …and the destination in the next batch.
        let second = try sync(scope: "out", now: Date().addingTimeInterval(60))
        #expect(second.restored == 1 && second.inserted == 0)
        try expectAnnotated("out/a.png", id: id)
        #expect(try asset("out/a.png")?.importedAt == importedAt)
        #expect(try database.writer.read { db in try AssetTombstone.fetchCount(db) } == 0)
    }

    @Test func movedAndEditedKeepsMetadataButRereadsContent() throws {
        try directory.writePNG("a.png", width: 10, height: 10)
        try sync()
        let id = try annotate("a.png")
        try database.writer.write { db in try db.execute(sql: "UPDATE asset SET metadataState = 1, sha256 = 'old'") }
        try move("a.png", "b.png")
        // Rewrite in place (same inode), as an editor saving over the file would.
        let handle = try FileHandle(forWritingTo: directory.url.appendingPathComponent("b.png"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 64))
        try handle.close()

        #expect(try sync().moved == 1)
        try expectAnnotated("b.png", id: id)
        let moved = try #require(try asset("b.png"))
        #expect(moved.metadataState == .pending && moved.sha256 == nil)
    }

    @Test func deletedFilesAreForgottenAfterTheRetention() throws {
        try directory.writePNG("a.png")
        try sync()
        _ = try annotate("a.png")
        try FileManager.default.removeItem(at: directory.url.appendingPathComponent("a.png"))
        #expect(try sync().removed == 1)
        #expect(try database.writer.read { db in try AssetTombstone.fetchCount(db) } == 1)
        try sync(now: Date().addingTimeInterval(AssetTombstone.retention + 60))
        #expect(try database.writer.read { db in try AssetTombstone.fetchCount(db) } == 0)
    }
}

/// The SHA-256 paths run through a real session (scanner + metadata pass).
@Suite(.serialized) struct ContentIdentityTests {
    final class Library: @unchecked Sendable {
        let root: TemporaryDirectory
        let store: TemporaryDirectory
        let session: LibrarySession

        init() async throws {
            root = try TemporaryDirectory()
            store = try TemporaryDirectory()
            session = LibrarySession(
                descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
                database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
            await session.start()
        }

        func hashed(_ path: String) async throws -> Asset {
            let session = self.session
            await session.indexer.scanNow()
            var found: Asset?
            _ = try await eventually {
                found = try await session.assets(matching: AssetQuery()).first { $0.relativePath == path && $0.sha256 != nil }
                return found != nil
            }
            return try #require(found)
        }

        func annotate(_ id: AssetID) async throws {
            try await session.update([id], with: AssetChange(rating: 3, note: "from original", sourceURL: .some("https://example.com/src")))
            try await session.setTags(["kept"], for: [id])
        }

        func expectAnnotated(_ id: AssetID, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let session = self.session
            _ = try await eventually { try await session.asset(id: id)?.rating == 3 }
            let asset = try #require(try await session.asset(id: id), sourceLocation: sourceLocation)
            #expect(asset.rating == 3, sourceLocation: sourceLocation)
            #expect(asset.note == "from original" && asset.sourceURL == "https://example.com/src", sourceLocation: sourceLocation)
            #expect(try await session.tags(for: id).map(\.name) == ["kept"], sourceLocation: sourceLocation)
        }

        /// Writes a copy with a new inode and a new modification date (`cp` without `-p`).
        func plainCopy(_ from: String, _ to: String) throws {
            let data = try Data(contentsOf: root.url.appendingPathComponent(from))
            let target = root.url.appendingPathComponent(to)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: target.path)
        }
    }

    @Test func deleteThenCopyAppearsRestoresByHash() async throws {
        let library = try await Library()
        defer { Task { await library.session.stop() } }
        try library.root.writePNG("a.png", width: 40, height: 30)
        let original = try await library.hashed("a.png")
        try await library.annotate(original.id!)

        let backup = library.store.url.appendingPathComponent("a.png")
        try FileManager.default.moveItem(at: library.root.url.appendingPathComponent("a.png"), to: backup)
        await library.session.indexer.scanNow()
        try FileManager.default.createDirectory(at: library.root.url.appendingPathComponent("new"), withIntermediateDirectories: true)
        try Data(contentsOf: backup).write(to: library.root.url.appendingPathComponent("new/a copy.png"))

        let copy = try await library.hashed("new/a copy.png")
        #expect(copy.id != original.id)
        try await library.expectAnnotated(copy.id!)
    }

    @Test func copyThenDeleteOriginalHandsMetadataOver() async throws {
        let library = try await Library()
        defer { Task { await library.session.stop() } }
        try library.root.writePNG("a.png", width: 40, height: 30)
        let original = try await library.hashed("a.png")
        try await library.annotate(original.id!)

        try library.plainCopy("a.png", "elsewhere/a.png")
        let copy = try await library.hashed("elsewhere/a.png")
        #expect(try await library.session.asset(id: copy.id!)?.rating == 0) // both exist: nothing moves yet

        try FileManager.default.removeItem(at: library.root.url.appendingPathComponent("a.png"))
        await library.session.indexer.scanNow()
        try await library.expectAnnotated(copy.id!)
    }

    @Test func neverOverwritesMetadataTheNewFileAlreadyHas() async throws {
        let library = try await Library()
        defer { Task { await library.session.stop() } }
        try library.root.writePNG("a.png", width: 40, height: 30)
        let original = try await library.hashed("a.png")
        try await library.annotate(original.id!)

        try library.plainCopy("a.png", "b.png")
        let copy = try await library.hashed("b.png")
        try await library.session.update([copy.id!], with: AssetChange(rating: 1))
        try FileManager.default.removeItem(at: library.root.url.appendingPathComponent("a.png"))
        await library.session.indexer.scanNow()

        let after = try #require(try await library.session.asset(id: copy.id!))
        #expect(after.rating == 1 && after.note.isEmpty)
        #expect(try await library.session.tags(for: copy.id!).isEmpty)
    }

    @Test func trashStateStaysWithTheFileNotItsCopies() async throws {
        let library = try await Library()
        defer { Task { await library.session.stop() } }
        try library.root.writePNG("a.png", width: 40, height: 30)
        let original = try await library.hashed("a.png")
        try await library.annotate(original.id!)
        try await library.session.moveToTrash([original.id!])

        let outside = library.store.url.appendingPathComponent("a.png")
        try FileManager.default.moveItem(at: library.root.url.appendingPathComponent("a.png"), to: outside)
        await library.session.indexer.scanNow()
        try Data(contentsOf: outside).write(to: library.root.url.appendingPathComponent("again.png"))
        let copy = try await library.hashed("again.png")
        try await library.expectAnnotated(copy.id!)
        #expect(try await library.session.asset(id: copy.id!)?.deletedAt == nil)

        // Emptying the trash forgets what it removed.
        try await library.session.moveToTrash([copy.id!])
        _ = try await library.session.emptyTrash()
        #expect(try await library.session.database.writer.read { db in try AssetTombstone.fetchCount(db) } == 0)
    }
}
