import Foundation
import GRDB

/// Owns the SQLite connection pool of one library and its schema migrations.
public final class LibraryDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// Opens (or creates) the on-disk database in WAL mode.
    public static func open(at url: URL) throws -> LibraryDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        let pool = try DatabasePool(path: url.path, configuration: config)
        return try LibraryDatabase(writer: pool)
    }

    /// In-memory database for tests and previews.
    public static func inMemory() throws -> LibraryDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try LibraryDatabase(writer: DatabaseQueue(configuration: config))
    }

    // MARK: - Schema

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        #if DEBUG
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration("v1") { db in
            try db.create(table: "folder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("parentID", .integer).references("folder", onDelete: .cascade).indexed()
                t.column("name", .text).notNull()
                t.column("relativePath", .text).unique()
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.column("isPinned", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "asset") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("relativePath", .text).notNull().unique()
                t.column("fileName", .text).notNull()
                t.column("fileExtension", .text).notNull().indexed()
                t.column("kind", .text).notNull()
                t.column("folderID", .integer).references("folder", onDelete: .setNull).indexed()
                t.column("fileSize", .integer).notNull()
                t.column("width", .integer)
                t.column("height", .integer)
                t.column("sha256", .text).indexed()
                t.column("fileCreatedAt", .datetime)
                t.column("fileModifiedAt", .datetime).notNull()
                t.column("importedAt", .datetime).notNull().indexed()
                t.column("rating", .integer).notNull().defaults(to: 0)
                t.column("note", .text).notNull().defaults(to: "")
                t.column("sourceURL", .text)
                t.column("deletedAt", .datetime).indexed()
                t.column("metadataState", .integer).notNull().defaults(to: 0).indexed()
            }

            try db.create(table: "tagGroup") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("color", .text)
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "tag") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique().collate(.nocase)
                t.column("groupID", .integer).references("tagGroup", onDelete: .setNull).indexed()
                t.column("isPinned", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "assetTag") { t in
                t.column("assetID", .integer).notNull().references("asset", onDelete: .cascade)
                t.column("tagID", .integer).notNull().references("tag", onDelete: .cascade).indexed()
                t.primaryKey(["assetID", "tagID"])
            }

            // Phase 3 tables, created now so later phases only add data.
            try db.create(table: "assetOCR") { t in
                t.primaryKey("assetID", .integer).references("asset", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("recognizedAt", .datetime).notNull()
            }

            try db.create(table: "assetColor") { t in
                t.column("assetID", .integer).notNull().references("asset", onDelete: .cascade)
                t.column("rank", .integer).notNull()
                t.column("l", .double).notNull()
                t.column("a", .double).notNull()
                t.column("b", .double).notNull()
                t.column("ratio", .double).notNull()
                /// Lab bucket id for the coarse pre-filter; exact Delta-E runs in memory.
                t.column("bucket", .integer).notNull().indexed()
                t.primaryKey(["assetID", "rank"])
            }

            try db.create(table: "assetFeaturePrint") { t in
                t.primaryKey("assetID", .integer).references("asset", onDelete: .cascade)
                t.column("revision", .integer).notNull()
                t.column("data", .blob).notNull()
            }

            try SearchIndex.createSchema(db)
        }

        migrator.registerMigration("v2-analysis-smartFolders") { db in
            try db.alter(table: "asset") { t in
                t.add(column: "analysisState", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "asset_on_analysisState", on: "asset", columns: ["analysisState"])

            try db.create(table: "smartFolder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("filter", .text).notNull()
                t.column("searchText", .text).notNull().defaults(to: "")
                t.column("sortIndex", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }

            // New content (a different hash) invalidates OCR, colours and feature prints.
            try db.execute(sql: """
                CREATE TRIGGER asset_analysis_reset AFTER UPDATE OF sha256 ON asset
                WHEN OLD.sha256 IS NOT NEW.sha256 BEGIN
                    UPDATE asset SET analysisState = 0 WHERE id = NEW.id;
                    DELETE FROM assetOCR WHERE assetID = NEW.id;
                    DELETE FROM assetColor WHERE assetID = NEW.id;
                    DELETE FROM assetFeaturePrint WHERE assetID = NEW.id;
                END
                """)
        }

        migrator.registerMigration("v3-file-identity") { db in
            try db.alter(table: "asset") { t in
                t.add(column: "fileIdentifier", .integer)
            }
            try db.create(index: "asset_on_fileIdentifier", on: "asset", columns: ["fileIdentifier"])
            try AssetTombstone.createSchema(db)
        }

        migrator.registerMigration("v4-change-log") { db in
            try ChangeLog.createSchema(db)
        }

        migrator.registerMigration("v5-analysis-scope") { db in
            try AnalysisScope.createSchema(db)
        }

        migrator.registerMigration("v6-analysis-parts") { db in
            try AnalysisScope.addPartsAndQueue(db)
        }

        return migrator
    }
}
