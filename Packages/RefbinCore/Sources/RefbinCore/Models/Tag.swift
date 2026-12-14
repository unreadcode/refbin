import Foundation
import GRDB

public struct TagGroup: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "tagGroup"

    public var id: Int64?
    public var name: String
    /// Hex color such as `#FF8800`, optional.
    public var color: String?
    public var sortIndex: Int

    public init(id: Int64? = nil, name: String, color: String? = nil, sortIndex: Int = 0) {
        self.id = id
        self.name = name
        self.color = color
        self.sortIndex = sortIndex
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct Tag: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "tag"

    public var id: TagID?
    public var name: String
    public var groupID: Int64?
    public var isPinned: Bool

    public init(id: TagID? = nil, name: String, groupID: Int64? = nil, isPinned: Bool = false) {
        self.id = id
        self.name = name
        self.groupID = groupID
        self.isPinned = isPinned
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Join row between assets and tags.
struct AssetTag: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "assetTag"
    var assetID: AssetID
    var tagID: TagID
}
