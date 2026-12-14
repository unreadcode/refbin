import Foundation
import GRDB
import Testing
@testable import RefbinCore

@Suite("Library session end to end", .serialized)
struct LibrarySessionTests {
    let libraryRoot: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        libraryRoot = try TemporaryDirectory()
        store = try TemporaryDirectory()
        let descriptor = try LibraryRegistry.mountFolder(libraryRoot.url)
        session = LibrarySession(
            descriptor: descriptor,
            rootURL: libraryRoot.url,
            database: try LibraryDatabase.inMemory(),
            thumbnailDirectory: store.url.appendingPathComponent("thumbnails")
        )
    }

    @Test func scanFillsMetadataAndProducesThumbnails() async throws {
        try libraryRoot.writePNG("photos/wide.png", width: 1200, height: 600)
        await session.rescan()

        let ready = try await eventually {
            let assets = try await session.assets(matching: AssetQuery())
            return assets.count == 1 && assets[0].metadataState == .ready
        }
        #expect(ready)

        let asset = try #require(try await session.assets(matching: AssetQuery()).first)
        #expect(asset.width == 1200)
        #expect(asset.height == 600)
        #expect(asset.sha256?.count == 64)

        let thumbnail = try await session.thumbnails.thumbnail(for: asset, size: .small)
        #expect(max(thumbnail.width, thumbnail.height) == 256)
        #expect(session.thumbnails.cachedThumbnail(for: asset, size: .small) != nil)
    }

    @Test func importCopiesWithUniqueNamesAndIndexes() async throws {
        let outside = try TemporaryDirectory()
        let source = try outside.writePNG("shot.png")
        try outside.write("notes.txt", contents: "x")

        let first = try await session.importItems(at: [source, outside.url.appendingPathComponent("notes.txt")], into: nil)
        #expect(first.importedCount == 1)
        #expect(first.skipped.count == 1)
        _ = try await session.importItems(at: [source], into: nil)

        let names = try await session.assets(matching: AssetQuery(sort: .nameAscending)).map(\.fileName)
        #expect(names == ["shot 2.png", "shot.png"])
        // The source is left untouched.
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func createFolderMakesDirectoryAndRecord() async throws {
        let folder = try await session.createFolder(named: "Moodboard", parent: nil)
        #expect(folder.relativePath == "Moodboard")
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(
            atPath: libraryRoot.url.appendingPathComponent("Moodboard").path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)

        await #expect(throws: RefbinError.self) {
            _ = try await session.createFolder(named: "Moodboard", parent: nil)
        }
    }

    @Test func ratingNoteTagsAndTrash() async throws {
        try libraryRoot.writePNG("a.png")
        await session.rescan()
        let id = try #require(try await session.assets(matching: AssetQuery()).first?.id)

        try await session.update([id], with: AssetChange(rating: 9, note: "hello", sourceURL: .some("https://x.test")))
        let updated = try #require(try await session.asset(id: id))
        #expect(updated.rating == 5)
        #expect(updated.note == "hello")
        #expect(updated.sourceURL == "https://x.test")

        try await session.setTags(["Logo", "logo", " Brand "], for: [id])
        let tags = try await session.tags(for: id).map(\.name)
        #expect(tags.count == 2)
        #expect(try await session.assets(matching: AssetQuery(scope: .untagged)).isEmpty)

        try await session.moveToTrash([id])
        #expect(try await session.assets(matching: AssetQuery()).isEmpty)
        #expect(try await session.assets(matching: AssetQuery(scope: .trash)).count == 1)
        try await session.restoreFromTrash([id])
        #expect(try await session.assets(matching: AssetQuery()).count == 1)
    }

    @Test func renameMovesFileOnDiskAndKeepsRecord() async throws {
        try libraryRoot.writePNG("before.png")
        await session.rescan()
        let id = try #require(try await session.assets(matching: AssetQuery()).first?.id)

        try await session.update([id], with: AssetChange(fileName: "after.png"))
        await session.rescan()

        let asset = try #require(try await session.asset(id: id))
        #expect(asset.fileName == "after.png")
        #expect(FileManager.default.fileExists(atPath: libraryRoot.url.appendingPathComponent("after.png").path))
        #expect(try await session.assets(matching: AssetQuery()).count == 1)
    }

    @Test func fsEventsPickUpExternalChanges() async throws {
        await session.start()
        try libraryRoot.writePNG("Dropped/from-finder.png")
        let added = try await eventually {
            try await session.assets(matching: AssetQuery()).map(\.relativePath) == ["Dropped/from-finder.png"]
        }
        #expect(added)

        try FileManager.default.removeItem(at: libraryRoot.url.appendingPathComponent("Dropped"))
        let removed = try await eventually {
            let assets = try await session.assets(matching: AssetQuery())
            let folders = try await session.folderTree()
            return assets.isEmpty && folders.isEmpty
        }
        #expect(removed)
        await session.stop()
    }

    @Test func observationEmitsOnChange() async throws {
        var iterator = session.observeAssets(matching: AssetQuery()).makeAsyncIterator()
        #expect(try await iterator.next()?.isEmpty == true)
        try libraryRoot.writePNG("new.png")
        await session.rescan()
        var latest: [Asset] = []
        while latest.isEmpty, let next = try await iterator.next() {
            latest = next
        }
        #expect(latest.map(\.fileName) == ["new.png"])
    }
}

@Suite("Library registry")
struct LibraryRegistryTests {
    @Test func managedLibraryRoundTrips() throws {
        let parent = try TemporaryDirectory()
        let url = parent.url.appendingPathComponent("Inspiration.refbin")
        let created = try LibraryRegistry.createManagedLibrary(at: url)
        #expect(created.name == "Inspiration")
        #expect(created.mode == .managed)

        let reopened = try LibraryRegistry.openManagedLibrary(at: url)
        #expect(reopened.id == created.id)
        #expect(reopened.storeURL(applicationSupport: parent.url).path.hasSuffix("Inspiration.refbin/.refbin"))

        #expect(throws: RefbinError.self) {
            _ = try LibraryRegistry.openManagedLibrary(at: parent.url)
        }
    }

    @Test func registryPersists() throws {
        let dir = try TemporaryDirectory()
        let registry = LibraryRegistry(fileURL: dir.url.appendingPathComponent("libraries.json"))
        #expect(registry.load().libraries.isEmpty)
        let library = try LibraryRegistry.mountFolder(dir.url)
        try registry.save(LibraryRegistryState(libraries: [library], lastOpenedID: library.id))
        let loaded = registry.load()
        #expect(loaded.libraries == [library])
        #expect(loaded.lastOpenedID == library.id)
    }

    @Test func bookmarkFollowsMovedFolder() throws {
        let parent = try TemporaryDirectory()
        let original = try parent.makeDirectory("Refs")
        let descriptor = try LibraryRegistry.mountFolder(original)
        let moved = parent.url.appendingPathComponent("Refs Renamed")
        try FileManager.default.moveItem(at: original, to: moved)

        let resolved = try LibraryRegistry.resolveRoot(of: descriptor)
        #expect(RefbinPaths.canonicalPath(resolved.url) == RefbinPaths.canonicalPath(moved))
        #expect(resolved.updated?.rootPath != nil)
    }
}
