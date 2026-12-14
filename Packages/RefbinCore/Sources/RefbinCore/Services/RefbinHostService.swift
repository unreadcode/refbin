import Foundation

// The service boundary every consumer goes through: the SwiftUI app today, the
// Phase 5 Local REST API and both plugin engines later.
// Nothing outside RefbinCore touches GRDB or the file system layout directly.

/// Changes to an asset's user-editable metadata. `nil` fields are left untouched.
public struct AssetChange: Sendable, Hashable {
    public var fileName: String?
    public var rating: Int?
    public var note: String?
    /// Outer optional: change or not. Inner optional: clear the value.
    public var sourceURL: String??

    public init(fileName: String? = nil, rating: Int? = nil, note: String? = nil, sourceURL: String?? = nil) {
        self.fileName = fileName
        self.rating = rating
        self.note = note
        self.sourceURL = sourceURL
    }
}

public protocol AssetService: Sendable {
    func assets(matching query: AssetQuery) async throws -> [Asset]
    func asset(id: AssetID) async throws -> Asset?
    /// Emits the current result immediately, then again after every relevant change.
    func observeAssets(matching query: AssetQuery) -> AsyncThrowingStream<[Asset], Error>
    func observeSummary() -> AsyncThrowingStream<LibrarySummary, Error>
    func update(_ ids: [AssetID], with change: AssetChange) async throws
    func moveToTrash(_ ids: [AssetID]) async throws
    func restoreFromTrash(_ ids: [AssetID]) async throws
    /// Moves trashed files to the macOS Trash and removes their records. Returns the number removed.
    func emptyTrash() async throws -> Int
    /// Absolute file URL of an asset's original file.
    func fileURL(for asset: Asset) -> URL
}

public protocol FolderService: Sendable {
    func folderTree() async throws -> [FolderNode]
    func observeFolderTree() -> AsyncThrowingStream<[FolderNode], Error>
    /// Creates a physical folder (a directory under the library root).
    func createFolder(named name: String, parent: FolderID?) async throws -> Folder
}

public protocol TagService: Sendable {
    func allTags() async throws -> [Tag]
    func tags(for asset: AssetID) async throws -> [Tag]
    /// Replaces the tag set of every given asset with `names`, creating tags as needed.
    func setTags(_ names: [String], for assets: [AssetID]) async throws
}

/// A tag with the number of (non-trashed) assets carrying it.
public struct TagUsage: Sendable, Hashable, Identifiable {
    public var tag: Tag
    public var count: Int
    public var id: TagID? { tag.id }
}

/// Every tag and tag group, for the filter bar, the inspector and the tag manager.
public struct TagCatalog: Sendable, Hashable {
    public var groups: [TagGroup]
    public var tags: [TagUsage]

    public init(groups: [TagGroup] = [], tags: [TagUsage] = []) {
        self.groups = groups
        self.tags = tags
    }

    public func tags(in group: Int64?) -> [TagUsage] {
        tags.filter { $0.tag.groupID == group }
    }
}

public protocol TagGroupService: Sendable {
    func observeTagCatalog() -> AsyncThrowingStream<TagCatalog, Error>
    func createTagGroup(named name: String, color: String?) async throws -> TagGroup
    func renameTagGroup(_ id: Int64, to name: String, color: String?) async throws
    /// Deletes the group; its tags become ungrouped.
    func deleteTagGroup(_ id: Int64) async throws
    func moveTags(_ tags: [TagID], toGroup group: Int64?) async throws
    func renameTag(_ id: TagID, to name: String) async throws
    /// Removes the tag from every asset.
    func deleteTag(_ id: TagID) async throws
}

/// Results of the background Vision / colour analysis for one asset.
public struct AssetAnalysisInfo: Sendable, Hashable {
    public var state: AnalysisState
    /// Recognised text, empty when none was found.
    public var ocrText: String
    public var colors: [DominantColor]
    public var hasFeaturePrint: Bool

