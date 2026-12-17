import Foundation
import GRDB
import os

// The change log: every edit to items (tags, rating, note, source, file name, trash) is
// recorded with its before and after values, in the same transaction as the edit, so a
// batch of changes made by anyone (the user, a plugin, an AI assistant over MCP, another
// app over the REST API) can be reviewed and undone later.

// MARK: - Public model

/// Who made a change.
public struct ChangeSource: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        /// The user, in Refbin's own interface.
        case user
        /// A Refbin plugin.
        case plugin
        /// An AI assistant connected through refbin-mcp.
        case assistant
        /// Another program using the Local REST API.
        case api
    }

    public var kind: Kind
    /// Plugin name, AI client name (from MCP `initialize`) or the caller's User-Agent.
    public var name: String?
    /// Groups the changes of one connection (one refbin-mcp process).
    public var session: String?

    public init(kind: Kind, name: String? = nil, session: String? = nil) {
        self.kind = kind
        self.name = name.map { String($0.prefix(80)) }
        self.session = session.map { String($0.prefix(80)) }
    }

    public static let user = ChangeSource(kind: .user)
}

/// What a recorded batch of changes did.
public enum ChangeAction: String, Sendable, Hashable, CaseIterable {
    /// Tags, rating, note or source URL of items.
    case edit
    case rename
    case trash
    case restore
    case renameTag
    case deleteTag
    case undo
}

/// A field of an item whose changes are recorded.
public enum ChangeField: String, Sendable, Hashable, CaseIterable, Comparable {
    case tags, rating, note, sourceURL, trashed, fileName

    public static func < (lhs: ChangeField, rhs: ChangeField) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// A decoded before or after value.
public enum ChangeValue: Sendable, Hashable {
    case tags([String])
    case rating(Int)
    /// Note, source URL or file name; `nil` is an empty source URL.
    case text(String?)
    case trashed(Bool)
}

/// One recorded batch of changes.
public struct ChangeSet: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var createdAt: Date
    public var source: ChangeSource
    public var action: ChangeAction
    /// A tag name, or “old → new” for a tag rename.
    public var detail: String?
    /// Number of items changed.
    public var itemCount: Int
    /// Fields that changed in at least one item.
    public var fields: [ChangeField]
    /// When this batch was undone, if it was.
    public var undoneAt: Date?
    /// The batch this one undid (for `.undo`).
    public var undoOf: Int64?
}

/// The change to one field of one item.
public struct ChangeEntry: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var assetID: AssetID
    public var field: ChangeField
    public var before: ChangeValue
    public var after: ChangeValue

    /// Tags added and removed, for a `.tags` entry.
    public var tagDifference: (added: [String], removed: [String]) {
        guard case let .tags(old) = before, case let .tags(new) = after else { return ([], []) }
        let oldKeys = Set(old.map { $0.lowercased() }), newKeys = Set(new.map { $0.lowercased() })
        return (new.filter { !oldKeys.contains($0.lowercased()) }, old.filter { !newKeys.contains($0.lowercased()) })
    }
}

/// What an undo did.
public struct UndoResult: Sendable, Hashable {
    /// Item fields put back.
    public var restored: Int
    /// Items left alone because they changed again since, or no longer exist.
    public var skipped: [AssetID]
    /// The batch recording the undo (itself undoable).
    public var changeSetID: Int64?
}

public enum ChangeLogError: LocalizedError, Sendable {
    case notFound
    case alreadyUndone

    public var errorDescription: String? {
        switch self {
        case .notFound: String(localized: "This change is no longer in the history.", bundle: .module)
        case .alreadyUndone: String(localized: "This change has already been undone.", bundle: .module)
        }
    }
}

// MARK: - Context

/// Task-local context of the edits being made: who makes them, and the batch they join.
public enum ChangeContext {
    /// Who the edits made in this task belong to. Defaults to the user.
    @TaskLocal public static var source: ChangeSource = .user
    @TaskLocal static var group: ChangeGroup?
}

