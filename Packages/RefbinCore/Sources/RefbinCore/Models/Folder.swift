import Foundation
import GRDB

/// A folder in a library. Physical folders mirror directories under the library root;
/// virtual folders (Phase 3 / Eagle migration) exist only in the database.
public struct Folder: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "folder"

    public var id: FolderID?
    public var parentID: FolderID?
    public var name: String
    /// Directory path relative to the library root; `nil` for virtual folders.
    public var relativePath: String?
    public var sortIndex: Int
    public var isPinned: Bool

    public init(
        id: FolderID? = nil,
        parentID: FolderID?,
        name: String,
        relativePath: String?,
        sortIndex: Int = 0,
        isPinned: Bool = false
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.relativePath = relativePath
        self.sortIndex = sortIndex
        self.isPinned = isPinned
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isVirtual: Bool { relativePath == nil }
}

/// Folder tree node for sidebar rendering. `children` is `nil` for leaves so that
/// SwiftUI `OutlineGroup` / `List(children:)` shows no disclosure triangle.
public struct FolderNode: Sendable, Hashable, Identifiable {
    public let folder: Folder
    public var children: [FolderNode]?
    /// Number of non-trashed assets directly in this folder.
    public var assetCount: Int

    public var id: FolderID { folder.id ?? -1 }

    public static func buildTree(folders: [Folder], counts: [FolderID: Int]) -> [FolderNode] {
        let byParent = Dictionary(grouping: folders, by: \.parentID)
        func build(_ parent: FolderID?) -> [FolderNode] {
            (byParent[parent] ?? [])
                .sorted {
                    if $0.sortIndex != $1.sortIndex { return $0.sortIndex < $1.sortIndex }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                .map { folder in
                    let kids = build(folder.id)
                    return FolderNode(
                        folder: folder,
                        children: kids.isEmpty ? nil : kids,
                        assetCount: folder.id.flatMap { counts[$0] } ?? 0
                    )
                }
        }
        return build(nil)
    }
}