    public init(state: AnalysisState = .pending, ocrText: String = "", colors: [DominantColor] = [], hasFeaturePrint: Bool = false) {
        self.state = state
        self.ocrText = ocrText
        self.colors = colors
        self.hasFeaturePrint = hasFeaturePrint
    }
}

public protocol AnalysisService: Sendable {
    func observeAnalysis(for asset: AssetID) -> AsyncThrowingStream<AssetAnalysisInfo, Error>
    /// Queues the asset(s) for a fresh analysis.
    func reanalyze(_ ids: [AssetID]) async throws
    func duplicateGroups(_ kind: DuplicateGroup.Kind) async throws -> [DuplicateGroup]
}

public protocol SmartFolderService: Sendable {
    func observeSmartFolders() -> AsyncThrowingStream<[SmartFolder], Error>
    func saveSmartFolder(_ folder: SmartFolder) async throws -> SmartFolder
    func deleteSmartFolder(_ id: SmartFolderID) async throws
}

public struct ImportResult: Sendable, Hashable {
    public var importedCount: Int
    public var skipped: [URL]
    public var failures: [URL]

    public init(importedCount: Int = 0, skipped: [URL] = [], failures: [URL] = []) {
        self.importedCount = importedCount
        self.skipped = skipped
        self.failures = failures
    }
}

/// A local file to import, optionally with the web page or image URL it came from.
public struct ImportItem: Sendable, Hashable {
    public var url: URL
    public var sourceURL: URL?

    public init(url: URL, sourceURL: URL? = nil) {
        self.url = url
        self.sourceURL = sourceURL
    }
}

public protocol ImportService: Sendable {
    /// Copies files or folders into the library (into `folder`, or the root when `nil`).
    /// Files already inside the library root are only re-indexed, never copied.
    func importItems(at urls: [URL], into folder: FolderID?) async throws -> ImportResult
    func importItems(_ items: [ImportItem], into folder: FolderID?) async throws -> ImportResult
    /// Downloads http(s) images and imports them, recording each URL as the source.
    func importRemoteImages(_ urls: [URL], into folder: FolderID?) async throws -> ImportResult
    func importImageData(_ data: Data, suggestedName: String, sourceURL: URL?, into folder: FolderID?) async throws -> ImportResult
}

public struct BatchRenameResult: Sendable, Hashable {
    public var renamed = 0
    public var unchanged = 0
    /// Original names of files that could not be renamed.
    public var failures: [String] = []

    public init() {}
}

public protocol BatchService: Sendable {
    /// Renames files on disk in the given order using `template`; name clashes get a numeric suffix.
    func batchRename(_ ids: [AssetID], template: RenameTemplate) async throws -> BatchRenameResult
    /// Converts / resizes originals into `directory`. The library itself is not modified.
    func export(
        _ ids: [AssetID],
        options: ExportOptions,
        to directory: URL,
        progress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> ExportResult
}

/// Current gallery selection. Owned by the UI, exposed to plugins and the HTTP API.
@MainActor
public protocol SelectionService: AnyObject {
    var selectedAssetIDs: Set<AssetID> { get }
    func select(_ ids: Set<AssetID>)
}

/// User-visible notifications (banners / in-app toasts).
public protocol HostNotificationService: Sendable {
    func post(title: String, body: String?)
}

/// A named action that can appear in menus, the command palette, or be triggered by plugins.
public struct HostCommand: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let perform: @MainActor @Sendable () async -> Void

    public init(id: String, title: String, perform: @escaping @MainActor @Sendable () async -> Void) {
        self.id = id
        self.title = title
        self.perform = perform
    }
}

@MainActor
public protocol CommandService: AnyObject {
    var commands: [HostCommand] { get }
    func register(_ command: HostCommand)
    func run(_ id: String) async
}

/// The single entry point handed to plugin engines and the API server in Phase 5.
@MainActor
public protocol RefbinHostService: AnyObject {
    var currentLibrary: LibrarySession? { get }
    var selection: any SelectionService { get }
    var notifications: any HostNotificationService { get }
    var commandService: any CommandService { get }
}
