import Foundation
import GRDB

/// A declarative description of which assets to show. The gallery, search bar,
/// future smart folders and the Phase 5 HTTP API all go through this type.
public struct AssetQuery: Sendable, Hashable {
    public enum Scope: Sendable, Hashable {
        case all
        case folder(FolderID, includeSubfolders: Bool)
        case untagged
        case trash
        case smartFolder(SmartFolderID)
    }

    /// "Find similar images": rank by feature print distance to an asset or an outside image.
    public enum Similarity: Sendable, Hashable {
        case asset(AssetID)
        case vector(FeatureVector)
    }

    public enum Sort: String, Sendable, Hashable, CaseIterable {
        case importedNewest
        case importedOldest
        case nameAscending
        case modifiedNewest
        case sizeLargest
        case ratingHighest

        public var localizedName: String {
            switch self {
            case .importedNewest: String(localized: "Date Added (Newest)", bundle: .module)
            case .importedOldest: String(localized: "Date Added (Oldest)", bundle: .module)
            case .nameAscending: String(localized: "Name", bundle: .module)
            case .modifiedNewest: String(localized: "Date Modified", bundle: .module)
            case .sizeLargest: String(localized: "File Size", bundle: .module)
            case .ratingHighest: String(localized: "Rating", bundle: .module)
            }
        }

        var orderSQL: String {
            switch self {
            case .importedNewest: "asset.importedAt DESC, asset.id DESC"
            case .importedOldest: "asset.importedAt ASC, asset.id ASC"
            case .nameAscending: "asset.fileName COLLATE NOCASE ASC, asset.id ASC"
            case .modifiedNewest: "asset.fileModifiedAt DESC, asset.id DESC"
            case .sizeLargest: "asset.fileSize DESC, asset.id DESC"
            case .ratingHighest: "asset.rating DESC, asset.importedAt DESC"
            }
        }
    }

    public var scope: Scope
    public var text: String
    public var sort: Sort
    public var limit: Int?
    /// Quick filter bar conditions, AND-ed with scope and text.
    public var filter: AssetFilter
    /// When set, results are ordered by visual similarity instead of `sort`.
    public var similarity: Similarity?

    public init(
        scope: Scope = .all,
        text: String = "",
        sort: Sort = .importedNewest,
        limit: Int? = nil,
        filter: AssetFilter = AssetFilter(),
        similarity: Similarity? = nil
    ) {
        self.scope = scope
        self.text = text
        self.sort = sort
        self.limit = limit
        self.filter = filter
        self.similarity = similarity
    }
}

/// Read-side SQL for assets and folders. All functions run inside a GRDB database access.
enum AssetRepository {
    static func fetchAssets(_ db: Database, query: AssetQuery) throws -> [Asset] {
        var clauses: [String] = []
        var arguments = StatementArguments()

        switch query.scope {
        case .all:
            clauses.append("asset.deletedAt IS NULL")
        case .trash:
            clauses.append("asset.deletedAt IS NOT NULL")
        case .untagged:
            clauses.append("asset.deletedAt IS NULL")
            clauses.append("NOT EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id)")
        case let .folder(folderID, includeSubfolders):
            clauses.append("asset.deletedAt IS NULL")
            if includeSubfolders {
                clauses.append("""
                    asset.folderID IN (
                        WITH RECURSIVE sub(id) AS (
                            SELECT ? UNION ALL
                            SELECT folder.id FROM folder JOIN sub ON folder.parentID = sub.id
                        ) SELECT id FROM sub)
                    """)
            } else {
                clauses.append("asset.folderID = ?")
            }
            _ = arguments.append(contentsOf: [folderID])
        case let .smartFolder(id):
            clauses.append("asset.deletedAt IS NULL")
            if let folder = try SmartFolder.fetchOne(db, key: id) {
                if let rules = try FilterCompiler.clause(for: folder.filter, db) {
                    clauses.append("(" + rules.sql + ")")
                    _ = arguments.append(contentsOf: rules.arguments)
                }
                if let search = SearchIndex.predicate(for: folder.searchText) {
                    clauses.append(search.sql)
                    _ = arguments.append(contentsOf: search.arguments)
                }
            } else {
                clauses.append("0") // deleted smart folder: empty
            }
        }

        if let search = SearchIndex.predicate(for: query.text) {
            clauses.append(search.sql)
            _ = arguments.append(contentsOf: search.arguments)
        }

        if let filter = try FilterCompiler.clause(for: query.filter, db) {
            clauses.append("(" + filter.sql + ")")
            _ = arguments.append(contentsOf: filter.arguments)
        }

        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")

        if let similarity = query.similarity {
            return try SimilaritySearch.rank(
                db, similarity: similarity, whereSQL: whereSQL, arguments: arguments,
                limit: query.limit ?? SimilaritySearch.defaultLimit)
        }

        var sql = "SELECT asset.* FROM asset" + whereSQL
        sql += " ORDER BY " + query.sort.orderSQL
        if let limit = query.limit {
            sql += " LIMIT \(max(0, limit))"
        }
        return try Asset.fetchAll(db, sql: sql, arguments: arguments)
    }

    static func folderTree(_ db: Database) throws -> [FolderNode] {
        let folders = try Folder.fetchAll(db)
        let rows = try Row.fetchAll(db, sql: """
            SELECT folderID, COUNT(*) AS n FROM asset
            WHERE deletedAt IS NULL AND folderID IS NOT NULL
            GROUP BY folderID
            """)
        var counts: [FolderID: Int] = [:]
        for row in rows {
            counts[row["folderID"]] = row["n"]
        }
        return FolderNode.buildTree(folders: folders, counts: counts)
    }

    static func summary(_ db: Database) throws -> LibrarySummary {
        let row = try Row.fetchOne(db, sql: """
            SELECT
                SUM(deletedAt IS NULL) AS total,
                SUM(deletedAt IS NOT NULL) AS trashed,
                SUM(deletedAt IS NULL AND NOT EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id)) AS untagged,
                SUM(metadataState = 0) AS pending,
                SUM(deletedAt IS NULL AND metadataState = 1 AND analysisState = 0 AND \(AnalysisScope.eligibleSQL)) AS analyzing
            FROM asset
            """)
        return LibrarySummary(
            totalCount: row?["total"] ?? 0,
            trashCount: row?["trashed"] ?? 0,
            untaggedCount: row?["untagged"] ?? 0,
            pendingIndexCount: row?["pending"] ?? 0,
            pendingAnalysisCount: row?["analyzing"] ?? 0
        )
    }
}

/// Counts for the sidebar's fixed sections.
public struct LibrarySummary: Sendable, Hashable {
    public var totalCount: Int
    public var trashCount: Int
    public var untaggedCount: Int
    public var pendingIndexCount: Int
    /// Assets still waiting for OCR / feature print / colour analysis.
    public var pendingAnalysisCount: Int

    public init(totalCount: Int = 0, trashCount: Int = 0, untaggedCount: Int = 0, pendingIndexCount: Int = 0, pendingAnalysisCount: Int = 0) {
        self.totalCount = totalCount
        self.trashCount = trashCount
        self.untaggedCount = untaggedCount
        self.pendingIndexCount = pendingIndexCount
        self.pendingAnalysisCount = pendingAnalysisCount
    }
}
