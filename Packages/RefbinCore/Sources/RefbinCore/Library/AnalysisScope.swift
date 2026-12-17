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

/// Text recognition: off, or Vision's fast or accurate recogniser.
public enum OCRMode: String, Sendable, Codable, CaseIterable {
    case off, fast, accurate
}

/// The kinds of analysis an image can have, as a bit mask (stored in `asset.analyzedParts`).
public struct AnalysisParts: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// OCR text.
    public static let text = AnalysisParts(rawValue: 1)
    /// The feature print behind similar-image search and visual duplicates.
    public static let similarity = AnalysisParts(rawValue: 2)
    /// Dominant colours (CIELAB).
    public static let colors = AnalysisParts(rawValue: 4)
    public static let all: AnalysisParts = [.text, .similarity, .colors]
}

/// What a library analyses. Turning a kind off keeps what was already found; turning it
/// back on analyses only the images that do not have it yet.
public struct AnalysisOptions: Sendable, Hashable {
    public var ocr: OCRMode
    public var similarity: Bool
    public var colors: Bool

    public init(ocr: OCRMode = .accurate, similarity: Bool = true, colors: Bool = true) {
        self.ocr = ocr
        self.similarity = similarity
        self.colors = colors
    }

    public var parts: AnalysisParts {
        var parts: AnalysisParts = []
        if ocr != .off { parts.insert(.text) }
        if similarity { parts.insert(.similarity) }
        if colors { parts.insert(.colors) }
        return parts
    }

    /// These options with only `parts` left on (what one image is still missing).
    public func limited(to parts: AnalysisParts) -> AnalysisOptions {
        AnalysisOptions(ocr: parts.contains(.text) ? ocr : .off,
                        similarity: similarity && parts.contains(.similarity),
                        colors: colors && parts.contains(.colors))
    }

    /// Compact form for the XPC boundary: the parts, plus 8 for fast OCR.
    public var wireValue: Int { parts.rawValue | (ocr == .fast ? 8 : 0) }

    public init(wireValue: Int) {
        let parts = AnalysisParts(rawValue: wireValue & 7)
        self.init(ocr: parts.contains(.text) ? (wireValue & 8 != 0 ? .fast : .accurate) : .off,
                  similarity: parts.contains(.similarity),
                  colors: parts.contains(.colors))
    }
}

/// A library's analysis policy, what it analyses, and the folders turned on under
/// `.selectedFolders`.
public struct AnalysisSettings: Sendable, Hashable {
    public var policy: AnalysisPolicy
    /// Turned-on folders, with their paths (`nil` for a managed library's virtual folders).
    public var folders: [FolderID: String?]
    public var options: AnalysisOptions

