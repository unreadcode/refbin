import Foundation
import GRDB

/// Which images get the heavy analysis: OCR, the similarity feature print (~3 KB each)
/// and dominant colours.
public enum AnalysisPolicy: String, Sendable, Codable, CaseIterable {
    /// Every image, as it is indexed.
    case everything
    /// Only images in folders the user turned on (and their subfolders). Everything else
    /// gets the basic index: name, size, dimensions, hash; thumbnails when shown.
    case selectedFolders
}

/// A library's analysis policy and the folders turned on under `.selectedFolders`.
public struct AnalysisSettings: Sendable, Hashable {
    public var policy: AnalysisPolicy
    /// Turned-on folders, with their paths (`nil` for a managed library's virtual folders).
    public var folders: [FolderID: String?]

    public init(policy: AnalysisPolicy = .everything, folders: [FolderID: String?] = [:]) {
        self.policy = policy
        self.folders = folders
    }

    public enum Coverage: Sendable, Hashable {
        /// The library analyses everything.
        case library
        /// The folder was turned on.
        case folder
        /// A folder containing it was turned on.
        case enclosingFolder
        case none
    }

    public func coverage(of folder: Folder) -> Coverage {
        if policy == .everything { return .library }
        if let id = folder.id, folders[id] != nil { return .folder }
        guard let path = folder.relativePath else { return .none }
        let enclosing = folders.values.contains { candidate in
            guard let candidate else { return false }
            return path.hasPrefix(candidate + "/")
        }
        return enclosing ? .enclosingFolder : .none
    }
}

enum AnalysisScope {
    /// Above this many images a new library starts with `.selectedFolders`.
    static let largeLibraryThreshold = 50_000
    private static let policyKey = "analysisPolicy"

    static func createSchema(_ db: Database) throws {
        try db.create(table: "librarySetting") { t in
            t.primaryKey("key", .text)
            t.column("value", .text).notNull()
        }
        try db.create(table: "analysisFolder") { t in
            t.primaryKey("folderID", .integer).references("folder", onDelete: .cascade)
        }
    }

    /// SQL condition on `asset` rows: the image is analysed under the library's policy.
    ///
    /// Both subqueries are uncorrelated, so SQLite runs them once per statement: the policy,
    /// and the turned-on folders with all their subfolders. Matching each row against each
    /// folder's path instead took 36 s on 150 000 images in 3 000 folders.
    static let eligibleSQL = """
        (COALESCE((SELECT value FROM librarySetting WHERE key = 'analysisPolicy'), 'everything') = 'everything'
         OR asset.folderID IN (
            WITH RECURSIVE covered(id) AS (
                SELECT folderID FROM analysisFolder
                UNION
                SELECT folder.id FROM folder JOIN covered ON folder.parentID = covered.id
            )
            SELECT id FROM covered))
        """

    /// `nil` until the first full scan decides it.
    static func policy(_ db: Database) throws -> AnalysisPolicy? {
        try String.fetchOne(db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [policyKey])
            .flatMap(AnalysisPolicy.init(rawValue:))
    }

    static func setPolicy(_ policy: AnalysisPolicy, _ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO librarySetting(key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """, arguments: [policyKey, policy.rawValue])
    }

    static func settings(_ db: Database) throws -> AnalysisSettings {
        let rows = try Row.fetchAll(db, sql: """
            SELECT f.id, f.relativePath FROM analysisFolder af JOIN folder f ON f.id = af.folderID
            """)
        var folders: [FolderID: String?] = [:]
        for row in rows {
            folders[row["id"]] = row["relativePath"] as String?
        }
        return AnalysisSettings(policy: try policy(db) ?? .everything, folders: folders)
    }

    /// Picks the policy after the first full scan, once the library's size is known.
    ///
    /// A library on an external or network volume, or with tens of thousands of images,
    /// starts with the basic index: analysing 200 000 images over USB would take hours and
    /// ~1 GB for feature prints alone. A library already mostly analysed keeps going.
    static func decideIfNeeded(_ db: Database, rootURL: URL, threshold: Int = largeLibraryThreshold) throws {
        guard try policy(db) == nil else { return }
        let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE deletedAt IS NULL") ?? 0
        let analyzed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE analysisState != 0") ?? 0
        let policy: AnalysisPolicy
        if total > 0, analyzed * 2 >= total {
            policy = .everything
        } else if total >= threshold || isOnExternalVolume(rootURL) {
            policy = .selectedFolders
        } else {
            policy = .everything
        }
        try setPolicy(policy, db)
    }

    /// External, removable or network volume.
    static func isOnExternalVolume(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsLocalKey])
        else { return false }
        return values.volumeIsInternal == false || values.volumeIsRemovable == true || values.volumeIsLocal == false
    }
}

// MARK: - Session API

extension LibrarySession {
    public func analysisSettings() async throws -> AnalysisSettings {
        try await writer.read { db in try AnalysisScope.settings(db) }
    }

    public func observeAnalysisSettings() -> AsyncThrowingStream<AnalysisSettings, Error> {
        observe { db in try AnalysisScope.settings(db) }
    }

    public func setAnalysisPolicy(_ policy: AnalysisPolicy) async throws {
        try await writer.write { db in try AnalysisScope.setPolicy(policy, db) }
        await indexer.requestAnalysis()
    }

    /// Turns analysis on or off for a folder and its subfolders (under `.selectedFolders`).
    public func setAnalysis(_ enabled: Bool, forFolder id: FolderID) async throws {
        try await writer.write { db in
            if enabled {
                try db.execute(sql: "INSERT OR IGNORE INTO analysisFolder(folderID) VALUES (?)", arguments: [id])
            } else {
                try db.execute(sql: "DELETE FROM analysisFolder WHERE folderID = ?", arguments: [id])
            }
        }
        if enabled { await indexer.requestAnalysis() }
    }
}
