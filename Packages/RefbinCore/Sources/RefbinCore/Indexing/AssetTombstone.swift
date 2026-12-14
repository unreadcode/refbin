import Foundation
import GRDB

/// What Refbin remembers about a file that disappeared from the library folder.
///
/// A file that vanishes without a matching new file in the same scan may still be on its
/// way somewhere else in the library: FSEvents can report the two halves of a move in
/// separate batches, the app may have been closed during the move, or a tool may have
/// copied the file and deleted the original (new inode, new mtime). The record keeps the
/// user's metadata for `retention`, so the file can be recognised when it shows up again:
/// by inode in `LibrarySync`, or by SHA-256 once the metadata pass has hashed it.
struct AssetTombstone: Codable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "assetTombstone"
    static let retention: TimeInterval = 7 * 24 * 3600
    /// A copy made this recently, still without metadata of its own, inherits the metadata of
    /// an original that is then deleted.
    static let recentCopyWindow: TimeInterval = 24 * 3600

    var id: Int64?
    var assetID: AssetID
    var relativePath: String
    var fileSize: Int64
    var fileModifiedAt: Date
    var fileIdentifier: Int64?
    var sha256: String?
    var importedAt: Date
    var rating: Int
    var note: String
    var sourceURL: String?
    var deletedAt: Date?
    /// JSON array of tag ids.
    var tagIDs: String
    var removedAt: Date

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }

    static func createSchema(_ db: Database) throws {
        try db.create(table: databaseTableName) { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("assetID", .integer).notNull()
            t.column("relativePath", .text).notNull()
            t.column("fileSize", .integer).notNull()
            t.column("fileModifiedAt", .datetime).notNull()
            t.column("fileIdentifier", .integer).indexed()
            t.column("sha256", .text).indexed()
            t.column("importedAt", .datetime).notNull()
            t.column("rating", .integer).notNull()
            t.column("note", .text).notNull()
            t.column("sourceURL", .text)
            t.column("deletedAt", .datetime)
            t.column("tagIDs", .text).notNull()
            t.column("removedAt", .datetime).notNull().indexed()
        }
    }

    var tags: [TagID] {
        (try? JSONDecoder().decode([TagID].self, from: Data(tagIDs.utf8))) ?? []
    }

    /// The user's metadata of `asset`, not yet stored.
    static func snapshot(_ asset: Asset, _ db: Database, now: Date) throws -> AssetTombstone? {
        guard let id = asset.id else { return nil }
        let tags = try TagID.fetchAll(db, sql: "SELECT tagID FROM assetTag WHERE assetID = ? ORDER BY tagID", arguments: [id])
        let tagJSON = String(decoding: (try? JSONEncoder().encode(tags)) ?? Data("[]".utf8), as: UTF8.self)
        return AssetTombstone(
            assetID: id, relativePath: asset.relativePath, fileSize: asset.fileSize, fileModifiedAt: asset.fileModifiedAt,
            fileIdentifier: asset.fileIdentifier, sha256: asset.sha256, importedAt: asset.importedAt,
            rating: asset.rating, note: asset.note, sourceURL: asset.sourceURL, deletedAt: asset.deletedAt,
            tagIDs: tagJSON, removedAt: now)
    }

    /// Remembers `asset` before its row is deleted.
    static func record(_ asset: Asset, _ db: Database, now: Date) throws {
        guard var tombstone = try snapshot(asset, db, now: now) else { return }
        try tombstone.insert(db)
    }

    static func purgeExpired(_ db: Database, now: Date) throws {
        try db.execute(sql: "DELETE FROM assetTombstone WHERE removedAt < ?", arguments: [now.addingTimeInterval(-retention)])
    }

    /// The most recent record of a file with this inode and size.
    static func matching(fileIdentifier: Int64, fileSize: Int64, _ db: Database) throws -> AssetTombstone? {
        try AssetTombstone
            .filter(sql: "fileIdentifier = ? AND fileSize = ?", arguments: [fileIdentifier, fileSize])
            .order(sql: "removedAt DESC, id DESC")
            .fetchOne(db)
    }

    static func matching(sha256: String, fileSize: Int64, _ db: Database) throws -> AssetTombstone? {
        try AssetTombstone
            .filter(sql: "sha256 = ? AND fileSize = ?", arguments: [sha256, fileSize])
            .order(sql: "removedAt DESC, id DESC")
            .fetchOne(db)
    }

    /// Copies the user's metadata onto `assetID` and forgets the record. The Refbin-trash
    /// state only travels with the file itself (same inode), never to a copy.
    func restore(into assetID: AssetID, sameFile: Bool, _ db: Database) throws {
        try db.execute(
            sql: "UPDATE asset SET importedAt = ?, rating = ?, note = ?, sourceURL = ? WHERE id = ?",
            arguments: [importedAt, rating, note, sourceURL, assetID])
        if sameFile {
            try db.execute(sql: "UPDATE asset SET deletedAt = ? WHERE id = ?", arguments: [deletedAt, assetID])
        }
        for tag in tags {
            try db.execute(
                sql: "INSERT OR IGNORE INTO assetTag (assetID, tagID) SELECT ?, id FROM tag WHERE id = ?",
                arguments: [assetID, tag])
        }
        if let id { _ = try AssetTombstone.deleteOne(db, key: id) }
    }

    /// True if the asset carries no metadata of its own (a fresh file).
    static func isBlank(_ assetID: AssetID, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT rating = 0 AND note = '' AND sourceURL IS NULL
                AND NOT EXISTS (SELECT 1 FROM assetTag WHERE assetID = asset.id)
            FROM asset WHERE id = ?
            """, arguments: [assetID]) ?? false
    }

    /// After the metadata pass hashed new files: give each blank one the metadata of a
    /// vanished file with the same content. Returns the number of files restored.
    @discardableResult
    static func restoreByContent(_ assetIDs: [AssetID], _ db: Database) throws -> Int {
        guard try AssetTombstone.fetchCount(db) > 0 else { return 0 }
        var restored = 0
        for id in assetIDs {
            guard let row = try Row.fetchOne(db, sql: "SELECT sha256, fileSize FROM asset WHERE id = ?", arguments: [id]),
                  let hash: String = row["sha256"],
                  let tombstone = try matching(sha256: hash, fileSize: row["fileSize"], db),
                  try isBlank(id, db)
            else { continue }
            try tombstone.restore(into: id, sameFile: false, db)
            restored += 1
        }
        return restored
    }

    /// When `asset` vanishes: a recently added, still blank copy with the same content takes
    /// over its metadata (copy, then delete the original). Returns true if one did.
    static func handOver(_ asset: Asset, _ db: Database, now: Date) throws -> Bool {
        guard let id = asset.id, let hash = asset.sha256 else { return false }
        let candidates = try AssetID.fetchAll(db, sql: """
            SELECT id FROM asset
            WHERE sha256 = ? AND fileSize = ? AND id != ? AND importedAt >= ?
            ORDER BY importedAt DESC, id DESC
            """, arguments: [hash, asset.fileSize, id, now.addingTimeInterval(-recentCopyWindow)])
        guard let target = try candidates.first(where: { try isBlank($0, db) }),
              let snapshot = try snapshot(asset, db, now: now) else { return false }
        try snapshot.restore(into: target, sameFile: false, db)
        return true
    }
}