/// Collects the edits of one operation (several writes) into one recorded batch.
final class ChangeGroup: Sendable {
    let action: ChangeAction
    let detail: String?
    let undoOf: Int64?
    private let state = OSAllocatedUnfairLock<Int64?>(initialState: nil)

    init(action: ChangeAction, detail: String?, undoOf: Int64?) {
        self.action = action
        self.detail = detail
        self.undoOf = undoOf
    }

    var changeSetID: Int64? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

// MARK: - Storage

enum ChangeLog {
    /// Batches older than this are removed when a library opens.
    static let retention: TimeInterval = 90 * 24 * 3600

    static func createSchema(_ db: Database) throws {
        try db.create(table: "changeSet") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("createdAt", .datetime).notNull().indexed()
            t.column("source", .text).notNull()
            t.column("sourceName", .text)
            t.column("sourceSession", .text)
            t.column("action", .text).notNull()
            t.column("detail", .text)
            t.column("itemCount", .integer).notNull().defaults(to: 0)
            t.column("fields", .text).notNull().defaults(to: "")
            t.column("undoneAt", .datetime)
            t.column("undoOf", .integer).references("changeSet", onDelete: .setNull)
        }
        // No foreign key on assetID: the history outlives items that are deleted for good.
        try db.create(table: "changeEntry") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("changeSetID", .integer).notNull().references("changeSet", onDelete: .cascade)
            t.column("assetID", .integer).notNull().indexed()
            t.column("field", .text).notNull()
            t.column("before", .text).notNull()
            t.column("after", .text).notNull()
            t.uniqueKey(["changeSetID", "assetID", "field"])
        }
    }

    // MARK: Snapshots

    /// Encoded current values: asset → field → value. Missing items are left out.
    static func snapshot(_ db: Database, ids: [AssetID], fields: Set<ChangeField>) throws -> [AssetID: [ChangeField: String]] {
        var result: [AssetID: [ChangeField: String]] = [:]
        guard !ids.isEmpty, !fields.isEmpty else { return result }
        let unique = Array(Set(ids))
        for start in stride(from: 0, to: unique.count, by: 500) {
            let chunk = Array(unique[start..<min(start + 500, unique.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try Row.fetchCursor(db, sql: """
                SELECT id, rating, note, sourceURL, deletedAt, fileName FROM asset WHERE id IN (\(marks))
                """, arguments: StatementArguments(chunk))
            while let row = try rows.next() {
                let id: AssetID = row["id"]
                var values: [ChangeField: String] = [:]
                for field in fields {
                    switch field {
                    case .tags: values[.tags] = encode(tags: [])
                    case .rating: values[.rating] = String(row["rating"] as Int)
                    case .note: values[.note] = encode(text: row["note"] as String)
                    case .sourceURL: values[.sourceURL] = encode(text: row["sourceURL"] as String?)
                    case .trashed: values[.trashed] = encode(text: row["deletedAt"] as String?)
                    case .fileName: values[.fileName] = encode(text: row["fileName"] as String)
                    }
                }
                result[id] = values
            }
            if fields.contains(.tags) {
                var names: [AssetID: [String]] = [:]
                let tagRows = try Row.fetchCursor(db, sql: """
                    SELECT assetTag.assetID AS assetID, tag.name AS name FROM assetTag JOIN tag ON tag.id = assetTag.tagID
                    WHERE assetTag.assetID IN (\(marks))
                    """, arguments: StatementArguments(chunk))
                while let row = try tagRows.next() {
                    names[row["assetID"], default: []].append(row["name"])
                }
                for (id, list) in names where result[id] != nil {
                    result[id]?[.tags] = encode(tags: list)
                }
            }
        }
        return result
    }

    /// Records the differences between two snapshots, joining the task's batch if there is one.
    static func record(
        _ db: Database, before: [AssetID: [ChangeField: String]], after: [AssetID: [ChangeField: String]],
        action: ChangeAction, detail: String?, source: ChangeSource, group: ChangeGroup?
    ) throws {
        var changes: [(AssetID, ChangeField, String, String)] = []
        for (id, old) in before {
            guard let new = after[id] else { continue }
            for (field, value) in old where new[field] != value {
                changes.append((id, field, value, new[field]!))
            }
        }
        guard !changes.isEmpty else { return }

        let setID: Int64
        if let existing = group?.changeSetID {
            setID = existing
        } else {
            try db.execute(sql: """
                INSERT INTO changeSet (createdAt, source, sourceName, sourceSession, action, detail, undoOf)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [Date(), source.kind.rawValue, source.name, source.session,
                                 (group?.action ?? action).rawValue, group == nil ? detail : group?.detail, group?.undoOf])
            setID = db.lastInsertedRowID
            group?.changeSetID = setID
        }

        for (id, field, old, new) in changes {
            // A second write to the same field in one batch keeps the first “before”.
            if let first = try String.fetchOne(db, sql: """
                SELECT before FROM changeEntry WHERE changeSetID = ? AND assetID = ? AND field = ?
                """, arguments: [setID, id, field.rawValue]) {
                if first == new {
                    try db.execute(sql: "DELETE FROM changeEntry WHERE changeSetID = ? AND assetID = ? AND field = ?",
                                   arguments: [setID, id, field.rawValue])
                } else {
                    try db.execute(sql: "UPDATE changeEntry SET after = ? WHERE changeSetID = ? AND assetID = ? AND field = ?",
                                   arguments: [new, setID, id, field.rawValue])
                }
            } else {
                try db.execute(sql: """
                    INSERT INTO changeEntry (changeSetID, assetID, field, before, after) VALUES (?, ?, ?, ?, ?)
                    """, arguments: [setID, id, field.rawValue, old, new])
            }
        }
        try refreshSummary(db, setID: setID)
    }

    static func refreshSummary(_ db: Database, setID: Int64) throws {
        let fields = try String.fetchAll(db, sql: "SELECT DISTINCT field FROM changeEntry WHERE changeSetID = ?", arguments: [setID])
            .compactMap(ChangeField.init(rawValue:)).sorted().map(\.rawValue).joined(separator: ",")
        try db.execute(sql: """
            UPDATE changeSet SET itemCount = (SELECT COUNT(DISTINCT assetID) FROM changeEntry WHERE changeSetID = ?1), fields = ?2
            WHERE id = ?1
            """, arguments: [setID, fields])
    }

    // MARK: Restoring

    /// Writes an encoded value back. File names are renamed on disk by the caller instead.
    static func restore(_ db: Database, field: ChangeField, value: String, asset id: AssetID) throws {
        switch field {
        case .tags:
            try LibrarySession.replaceTags(db, names: decodeTags(value), for: id)
        case .rating:
            try db.execute(sql: "UPDATE asset SET rating = ? WHERE id = ?", arguments: [Int(value) ?? 0, id])
        case .note:
            try db.execute(sql: "UPDATE asset SET note = ? WHERE id = ?", arguments: [decodeText(value) ?? "", id])
        case .sourceURL:
            try db.execute(sql: "UPDATE asset SET sourceURL = ? WHERE id = ?", arguments: [decodeText(value), id])
        case .trashed:
            try db.execute(sql: "UPDATE asset SET deletedAt = ? WHERE id = ?", arguments: [decodeText(value), id])
        case .fileName:
            break
        }
    }

    // MARK: Reading

    static func changeSets(_ db: Database, limit: Int) throws -> [ChangeSet] {
        try Row.fetchAll(db, sql: "SELECT * FROM changeSet ORDER BY id DESC LIMIT ?", arguments: [limit]).compactMap(changeSet)
    }

    static func changeSet(_ row: Row) -> ChangeSet? {
        guard let action = ChangeAction(rawValue: row["action"]),
              let kind = ChangeSource.Kind(rawValue: row["source"]) else { return nil }
        let fields = (row["fields"] as String).split(separator: ",").compactMap { ChangeField(rawValue: String($0)) }
        return ChangeSet(
            id: row["id"], createdAt: row["createdAt"],
            source: ChangeSource(kind: kind, name: row["sourceName"], session: row["sourceSession"]),
            action: action, detail: row["detail"], itemCount: row["itemCount"], fields: fields,
            undoneAt: row["undoneAt"], undoOf: row["undoOf"])
    }

    static func entries(_ db: Database, setID: Int64) throws -> [ChangeEntry] {
        try Row.fetchAll(db, sql: "SELECT * FROM changeEntry WHERE changeSetID = ? ORDER BY assetID, id", arguments: [setID])
            .compactMap { row in
                guard let field = ChangeField(rawValue: row["field"]) else { return nil }
                return ChangeEntry(id: row["id"], assetID: row["assetID"], field: field,
                                   before: decode(row["before"], field: field), after: decode(row["after"], field: field))
            }
    }

    static func prune(_ db: Database, before date: Date) throws {
        try db.execute(sql: "DELETE FROM changeSet WHERE createdAt < ?", arguments: [date])
    }

    // MARK: Encoding

    /// Tag names in a stable order, so equal sets encode equally.
    static func encode(tags: [String]) -> String {
        let sorted = tags.sorted { ($0.lowercased(), $0) < ($1.lowercased(), $1) }
        return String(decoding: (try? JSONEncoder().encode(sorted)) ?? Data("[]".utf8), as: UTF8.self)
    }

    static func encode(text: String?) -> String {
        guard let text else { return "null" }
        return String(decoding: (try? JSONEncoder().encode(text)) ?? Data("null".utf8), as: UTF8.self)
    }

    static func decodeTags(_ value: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(value.utf8))) ?? []
    }

    static func decodeText(_ value: String) -> String? {
        try? JSONDecoder().decode(String?.self, from: Data(value.utf8))
    }

    static func decode(_ value: String, field: ChangeField) -> ChangeValue {
        switch field {
        case .tags: .tags(decodeTags(value))
        case .rating: .rating(Int(value) ?? 0)
        case .note, .sourceURL, .fileName: .text(decodeText(value))
        case .trashed: .trashed(decodeText(value) != nil)
        }
    }
}

// MARK: - Session API

extension LibrarySession {
    /// Runs a write and records what it changed in `fields` of the items `ids` returns
    /// (read inside the same transaction, before the write).
    func recordedWrite<T: Sendable>(
        _ action: ChangeAction, detail: String? = nil, fields: Set<ChangeField>,
        ids: @escaping @Sendable (Database) throws -> [AssetID],
        _ body: @escaping @Sendable (Database) throws -> T
    ) async throws -> T {
        let source = ChangeContext.source
        let group = ChangeContext.group
        return try await writer.write { db in
            let targets = try ids(db)
            let before = try ChangeLog.snapshot(db, ids: targets, fields: fields)
            let result = try body(db)
            let after = try ChangeLog.snapshot(db, ids: targets, fields: fields)
            try ChangeLog.record(db, before: before, after: after, action: action, detail: detail, source: source, group: group)
            return result
        }
    }

    func recordedWrite<T: Sendable>(
        _ action: ChangeAction, detail: String? = nil, fields: Set<ChangeField>, ids: [AssetID],
        _ body: @escaping @Sendable (Database) throws -> T
    ) async throws -> T {
        try await recordedWrite(action, detail: detail, fields: fields, ids: { _ in ids }, body)
    }

    /// Records every edit made by `body` as one batch, and returns the batch's id
    /// (`nil` when nothing changed). Nested calls join the outer batch.
    @discardableResult
    public func recordingChanges(
        _ action: ChangeAction, detail: String? = nil, _ body: () async throws -> Void
    ) async throws -> Int64? {
        if let outer = ChangeContext.group {
            try await body()
            return outer.changeSetID
        }
        let group = ChangeGroup(action: action, detail: detail, undoOf: nil)
        try await ChangeContext.$group.withValue(group) { try await body() }
        return group.changeSetID
    }

    /// Recorded batches, newest first.
    public func observeChangeSets(limit: Int = 1000) -> AsyncThrowingStream<[ChangeSet], Error> {
        observe { db in try ChangeLog.changeSets(db, limit: limit) }
    }

    /// Items by id, in no particular order; ids of items that no longer exist are left out.
    public func assets(withIDs ids: [AssetID]) async throws -> [Asset] {
        try await writer.read { db in try Asset.fetchAll(db, keys: ids) }
    }

    /// The latest recorded batches, newest first.
    public func changeSets(limit: Int = 1000) async throws -> [ChangeSet] {
        try await writer.read { db in try ChangeLog.changeSets(db, limit: limit) }
    }

    public func changeSet(id: Int64) async throws -> ChangeSet? {
        try await writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM changeSet WHERE id = ?", arguments: [id]).flatMap(ChangeLog.changeSet)
        }
    }

    public func changeEntries(of id: Int64) async throws -> [ChangeEntry] {
        try await writer.read { db in try ChangeLog.entries(db, setID: id) }
    }

    /// Puts back the values a batch replaced. An item whose field changed again since is left
    /// alone (and listed in `skipped`), so later edits are never overwritten. The undo is
    /// recorded as a batch of its own.
    public func undoChangeSet(_ id: Int64) async throws -> UndoResult {
        guard let set = try await changeSet(id: id) else { throw ChangeLogError.notFound }
        guard set.undoneAt == nil else { throw ChangeLogError.alreadyUndone }
        let raw = try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT assetID, field, before, after FROM changeEntry WHERE changeSetID = ? ORDER BY id DESC",
                             arguments: [id])
                .compactMap { row -> (AssetID, ChangeField, String, String)? in
                    guard let field = ChangeField(rawValue: row["field"]) else { return nil }
                    return (row["assetID"], field, row["before"], row["after"])
                }
        }
        let group = ChangeGroup(action: .undo, detail: nil, undoOf: id)
        let outcome = OSAllocatedUnfairLock(initialState: (restored: 0, skipped: Set<AssetID>()))

        try await ChangeContext.$group.withValue(group) {
            let fieldEntries = raw.filter { $0.1 != .fileName }
            if !fieldEntries.isEmpty {
                let fields = Set(fieldEntries.map(\.1))
                try await recordedWrite(.undo, fields: fields, ids: fieldEntries.map(\.0)) { db in
                    for (asset, field, before, after) in fieldEntries {
                        let current = try ChangeLog.snapshot(db, ids: [asset], fields: [field])[asset]?[field]
                        if current == after {
                            try ChangeLog.restore(db, field: field, value: before, asset: asset)
                            outcome.withLock { $0.restored += 1 }
                        } else if current != before {
                            outcome.withLock { _ = $0.skipped.insert(asset) }
                        }
                    }
                }
            }
            for (asset, field, before, after) in raw where field == .fileName {
                guard let oldName = ChangeLog.decodeText(before), let newName = ChangeLog.decodeText(after) else { continue }
                let current = try await self.asset(id: asset)?.fileName
                if current == newName {
                    do {
                        try await rename(asset, to: oldName)
                        outcome.withLock { $0.restored += 1 }
                    } catch {
                        outcome.withLock { _ = $0.skipped.insert(asset) }
                    }
                } else if current != oldName {
                    outcome.withLock { _ = $0.skipped.insert(asset) }
                }
            }
        }

        let result = outcome.withLock { $0 }
        if result.restored > 0 || result.skipped.isEmpty {
            try await writer.write { db in
                try db.execute(sql: "UPDATE changeSet SET undoneAt = ? WHERE id = ?", arguments: [Date(), id])
                // Undoing an undo puts the original batch back in effect: it can be undone again.
                if let original = set.undoOf {
                    try db.execute(sql: "UPDATE changeSet SET undoneAt = NULL WHERE id = ?", arguments: [original])
                }
            }
        }
        return UndoResult(restored: result.restored, skipped: result.skipped.sorted(), changeSetID: group.changeSetID)
    }

    /// Removes batches past the retention period.
    func pruneChangeLog(now: Date = Date()) async {
        try? await writer.write { db in try ChangeLog.prune(db, before: now.addingTimeInterval(-ChangeLog.retention)) }
    }
}