    public init(policy: AnalysisPolicy = .everything, folders: [FolderID: String?] = [:],
                options: AnalysisOptions = AnalysisOptions()) {
        self.policy = policy
        self.folders = folders
        self.options = options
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
    static let largeLibraryThreshold = 10_000
    private static let policyKey = "analysisPolicy"
    private static let ocrKey = "ocrMode"
    private static let partsKey = "analysisParts"

    static func createSchema(_ db: Database) throws {
        try db.create(table: "librarySetting") { t in
            t.primaryKey("key", .text)
            t.column("value", .text).notNull()
        }
        try db.create(table: "analysisFolder") { t in
            t.primaryKey("folderID", .integer).references("folder", onDelete: .cascade)
        }
    }

    /// v6: which kinds of analysis each image has, and images queued by "Analyze Now".
    static func addPartsAndQueue(_ db: Database) throws {
        try db.alter(table: "asset") { t in
            t.add(column: "analyzedParts", .integer).notNull().defaults(to: 0)
        }
        // Analysed (or failed) before kinds could be turned off: all three were run.
        try db.execute(sql: "UPDATE asset SET analyzedParts = 7 WHERE analysisState != 0")
        try db.create(table: "analysisQueue") { t in
            t.primaryKey("assetID", .integer).references("asset", onDelete: .cascade)
        }
        try db.execute(sql: "DROP TRIGGER IF EXISTS asset_analysis_reset")
        // New content (a different hash) invalidates OCR, colours and feature prints.
        try db.execute(sql: """
            CREATE TRIGGER asset_analysis_reset AFTER UPDATE OF sha256 ON asset
            WHEN OLD.sha256 IS NOT NEW.sha256 BEGIN
                UPDATE asset SET analysisState = 0, analyzedParts = 0 WHERE id = NEW.id;
                DELETE FROM assetOCR WHERE assetID = NEW.id;
                DELETE FROM assetColor WHERE assetID = NEW.id;
                DELETE FROM assetFeaturePrint WHERE assetID = NEW.id;
            END
            """)
    }

    /// SQL condition on `asset` rows: the image is analysed under the library's policy, or
    /// was queued by "Analyze Now".
    ///
    /// The subqueries are uncorrelated, so SQLite runs them once per statement: the policy,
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
            SELECT id FROM covered)
         OR asset.id IN (SELECT assetID FROM analysisQueue))
        """

    /// The kinds the library analyses, as a mask.
    private static let partsSQL =
        "COALESCE((SELECT CAST(value AS INTEGER) FROM librarySetting WHERE key = 'analysisParts'), 7)"

    /// SQL condition on `asset` rows: indexed, readable so far, and missing a kind of
    /// analysis the library has turned on. Nothing is pending with every kind off.
    static let missingPartsSQL = """
        asset.metadataState = 1 AND asset.deletedAt IS NULL AND asset.sha256 IS NOT NULL
        AND asset.analysisState != 2 AND (asset.analyzedParts & \(partsSQL)) != \(partsSQL)
        """

    /// Images the analysis pass will get to.
    static let pendingSQL = "\(missingPartsSQL) AND \(eligibleSQL)"

    static func options(_ db: Database) throws -> AnalysisOptions {
        let values = Dictionary(uniqueKeysWithValues: try Row.fetchAll(
            db, sql: "SELECT key, value FROM librarySetting WHERE key IN (?, ?)", arguments: [ocrKey, partsKey]
        ).map { ($0["key"] as String, $0["value"] as String) })
        let parts = values[partsKey].flatMap(Int.init).map(AnalysisParts.init(rawValue:)) ?? .all
        // The mode is remembered while OCR is off, for when it is turned back on.
        let mode = values[ocrKey].flatMap(OCRMode.init(rawValue:)).flatMap { $0 == .off ? nil : $0 } ?? .accurate
        return AnalysisOptions(ocr: parts.contains(.text) ? mode : .off,
                               similarity: parts.contains(.similarity),
                               colors: parts.contains(.colors))
    }

    static func setOptions(_ options: AnalysisOptions, _ db: Database) throws {
        try setValue(String(options.parts.rawValue), forKey: partsKey, db)
        if options.ocr != .off { try setValue(options.ocr.rawValue, forKey: ocrKey, db) }
    }

    private static func setValue(_ value: String, forKey key: String, _ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO librarySetting(key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """, arguments: [key, value])
    }

    /// `nil` until the first full scan decides it.
    static func policy(_ db: Database) throws -> AnalysisPolicy? {
        try String.fetchOne(db, sql: "SELECT value FROM librarySetting WHERE key = ?", arguments: [policyKey])
            .flatMap(AnalysisPolicy.init(rawValue:))
    }

    static func setPolicy(_ policy: AnalysisPolicy, _ db: Database) throws {
        try setValue(policy.rawValue, forKey: policyKey, db)
    }

    static func settings(_ db: Database) throws -> AnalysisSettings {
        let rows = try Row.fetchAll(db, sql: """
            SELECT f.id, f.relativePath FROM analysisFolder af JOIN folder f ON f.id = af.folderID
            """)
        var folders: [FolderID: String?] = [:]
        for row in rows {
            folders[row["id"]] = row["relativePath"] as String?
        }
        return AnalysisSettings(policy: try policy(db) ?? .everything, folders: folders, options: try options(db))
    }

    /// Picks the policy after the first full scan, once the library's size is known.
    ///
    /// A library on an external or network volume, or with more than ten thousand images,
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

    /// Turns kinds of analysis on or off. What was already found is kept; the analysis
    /// pass switches over at once and, for a kind turned back on, picks up the images that
    /// do not have it yet.
    public func setAnalysisOptions(_ options: AnalysisOptions) async throws {
        try await writer.write { db in try AnalysisScope.setOptions(options, db) }
        await indexer.restartAnalysis()
    }

    /// Analyses these images now, ahead of anything else and whatever the library's policy
    /// (even while background work is paused). Returns how many were queued.
    @discardableResult
    public func analyzeNow(_ ids: [AssetID]) async throws -> Int {
        let queued = try await writer.write { db -> Int in
            var count = 0
            for id in ids {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO analysisQueue(assetID)
                    SELECT id FROM asset WHERE id = ? AND \(AnalysisScope.missingPartsSQL)
                    """, arguments: [id])
                count += db.changesCount
            }
            return count
        }
        if queued > 0 { await indexer.requestAnalysis() }
        return queued
    }

    /// Analyses a folder and its subfolders now (see `analyzeNow(_:)`).
    @discardableResult
    public func analyzeNow(folder id: FolderID) async throws -> Int {
        let queued = try await writer.write { db -> Int in
            try db.execute(sql: """
                INSERT OR IGNORE INTO analysisQueue(assetID)
                SELECT id FROM asset WHERE \(AnalysisScope.missingPartsSQL) AND asset.folderID IN (
                    WITH RECURSIVE sub(id) AS (
                        SELECT ? UNION SELECT folder.id FROM folder JOIN sub ON folder.parentID = sub.id
                    )
                    SELECT id FROM sub)
                """, arguments: [id])
            return db.changesCount
        }
        if queued > 0 { await indexer.requestAnalysis() }
        return queued
    }

    /// Pauses or resumes background indexing and analysis. A paused library still notices
    /// files coming and going, and still runs "Analyze Now".
    public func setBackgroundWorkPaused(_ paused: Bool) async {
        await indexer.setPaused(paused)
    }

    /// The folder being browsed: its images are analysed first.
    public func setAnalysisFocus(folder id: FolderID?) async {
        await indexer.setFocus(id)
    }
}
