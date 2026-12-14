import Foundation
import GRDB

public typealias SmartFolderID = Int64

/// A saved, live query: its contents are recomputed whenever the library changes.
public struct SmartFolder: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "smartFolder"

    public var id: SmartFolderID?
    public var name: String
    public var filter: AssetFilter
    /// Optional full-text search combined with the rules.
    public var searchText: String
    public var sortIndex: Int
    public var createdAt: Date

    public init(id: SmartFolderID? = nil, name: String, filter: AssetFilter, searchText: String = "", sortIndex: Int = 0, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.filter = filter
        self.searchText = searchText
        self.sortIndex = sortIndex
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
    // GRDB stores the nested `filter` value as JSON text.
}

/// Progress of the background Vision / colour analysis for an asset.
public enum AnalysisState: Int, Codable, Sendable {
    case pending = 0
    case ready = 1
    case failed = 2
}
