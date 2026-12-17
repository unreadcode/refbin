import Foundation
import GRDB

// MARK: - TagGroupService

extension LibrarySession: TagGroupService {
    public func observeTagCatalog() -> AsyncThrowingStream<TagCatalog, Error> {
        observe { db in try Self.tagCatalog(db) }
    }

    static func tagCatalog(_ db: Database) throws -> TagCatalog {
        let groups = try TagGroup.order(sql: "sortIndex, name COLLATE NOCASE").fetchAll(db)
        let rows = try Row.fetchAll(db, sql: """
            SELECT tag.*, (SELECT COUNT(*) FROM assetTag JOIN asset ON asset.id = assetTag.assetID
                           WHERE assetTag.tagID = tag.id AND asset.deletedAt IS NULL) AS usage
            FROM tag ORDER BY tag.name COLLATE NOCASE
            """)
        let tags = try rows.map { TagUsage(tag: try Tag(row: $0), count: $0["usage"]) }
        return TagCatalog(groups: groups, tags: tags)
    }

    public func createTagGroup(named name: String, color: String?) async throws -> TagGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RefbinError.invalidName(name) }
        return try await writer.write { db in
            let next = (try Int.fetchOne(db, sql: "SELECT MAX(sortIndex) FROM tagGroup") ?? -1) + 1
            var group = TagGroup(name: trimmed, color: color, sortIndex: next)
            try group.insert(db)
            return group
        }
    }

    public func renameTagGroup(_ id: Int64, to name: String, color: String?) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RefbinError.invalidName(name) }
        try await writer.write { db in
            try db.execute(sql: "UPDATE tagGroup SET name = ?, color = ? WHERE id = ?", arguments: [trimmed, color, id])
        }
    }

    public func deleteTagGroup(_ id: Int64) async throws {
        _ = try await writer.write { db in try TagGroup.deleteOne(db, key: id) } // tags: ON DELETE SET NULL
    }

    public func moveTags(_ tags: [TagID], toGroup group: Int64?) async throws {
        try await writer.write { db in
            for id in tags {
                try db.execute(sql: "UPDATE tag SET groupID = ? WHERE id = ?", arguments: [group, id])
            }
        }
    }

    public func renameTag(_ id: TagID, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RefbinError.invalidName(name) }
        let oldName = try await writer.read { db in try String.fetchOne(db, sql: "SELECT name FROM tag WHERE id = ?", arguments: [id]) }
        try await recordedWrite(.renameTag, detail: oldName.map { "\($0) → \(trimmed)" }, fields: [.tags],
                                ids: { db in try AssetID.fetchAll(db, sql: "SELECT assetID FROM assetTag WHERE tagID = ?", arguments: [id]) }) { db in
            // Renaming onto an existing name merges the two tags.
            if let existing = try Tag.filter(sql: "name = ? COLLATE NOCASE AND id <> ?", arguments: [trimmed, id]).fetchOne(db),
               let target = existing.id {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO assetTag(assetID, tagID) SELECT assetID, ? FROM assetTag WHERE tagID = ?
                    """, arguments: [target, id])
                _ = try Tag.deleteOne(db, key: id)
            } else {
                try db.execute(sql: "UPDATE tag SET name = ? WHERE id = ?", arguments: [trimmed, id])
            }
        }
    }

    public func deleteTag(_ id: TagID) async throws {
        let name = try await writer.read { db in try String.fetchOne(db, sql: "SELECT name FROM tag WHERE id = ?", arguments: [id]) }
        _ = try await recordedWrite(.deleteTag, detail: name, fields: [.tags],
                                    ids: { db in try AssetID.fetchAll(db, sql: "SELECT assetID FROM assetTag WHERE tagID = ?", arguments: [id]) }) { db in
            try Tag.deleteOne(db, key: id)
        }
    }
}

// MARK: - AnalysisService

extension LibrarySession: AnalysisService {
    public func observeAnalysis(for asset: AssetID) -> AsyncThrowingStream<AssetAnalysisInfo, Error> {
        observe { db in try Self.analysisInfo(db, asset: asset) }
    }

    static func analysisInfo(_ db: Database, asset id: AssetID) throws -> AssetAnalysisInfo {
        let state = try Int.fetchOne(db, sql: "SELECT analysisState FROM asset WHERE id = ?", arguments: [id])
            .flatMap(AnalysisState.init(rawValue:)) ?? .pending
        let text = try String.fetchOne(db, sql: "SELECT text FROM assetOCR WHERE assetID = ?", arguments: [id]) ?? ""
        let colors = try Row.fetchAll(db, sql: "SELECT l, a, b, ratio FROM assetColor WHERE assetID = ? ORDER BY rank", arguments: [id])
            .map { DominantColor(color: LabColor(l: $0["l"], a: $0["a"], b: $0["b"]), ratio: $0["ratio"]) }
        let hasPrint = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM assetFeaturePrint WHERE assetID = ?)", arguments: [id]) ?? false
        return AssetAnalysisInfo(state: state, ocrText: text, colors: colors, hasFeaturePrint: hasPrint)
    }

    /// Whether the image has a feature print to rank similar images against.
    public func hasFeaturePrint(_ id: AssetID) async throws -> Bool {
        try await writer.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM assetFeaturePrint WHERE assetID = ?)", arguments: [id]) ?? false
        }
    }

    /// Analyses these images again, now and whatever the library's policy.
    public func reanalyze(_ ids: [AssetID]) async throws {
        try await writer.write { db in
            for id in ids {
                try db.execute(sql: "UPDATE asset SET analysisState = 0, analyzedParts = 0 WHERE id = ?", arguments: [id])
                try db.execute(sql: "INSERT OR IGNORE INTO analysisQueue(assetID) VALUES (?)", arguments: [id])
            }
        }
        await indexer.requestAnalysis()
    }

    public func duplicateGroups(_ kind: DuplicateGroup.Kind) async throws -> [DuplicateGroup] {
        try await writer.read { db in
            switch kind {
            case .identical: try DuplicateFinder.identicalGroups(db)
            case .similar: try DuplicateFinder.similarGroups(db)
            }
        }
    }
}

// MARK: - SmartFolderService

extension LibrarySession: SmartFolderService {
    public func observeSmartFolders() -> AsyncThrowingStream<[SmartFolder], Error> {
        observe { db in try SmartFolder.order(sql: "sortIndex, name COLLATE NOCASE").fetchAll(db) }
    }

    public func saveSmartFolder(_ folder: SmartFolder) async throws -> SmartFolder {
        let trimmed = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RefbinError.invalidName(folder.name) }
        return try await writer.write { db in
            var saved = folder
            saved.name = trimmed
            if saved.id == nil {
                saved.sortIndex = (try Int.fetchOne(db, sql: "SELECT MAX(sortIndex) FROM smartFolder") ?? -1) + 1
                try saved.insert(db)
            } else {
                try saved.update(db)
            }
            return saved
        }
    }

    public func deleteSmartFolder(_ id: SmartFolderID) async throws {
        _ = try await writer.write { db in try SmartFolder.deleteOne(db, key: id) }
    }
}
