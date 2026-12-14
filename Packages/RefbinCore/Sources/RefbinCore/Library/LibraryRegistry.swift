import Foundation

/// The list of known libraries, persisted as JSON in Application Support.
public struct LibraryRegistryState: Codable, Sendable, Hashable {
    public var libraries: [LibraryDescriptor]
    public var lastOpenedID: UUID?

    public init(libraries: [LibraryDescriptor] = [], lastOpenedID: UUID? = nil) {
        self.libraries = libraries
        self.lastOpenedID = lastOpenedID
    }
}

public struct LibraryRegistry: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = RefbinPaths.applicationSupport.appendingPathComponent("libraries.json")) {
        self.fileURL = fileURL
    }

    public func load() -> LibraryRegistryState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder.refbin.decode(LibraryRegistryState.self, from: data)
        else { return LibraryRegistryState() }
        return state
    }

    public func save(_ state: LibraryRegistryState) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.refbin.encode(state).write(to: fileURL, options: .atomic)
    }

    // MARK: - Creating descriptors

    /// Mounts an existing folder in place. Nothing in the folder is modified.
    public static func mountFolder(_ url: URL) throws -> LibraryDescriptor {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RefbinError.libraryRootMissing(path: url.path)
        }
        return LibraryDescriptor(
            name: FileManager.default.displayName(atPath: url.path),
            mode: .inPlace,
            rootPath: url.path,
            bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        )
    }

    /// Creates a new managed library folder at `url` (which must not exist yet).
    public static func createManagedLibrary(at url: URL) throws -> LibraryDescriptor {
        let name = url.deletingPathExtension().lastPathComponent
        guard !name.isEmpty else { throw RefbinError.invalidName(url.lastPathComponent) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let descriptor = LibraryDescriptor(
            name: name,
            mode: .managed,
            rootPath: url.path,
            bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        )
        try writeManifest(for: descriptor)
        return descriptor
    }

    /// Re-opens a managed library folder (e.g. copied from another Mac).
    public static func openManagedLibrary(at url: URL) throws -> LibraryDescriptor {
        let manifest = manifestURL(root: url)
        guard let data = try? Data(contentsOf: manifest),
              var descriptor = try? JSONDecoder.refbin.decode(LibraryDescriptor.self, from: data)
        else { throw RefbinError.notALibrary(path: url.path) }
        descriptor.rootPath = url.path
        descriptor.bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return descriptor
    }

    /// Finds the library root again, following the bookmark if the folder moved.
    /// Returns the URL and, if the stored path or bookmark was stale, an updated descriptor.
    public static func resolveRoot(of descriptor: LibraryDescriptor) throws -> (url: URL, updated: LibraryDescriptor?) {
        if let bookmark = descriptor.bookmark {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), FileManager.default.fileExists(atPath: url.path) {
                guard stale || url.path != descriptor.rootPath else { return (url, nil) }
                var updated = descriptor
                updated.rootPath = url.path
                if stale {
                    updated.bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                }
                return (url, updated)
            }
        }
        let url = descriptor.rootURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RefbinError.libraryRootMissing(path: descriptor.rootPath)
        }
        return (url, nil)
    }

    static func manifestURL(root: URL) -> URL {
        root.appendingPathComponent(LibraryDescriptor.managedStoreDirectoryName, isDirectory: true)
            .appendingPathComponent("library.json")
    }

    static func writeManifest(for descriptor: LibraryDescriptor) throws {
        var portable = descriptor
        portable.bookmark = nil
        let url = manifestURL(root: descriptor.rootURL)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.refbin.encode(portable).write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    static var refbin: JSONEncoder {
        let encoder = JSONEncoder()
        // Default (Double seconds) strategy: lossless, unlike .iso8601 which drops fractions.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var refbin: JSONDecoder {
        let decoder = JSONDecoder()
        return decoder
    }
}
