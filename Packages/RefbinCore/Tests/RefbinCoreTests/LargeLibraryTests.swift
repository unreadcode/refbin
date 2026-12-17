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
}
