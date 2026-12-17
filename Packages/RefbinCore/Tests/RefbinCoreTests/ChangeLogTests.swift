import Foundation
import Testing
@testable import RefbinCore

@Suite(.serialized) struct ChangeLogTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"))
    }

    /// Three indexed items, by file name.
    private func indexed() async throws -> [String: AssetID] {
        _ = try root.writePNG("a.png")
        _ = try root.writePNG("b.png")
        _ = try root.writePNG("c.png")
        await session.start()
        await session.rescan()
        #expect(await eventually { (try? await session.assets(matching: AssetQuery()).count) == 3 })
        let assets = try await session.assets(matching: AssetQuery())
        return Dictionary(uniqueKeysWithValues: assets.map { ($0.fileName, $0.id!) })
    }

    private func tags(_ id: AssetID) async throws -> [String] {
        try await session.tagNames(for: [id])[id] ?? []
    }

    @Test func recordsABatchEditAsOneUndoableChange() async throws {
        let ids = try await indexed()
        defer { Task { [session] in await session.stop() } }
        let a = ids["a.png"]!, b = ids["b.png"]!, c = ids["c.png"]!
        try await session.setTags(["keep"], for: [a])

        let source = ChangeSource(kind: .assistant, name: "Claude", session: "s1")
        try await ChangeContext.$source.withValue(source) {
            try await session.apply(BatchTagEdit(tags: ["wrong", "Keep"], rating: 2), to: [a, b, c])
        }
        let sets = try await session.changeSets()
        #expect(sets.count == 2)
        let batch = try #require(sets.first)
        #expect(batch.source == source && batch.action == .edit && batch.itemCount == 3)
        #expect(batch.fields == [.tags, .rating] && batch.undoneAt == nil)
        #expect(sets.last?.source == .user)

        let entries = try await session.changeEntries(of: batch.id)
        #expect(entries.count == 6)
        let aTags = try #require(entries.first { $0.assetID == a && $0.field == .tags })
        #expect(aTags.before == .tags(["keep"]) && aTags.after == .tags(["keep", "wrong"]))
        #expect(aTags.tagDifference.added == ["wrong"] && aTags.tagDifference.removed.isEmpty)

        // The user fixes c by hand afterwards: undo must leave c's tags alone.
        try await session.setTags(["mine"], for: [c])
        let result = try await session.undoChangeSet(batch.id)
        #expect(result.skipped == [c])
        #expect(result.restored == 5)
        let (tagsA, tagsB, tagsC) = (try await tags(a), try await tags(b), try await tags(c))
        #expect(tagsA == ["keep"] && tagsB.isEmpty && tagsC == ["mine"])
        let ratings = try await session.assets(matching: AssetQuery()).map(\.rating)
        #expect(ratings.allSatisfy { $0 == 0 })

        // The undo is a batch of its own, by the user, and undoing it redoes the edit.
        let undoneBatch = try await session.changeSet(id: batch.id)
        #expect(undoneBatch?.undoneAt != nil)
        await #expect(throws: ChangeLogError.self) { try await session.undoChangeSet(batch.id) }
        let undoID = try #require(result.changeSetID)
        let undo = try #require(try await session.changeSet(id: undoID))
        #expect(undo.action == .undo && undo.undoOf == batch.id && undo.source == .user)
        _ = try await session.undoChangeSet(undo.id)
        let redone = try await tags(a)
        #expect(redone == ["keep", "wrong"])
        let redoneBatch = try await session.changeSet(id: batch.id)
        #expect(redoneBatch?.undoneAt == nil)
    }

    @Test func nothingIsRecordedWhenNothingChanges() async throws {
        let ids = try await indexed()
        defer { Task { [session] in await session.stop() } }
        try await session.modifyTags(adding: [], removing: ["absent"], for: Array(ids.values))
        try await session.update(Array(ids.values), with: AssetChange(rating: 0))
        let sets = try await session.changeSets()
        #expect(sets.isEmpty)
    }

    @Test func undoesTrashRenameAndTagDeletion() async throws {
        let ids = try await indexed()
        defer { Task { [session] in await session.stop() } }
        let a = ids["a.png"]!, b = ids["b.png"]!

        try await session.moveToTrash([a, b])
        let trash = try #require(try await session.changeSets().first)
        #expect(trash.action == .trash && trash.fields == [.trashed] && trash.itemCount == 2)
        _ = try await session.undoChangeSet(trash.id)
        let (restoredA, restoredB) = (try await session.asset(id: a), try await session.asset(id: b))
        #expect(restoredA?.deletedAt == nil && restoredB?.deletedAt == nil)

        try await session.update([a], with: AssetChange(fileName: "renamed.png"))
        let rename = try #require(try await session.changeSets().first)
        #expect(rename.action == .rename && rename.fields == [.fileName])
        #expect(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("renamed.png").path))
        // Let the file watcher's scan of the rename settle first.
        await session.rescan()
        #expect(await eventually { (try? await session.asset(id: a))?.fileName == "renamed.png" })
        let undone = try await session.undoChangeSet(rename.id)
        #expect(undone.restored == 1)
        let renamedBack = try await session.asset(id: a)
        #expect(renamedBack?.fileName == "a.png")
        #expect(FileManager.default.fileExists(atPath: root.url.appendingPathComponent("a.png").path))

        try await session.setTags(["mood", "red"], for: [a, b])
        let allTags = try await session.allTags()
        let tagID = try #require(allTags.first { $0.name == "mood" }?.id)
        try await session.deleteTag(tagID)
        let deletion = try #require(try await session.changeSets().first)
        #expect(deletion.action == .deleteTag && deletion.detail == "mood" && deletion.itemCount == 2)
        _ = try await session.undoChangeSet(deletion.id)
        let (moodA, moodB) = (try await tags(a), try await tags(b))
        #expect(moodA == ["mood", "red"] && moodB == ["mood", "red"])
    }

    @Test func itemsDeletedForGoodAreSkipped() async throws {
        let ids = try await indexed()
        defer { Task { [session] in await session.stop() } }
        let a = ids["a.png"]!
        try await session.update([a], with: AssetChange(note: "x"))
        let edit = try #require(try await session.changeSets().first)
        try await session.moveToTrash([a])
        _ = try await session.emptyTrash()
        let result = try await session.undoChangeSet(edit.id)
        #expect(result.restored == 0 && result.skipped == [a])
        let kept = try await session.changeSet(id: edit.id)
        #expect(kept?.undoneAt == nil) // nothing was put back
    }

    @Test func prunesOldHistory() async throws {
        let ids = try await indexed()
        defer { Task { [session] in await session.stop() } }
        try await session.update(Array(ids.values), with: AssetChange(rating: 4))
        let before = try await session.changeSets()
        #expect(before.count == 1)
        await session.pruneChangeLog(now: Date().addingTimeInterval(ChangeLog.retention + 60))
        let after = try await session.changeSets()
        let entries = try await session.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM changeEntry") }
        #expect(after.isEmpty && entries == 0)
    }

    @Test func restAttributesChangesToTheCaller() {
        let mcp = HTTPRequest(method: "POST", path: "/api/item/update",
                              headers: ["user-agent": "refbin-mcp", "x-refbin-client": "Claude Desktop", "x-refbin-session": "abc"])
        #expect(RefbinRESTAPI.changeSource(of: mcp) == ChangeSource(kind: .assistant, name: "Claude Desktop", session: "abc"))
        let curl = HTTPRequest(method: "POST", path: "/api/item/update", headers: ["user-agent": "curl/8.7.1"])
        #expect(RefbinRESTAPI.changeSource(of: curl) == ChangeSource(kind: .api, name: "curl/8.7.1"))
    }
}
