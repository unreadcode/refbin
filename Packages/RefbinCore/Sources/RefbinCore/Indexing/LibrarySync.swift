import Foundation
import GRDB

/// Outcome of reconciling a scan with the database.
struct SyncChanges: Sendable, Equatable {
    var inserted = 0
    var updated = 0
    var moved = 0
    /// Files that vanished in an earlier scan and came back (same inode).
    var restored = 0
    var removed = 0
    var foldersInserted = 0
    var foldersRemoved = 0

    var isEmpty: Bool { self == SyncChanges() }
}

/// Reconciles the database with a `ScanResult`, restricted to the scanned subtree.
///
/// - New files are inserted with `metadataState = .pending`.
/// - Files whose size or mtime changed are reset to `.pending`.
/// - A vanished file and a new file with the same inode (or, for older records, identical
///   size + mtime) are a rename/move: the record (rating, tags, note, source) is kept.
/// - Records of files that vanished otherwise are deleted after their metadata is saved
///   as an `AssetTombstone`, so it comes back if the file reappears (see there).
enum LibrarySync {
    static func apply(_ scan: ScanResult, to db: Database, now: Date = Date()) throws -> SyncChanges {
        var changes = SyncChanges()

        // MARK: Folders

        var folderIDs: [String: FolderID] = [:]
        for folder in try Folder.filter(sql: "relativePath IS NOT NULL").fetchAll(db) {
            if let path = folder.relativePath, let id = folder.id { folderIDs[path] = id }
        }

        let scannedDirectories = Set(scan.directories)
        for path in scan.directories.sorted(by: { depth($0) < depth($1) }) where folderIDs[path] == nil {
            let parentPath = RefbinPaths.parent(of: path)
            var folder = Folder(
                parentID: parentPath.isEmpty ? nil : folderIDs[parentPath],
                name: (path as NSString).lastPathComponent,
                relativePath: path
            )
            try folder.insert(db)
            folderIDs[path] = folder.id
            changes.foldersInserted += 1
        }

        // MARK: Assets

        let existing = try assetsInScope(scan.scope, db)
        var existingByPath: [String: Asset] = [:]
        for asset in existing { existingByPath[asset.relativePath] = asset }
        let scannedByPath = Dictionary(scan.files.map { ($0.relativePath, $0) }, uniquingKeysWith: { a, _ in a })

        let vanished = existing.filter { scannedByPath[$0.relativePath] == nil && !scan.isUnreadable($0.relativePath) }
        let added = scan.files.filter { existingByPath[$0.relativePath] == nil }
        try AssetTombstone.purgeExpired(db, now: now)

        // 1. Same inode: a rename or move on this volume, whatever happened to the content.
        //    Inodes shared by several new paths (hard links) are left to the other rules.
        var vanishedByInode: [Int64: Asset] = [:]
        for asset in vanished {
            if let inode = asset.fileIdentifier { vanishedByInode[inode] = asset }
        }
        let addedInodeCounts = Dictionary(added.compactMap(\.fileIdentifier).map { ($0, 1) }, uniquingKeysWith: +)
        func uniqueInode(_ file: ScannedFile) -> Int64? {
            guard let inode = file.fileIdentifier, addedInodeCounts[inode] == 1 else { return nil }
            return inode
        }

        // 2. Same size and mtime (±1 ms, since SQLite stores dates with millisecond
        //    precision), for records without an inode yet. Ambiguous pairs are not matched
        //    rather than risk attaching metadata to the wrong file.
        let vanishedBySize = Dictionary(grouping: vanished, by: \.fileSize)
        let addedBySize = Dictionary(grouping: added, by: \.fileSize)
        func sameContent(_ asset: Asset, _ file: ScannedFile) -> Bool {
            abs(asset.fileModifiedAt.millisecondsSince1970 - file.modifiedAt.millisecondsSince1970) <= 1
        }
        var claimed = Set<AssetID>()
        func moveSource(for file: ScannedFile) -> Asset? {
            if let inode = uniqueInode(file), let asset = vanishedByInode[inode], let id = asset.id, !claimed.contains(id) {
                return asset
            }
            let candidates = (vanishedBySize[file.fileSize] ?? []).filter { asset in
                sameContent(asset, file) && !(asset.id.map(claimed.contains) ?? true)
                    // A record whose inode is known and differs is another file.
                    && (asset.fileIdentifier == nil || file.fileIdentifier == nil || asset.fileIdentifier == file.fileIdentifier)
            }
            guard candidates.count == 1, let candidate = candidates.first else { return nil }
            let rivals = (addedBySize[file.fileSize] ?? []).filter { sameContent(candidate, $0) }
            return rivals.count == 1 ? candidate : nil
        }

        for file in added {
            let folderID = file.parentPath.isEmpty ? nil : folderIDs[file.parentPath]
            if var asset = moveSource(for: file), let id = asset.id {
                claimed.insert(id)
                asset.relativePath = file.relativePath
                asset.fileName = file.fileName
                asset.fileExtension = file.format.fileExtension
                asset.kind = file.format.kind
                asset.folderID = folderID
                asset.fileIdentifier = file.fileIdentifier ?? asset.fileIdentifier
                if asset.fileSize != file.fileSize || !sameContent(asset, file) {
                    // Moved and edited: keep the metadata, re-read the content.
                    asset.fileSize = file.fileSize
                    asset.fileModifiedAt = file.modifiedAt
                    asset.width = nil
                    asset.height = nil
                    asset.sha256 = nil
                    asset.metadataState = .pending
                }
                try asset.update(db)
                changes.moved += 1
                continue
            }

            var asset = Asset(
                relativePath: file.relativePath,
                fileName: file.fileName,
                fileExtension: file.format.fileExtension,
                kind: file.format.kind,
                folderID: folderID,
                fileSize: file.fileSize,
                fileIdentifier: file.fileIdentifier,
                fileCreatedAt: file.createdAt,
                fileModifiedAt: file.modifiedAt,
                importedAt: now
            )
            // 3. A file that vanished in an earlier scan and is back (split FSEvents
            //    batches, or moved while Refbin was closed): same id, same metadata.
            if let inode = uniqueInode(file),
               let tombstone = try AssetTombstone.matching(fileIdentifier: inode, fileSize: file.fileSize, db),
               try !Asset.exists(db, key: tombstone.assetID) {
                asset.id = tombstone.assetID
                try asset.insert(db)
                try tombstone.restore(into: tombstone.assetID, sameFile: true, db)
                changes.restored += 1
            } else {
                try asset.insert(db)
                changes.inserted += 1
            }
        }

        // 4. Gone for now: a recent blank copy takes over the metadata, or it is remembered
        //    for `AssetTombstone.retention` in case the file turns up again.
        for asset in vanished where !(asset.id.map(claimed.contains) ?? false) {
            if try !AssetTombstone.handOver(asset, db, now: now) {
                try AssetTombstone.record(asset, db, now: now)
            }
            try asset.delete(db)
            changes.removed += 1
        }

        for file in scan.files {
            guard var asset = existingByPath[file.relativePath] else { continue }
            let folderID = file.parentPath.isEmpty ? nil : folderIDs[file.parentPath]
            let contentChanged = asset.fileSize != file.fileSize
                || abs(asset.fileModifiedAt.millisecondsSince1970 - file.modifiedAt.millisecondsSince1970) > 1
            let identifierChanged = file.fileIdentifier != nil && asset.fileIdentifier != file.fileIdentifier
            guard contentChanged || identifierChanged || asset.folderID != folderID else { continue }
            asset.fileIdentifier = file.fileIdentifier ?? asset.fileIdentifier
            if contentChanged {
                asset.fileSize = file.fileSize
                asset.fileModifiedAt = file.modifiedAt
                asset.width = nil
                asset.height = nil
                asset.sha256 = nil
                asset.metadataState = .pending
            }
            asset.folderID = folderID
            try asset.update(db)
            changes.updated += 1
        }

        // Remove folders that disappeared (after assets, so nothing points at them).
        for (path, id) in folderIDs where isInScope(path, scan.scope) && !scannedDirectories.contains(path)
            && !scan.isUnreadable(path) {
            if try Folder.deleteOne(db, key: id) {
                changes.foldersRemoved += 1
            }
        }

        return changes
    }

    private static func assetsInScope(_ scope: String, _ db: Database) throws -> [Asset] {
        if scope.isEmpty { return try Asset.fetchAll(db) }
        return try Asset.fetchAll(
            db,
            sql: "SELECT * FROM asset WHERE relativePath LIKE ? ESCAPE '\\'",
            arguments: [SearchIndex.escapeLike(scope) + "/%"]
        )
    }

    private static func isInScope(_ path: String, _ scope: String) -> Bool {
        scope.isEmpty || path == scope || path.hasPrefix(scope + "/")
    }

    private static func depth(_ path: String) -> Int {
        path.reduce(0) { $1 == "/" ? $0 + 1 : $0 }
    }
}
