import Foundation

/// Storage mode of a library.
public enum LibraryMode: String, Codable, Sendable, CaseIterable {
    /// Mount an existing folder in place. Files are never moved or copied by Refbin;
    /// metadata and thumbnails live in Application Support.
    case inPlace
    /// Refbin owns the folder: imports are copied in, metadata lives in `<root>/.refbin`
    /// so the whole library is portable.
    case managed

    public var localizedName: String {
        switch self {
        case .inPlace: String(localized: "Mounted Folder", bundle: .module)
        case .managed: String(localized: "Managed Library", bundle: .module)
        }
    }
}

/// Persistent description of a library, stored in the library registry.
public struct LibraryDescriptor: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var mode: LibraryMode
    /// Last known path of the root folder; the bookmark is authoritative.
    public var rootPath: String
    /// Bookmark data so a mounted folder can be found again after being moved or renamed.
    public var bookmark: Data?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        mode: LibraryMode,
        rootPath: String,
        bookmark: Data? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.rootPath = rootPath
        self.bookmark = bookmark
        self.createdAt = createdAt
    }

    public var rootURL: URL { URL(fileURLWithPath: rootPath, isDirectory: true) }

    /// Where the database and thumbnail cache for this library live.
    public func storeURL(applicationSupport: URL) -> URL {
        switch mode {
        case .inPlace:
            applicationSupport
                .appendingPathComponent("Libraries", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
        case .managed:
            rootURL.appendingPathComponent(LibraryDescriptor.managedStoreDirectoryName, isDirectory: true)
        }
    }

    /// Hidden directory inside a managed library that holds Refbin's own data.
    /// Hidden, so the scanner skips it.
    public static let managedStoreDirectoryName = ".refbin"
}
