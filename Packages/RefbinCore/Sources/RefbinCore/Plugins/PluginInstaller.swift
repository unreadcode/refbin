import Foundation

/// Installs a plugin from a folder or a `.zip` into the user plugins directory.
///
/// The source is unpacked/copied into a staging folder and validated there first
/// (manifest, paths, no links pointing outside, size), so a broken or unsafe plugin never
/// reaches the plugins directory. Installing a plugin whose id is already installed
/// replaces it (an update).
public enum PluginInstaller {
    public enum InstallError: LocalizedError, Equatable {
        case noManifest
        case severalPlugins
        case unsafeLink(String)
        case tooLarge
        case unpackFailed
        case reservedIdentifier(String)

        public var errorDescription: String? {
            switch self {
            case .noManifest:
                String(localized: "No manifest.json was found. Drop the plugin’s folder, or a .zip that contains it.", bundle: .module)
            case .severalPlugins:
                String(localized: "The archive contains several plugins. Install them one at a time.", bundle: .module)
            case let .unsafeLink(name):
                String(localized: "“\(name)” links to a location outside the plugin.", bundle: .module)
            case .tooLarge:
                String(localized: "The plugin is larger than 256 MB.", bundle: .module)
            case .unpackFailed:
                String(localized: "The archive could not be unpacked.", bundle: .module)
            case let .reservedIdentifier(id):
                String(localized: "“\(id)” is the identifier of a built-in plugin.", bundle: .module)
            }
        }
    }

    public struct Outcome: Sendable {
        public var plugin: PluginDescriptor
        /// A plugin with the same identifier was replaced.
        public var replaced: Bool
    }

    static let maxBytes: Int64 = 256 << 20

    public static func install(from source: URL, into pluginsDirectory: URL, reservedIdentifiers: Set<String> = []) throws -> Outcome {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("RefbinPlugin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        if source.pathExtension.lowercased() == "zip" {
            try unzip(source, into: staging)
        } else {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw InstallError.noManifest
            }
            try FileManager.default.copyItem(at: source, to: staging.appendingPathComponent(source.lastPathComponent))
        }

        let root = try pluginRoot(in: staging)
        try checkContents(of: root)
        let staged = try PluginCatalog.load(root, source: .user)
        guard !reservedIdentifiers.contains(staged.id) else { throw InstallError.reservedIdentifier(staged.id) }

        try FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        // Replace any user plugin with the same identifier, whatever its folder is called.
        var replaced = false
        let existing = (try? FileManager.default.contentsOfDirectory(at: pluginsDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in existing where (try? PluginCatalog.load(folder, source: .user))?.id == staged.id {
            try FileManager.default.removeItem(at: folder)
            replaced = true
        }
        let destination = pluginsDirectory.appendingPathComponent(staged.id, isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
            replaced = true
        }
        try FileManager.default.moveItem(at: root, to: destination)
        return Outcome(plugin: try PluginCatalog.load(destination, source: .user), replaced: replaced)
    }

    /// `ditto` handles Finder-made archives (resource forks in `__MACOSX`, permissions).
    static func unzip(_ archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw InstallError.unpackFailed
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw InstallError.unpackFailed }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("__MACOSX"))
    }

    /// The folder holding `manifest.json`: the staging root itself or its single sub-folder.
    static func pluginRoot(in staging: URL) throws -> URL {
        if FileManager.default.fileExists(atPath: staging.appendingPathComponent("manifest.json").path) {
            // A bare archive of the plugin's contents: give it a folder of its own.
            let folder = staging.appendingPathComponent("plugin-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for item in try FileManager.default.contentsOfDirectory(atPath: staging.path) where !item.hasPrefix("plugin-") {
                try FileManager.default.moveItem(at: staging.appendingPathComponent(item), to: folder.appendingPathComponent(item))
            }
            return folder
        }
        let candidates = try FileManager.default.contentsOfDirectory(
            at: staging, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
        guard !candidates.isEmpty else { throw InstallError.noManifest }
        guard candidates.count == 1 else { throw InstallError.severalPlugins }
        return candidates[0]
    }

    static func checkContents(of root: URL) throws {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                let target = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard target.hasPrefix(base + "/") else { throw InstallError.unsafeLink(url.lastPathComponent) }
            }
            total += Int64(values.fileSize ?? 0)
            guard total <= maxBytes else { throw InstallError.tooLarge }
        }
    }
}
