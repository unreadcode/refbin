import Foundation
import Testing
@testable import RefbinCore

/// Behaviour that only shows with big or external libraries: write storms while indexing,
/// and a library folder on a drive that is unplugged and plugged back in.
@Suite(.serialized) struct LargeLibraryTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"),
            analyzer: ColorOnlyAnalyzer())
    }

    private func indexed(_ count: Int) async throws -> [Asset] {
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

    /// A slow consumer gets the latest value, not a queue of every intermediate one
    /// (each a copy of the whole asset list: the 8 GB of a 150 000-image folder).
    @Test func observationCoalescesWriteBursts() async throws {
        let assets = try await indexed(4)
        defer { Task { [session] in await session.stop() } }
        let ids = assets.compactMap(\.id)

        let writes = 60
        let stream = session.observeAssets(matching: AssetQuery())
        let consumer = Task {
            var received = 0
            for try await assets in stream {
                received += 1
                if assets.allSatisfy({ $0.note == "n\(writes)" }) { return received }
                try await Task.sleep(for: .milliseconds(100))  // a busy main thread
            }
            return received
        }
        for index in 1...writes {
            try await session.update(ids, with: AssetChange(note: "n\(index)"))
        }
        let received = try await consumer.value
        // Initial value + a handful of throttled refreshes, never one per write.
        #expect(received < writes / 3, "received \(received) values for \(writes) writes")
    }

    /// Unplugging the drive must not delete the records or mark files as unreadable;
    /// plugging it back in picks up where indexing left off.
    @Test func survivesTheLibraryDriveGoingAway() async throws {
        let before = try await indexed(6)
        defer { Task { [session] in await session.stop() } }
        let first = try #require(before.first?.id)
        try await session.setTags(["keep"], for: [first])

        // "Unplug": the folder disappears.
        let away = root.url.deletingLastPathComponent().appendingPathComponent("away-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: root.url, to: away)
        await session.rescan()
        try await Task.sleep(for: .milliseconds(800))  // FSEvents for the move, too
        let whileAway = try await session.assets(matching: AssetQuery())
        #expect(whileAway.count == before.count)
        #expect(whileAway.allSatisfy { $0.metadataState == .ready })

        // "Plug back in", with one more file added elsewhere meanwhile.
        try FileManager.default.copyItem(
            at: away.appendingPathComponent("album0/0.png"), to: away.appendingPathComponent("album0/new.png"))
        try FileManager.default.moveItem(at: away, to: root.url)
        #expect(await eventually(timeout: .seconds(15)) {
            (try? await session.assets(matching: AssetQuery()).count) == before.count + 1
        })
        let after = try await session.assets(matching: AssetQuery())
        #expect(Set(before.compactMap(\.id)).isSubset(of: Set(after.compactMap(\.id))))
        #expect(try await session.tagNames(for: [first])[first] == ["keep"])
    }

    /// A folder the app may not read lists as empty; that must not count as its files being
    /// deleted, neither for one subfolder nor for the whole library (a removable volume the
    /// app has no permission for).
    @Test func keepsWhatItCannotRead() async throws {
        let before = try await indexed(6)
        defer { Task { [session] in await session.stop() } }
        let fm = FileManager.default
        let album0 = root.url.appendingPathComponent("album0")
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: album0.path) }
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.url.path) }
        let tagged = try #require(before.first { $0.relativePath.hasPrefix("album0/") }?.id)
        try await session.setTags(["keep"], for: [tagged])
        let folders = try await session.folderTree().count

        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: album0.path)
        _ = try root.writePNG("album1/new.png")
        await session.rescan()
        #expect(await eventually { (try? await session.assets(matching: AssetQuery()).count) == 7 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await session.assets(matching: AssetQuery()).count == 7)
        #expect(try await session.folderTree().count == folders)

        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: root.url.path)
        await session.rescan()
        try await Task.sleep(for: .milliseconds(800))
        #expect(try await session.assets(matching: AssetQuery()).count == 7)

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.url.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: album0.path)
        await session.rescan()
        try await Task.sleep(for: .milliseconds(800))
        let after = try await session.assets(matching: AssetQuery())
        #expect(after.count == 7)
        #expect(Set(before.compactMap(\.id)).isSubset(of: Set(after.compactMap(\.id))))
        #expect(try await session.tagNames(for: [tagged])[tagged] == ["keep"])
    }

    /// The basic index: no analysis and no pre-rendered thumbnails until a folder is turned on.
    @Test func analysesOnlyTurnedOnFolders() async throws {
        try await session.writer.write { db in try AnalysisScope.setPolicy(.selectedFolders, db) }
        let assets = try await indexed(6)  // album0/0,2,4 and album1/1,3,5
        defer { Task { [session] in await session.stop() } }
        let thumbs = store.url.appendingPathComponent("thumbs")
        #expect((FileManager.default.enumerator(atPath: thumbs.path)?.allObjects ?? []).isEmpty)

        try await Task.sleep(for: .milliseconds(500))
        #expect(try await session.assets(matching: AssetQuery()).allSatisfy { $0.analysisState == .pending })
        #expect(try await session.writer.read { db in try AssetRepository.summary(db) }.pendingAnalysisCount == 0)

        // A subfolder is covered by its parent's switch.
        _ = try root.writePNG("album0/deep/nested.png")
        await session.rescan()
        #expect(await eventually { (try? await session.assets(matching: AssetQuery()).count) == 7 })
        let all = try await session.assets(matching: AssetQuery())
        let album0 = try #require(try await session.folderTree().first { $0.folder.name == "album0" }?.id)
        try await session.setAnalysis(true, forFolder: album0)
        let inAlbum0 = Set(all.filter { $0.relativePath.hasPrefix("album0/") }.compactMap(\.id))
        #expect(inAlbum0.count == 4)
        #expect(await eventually {
            let now = (try? await session.assets(matching: AssetQuery())) ?? []
            return now.filter { inAlbum0.contains($0.id!) }.allSatisfy { $0.analysisState == .ready }
        })
        let settings = try await session.analysisSettings()
        #expect(settings.policy == .selectedFolders && settings.folders.keys.contains(album0))
        let others = try await session.assets(matching: AssetQuery()).filter { !inAlbum0.contains($0.id!) }
        #expect(others.count == 3 && others.allSatisfy { $0.analysisState == .pending })
        _ = assets

        try await session.setAnalysisPolicy(.everything)
        #expect(await eventually {
            ((try? await session.assets(matching: AssetQuery())) ?? []).allSatisfy { $0.analysisState == .ready }
        })
    }

    /// Big or external libraries start with the basic index; mostly-analysed ones keep going.
    @Test func picksTheBasicIndexForLargeLibraries() async throws {
        _ = try await indexed(4)
        defer { Task { [session] in await session.stop() } }
        let rootURL = root.url
        let decide: @Sendable (Int) async throws -> AnalysisPolicy? = { [session] threshold in
            try await session.writer.write { db in
                try db.execute(sql: "DELETE FROM librarySetting")
                try AnalysisScope.decideIfNeeded(db, rootURL: rootURL, threshold: threshold)
                return try AnalysisScope.policy(db)
            }
        }
        try await session.writer.write { db in try db.execute(sql: "UPDATE asset SET analysisState = 0") }
        #expect(try await decide(10) == .everything)
        #expect(try await decide(4) == .selectedFolders)
        try await session.writer.write { db in try db.execute(sql: "UPDATE asset SET analysisState = 1") }
        #expect(try await decide(4) == .everything)
        #expect(!AnalysisScope.isOnExternalVolume(rootURL))
    }

    /// Over its limit the thumbnail cache drops the least recently shown files first.
    @Test func thumbnailCacheStaysUnderItsLimit() async throws {
        let directory = store.url.appendingPathComponent("cache")
        var files: [URL] = []
        for index in 0..<20 {
            let shard = directory.appendingPathComponent(String(format: "%02x", index % 4))
            try FileManager.default.createDirectory(at: shard, withIntermediateDirectories: true)
            let file = shard.appendingPathComponent("thumb\(index)")
            try Data(count: 8192).write(to: file)
            // Older index = shown longer ago.
            var times = [timeval(tv_sec: 1_000_000 + index * 60, tv_usec: 0), timeval(tv_sec: 1_000_000 + index * 60, tv_usec: 0)]
            _ = utimes(file.path, &times)
            files.append(file)
        }
        // Thumbnail 0 was just shown again.
        ThumbnailDiskBudget.touch(files[0])

        let budget = ThumbnailDiskBudget(directory: directory)
        let full = await budget.currentUsage()
        #expect(full == 20 * 8192)
        budget.setLimit(100 * 1024)
        #expect(await eventually { await budget.currentUsage() <= 80 * 1024 })
        let kept = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(kept.count == 10)
        #expect(kept.contains(files[0]) && kept.contains(files[19]) && !kept.contains(files[1]))
        let afterEviction = await budget.currentUsage()
        #expect(afterEviction <= 80 * 1024)

        budget.removeAll()
        #expect(await budget.currentUsage() == 0)
    }
}
