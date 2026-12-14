import Foundation

/// A plugin folder that could not be loaded, shown on the management page.
public struct PluginIssue: Sendable, Hashable, Identifiable {
    public var directory: URL
    public var message: String
    public var id: String { directory.path }
}

public struct PluginScanResult: Sendable {
    public var plugins: [PluginDescriptor]
    public var issues: [PluginIssue]
}

/// Finds plugins: every sub-folder of a plugins directory that contains `manifest.json`.
///
/// Refbin never loads plugin code into its own process except JavaScript, which runs in
/// JavaScriptCore without file or network access of its own. There is no Node/Electron
/// runtime and no `dlopen` of plugin libraries: engine B plugins run as separate processes.
public enum PluginCatalog {
    /// Interpreters engine B may use. No `/usr/bin/env` (it could start anything) and no Node.
    public static let allowedInterpreters: Set<String> = [
        "/usr/bin/python3", "/bin/sh", "/bin/zsh", "/bin/bash", "/usr/bin/swift", "/usr/bin/ruby", "/usr/bin/perl", "/usr/bin/osascript",
    ]

    static let forbiddenExtensions: Set<String> = ["dylib", "so", "bundle", "framework", "node", "asar", "exe", "dll", "plugin"]

    public static func scan(_ roots: [(URL, PluginDescriptor.Source)]) -> PluginScanResult {
        var plugins: [PluginDescriptor] = []
        var issues: [PluginIssue] = []
        var seen = Set<String>()
        for (root, source) in roots {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for directory in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      FileManager.default.fileExists(atPath: directory.appendingPathComponent("manifest.json").path)
                else { continue }
                do {
                    let plugin = try load(directory, source: source)
                    guard seen.insert(plugin.id).inserted else {
                        issues.append(PluginIssue(directory: directory, message: String(
                            localized: "Another plugin with the identifier “\(plugin.id)” is already installed.", bundle: .module)))
                        continue
                    }
                    plugins.append(plugin)
                } catch {
                    issues.append(PluginIssue(directory: directory, message: error.localizedDescription))
                }
            }
        }
        return PluginScanResult(plugins: plugins, issues: issues)
    }

    public static func load(_ directory: URL, source: PluginDescriptor.Source) throws -> PluginDescriptor {
        let data: Data
        do {
            data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        } catch {
            throw PluginError.invalidManifest(error.localizedDescription)
        }
        if let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let engine = raw["engine"] as? String,
           PluginManifest.Engine(rawValue: engine) == nil {
            throw PluginError.invalidManifest(String(localized: "Unsupported engine “\(engine)”. Use “javascript” or “process”; Node.js and Electron are not available.", bundle: .module))
        }
        let manifest: PluginManifest
        do {
            manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        } catch let DecodingError.keyNotFound(key, _) {
            throw PluginError.invalidManifest(String(localized: "“\(key.stringValue)” is missing.", bundle: .module))
        } catch let DecodingError.dataCorrupted(context) {
            throw PluginError.invalidManifest(context.debugDescription)
        } catch let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context) {
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            throw PluginError.invalidManifest(String(localized: "“\(path)” has the wrong type.", bundle: .module))
        } catch {
            throw PluginError.invalidManifest(error.localizedDescription)
        }
        return try validate(manifest, directory: directory, source: source)
    }

    static func validate(_ manifest: PluginManifest, directory: URL, source: PluginDescriptor.Source) throws -> PluginDescriptor {
        func invalid(_ message: String) -> PluginError { .invalidManifest(message) }

        let idPattern = #"^[a-z0-9]+([.-][a-z0-9]+)+$"#
        guard manifest.id.count <= 100, manifest.id.range(of: idPattern, options: .regularExpression) != nil else {
            throw invalid(String(localized: "The identifier must look like “com.example.my-plugin”.", bundle: .module))
        }
        guard !manifest.name.localized.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw invalid(String(localized: "“name” is missing.", bundle: .module))
        }
        if let api = manifest.apiVersion, api > PluginManifest.supportedAPIVersion {
            throw invalid(String(localized: "The plugin needs a newer version of Refbin (API \(String(api))).", bundle: .module))
        }
        var commandIDs = Set<String>()
        for command in manifest.commands ?? [] {
            guard !command.id.isEmpty, commandIDs.insert(command.id).inserted else {
                throw invalid(String(localized: "Command identifiers must be unique and not empty.", bundle: .module))
            }
        }

        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let mainURL = try contained(manifest.main, in: root)
        guard !forbiddenExtensions.contains(mainURL.pathExtension.lowercased()) else {
            throw invalid(String(localized: "Plugins cannot load native libraries or Node/Electron code.", bundle: .module))
        }
        guard FileManager.default.fileExists(atPath: mainURL.path) else {
            throw invalid(String(localized: "“\(manifest.main)” was not found in the plugin folder.", bundle: .module))
        }

        var interpreterURL: URL?
        var canvasURL: URL?
        switch manifest.engine {
        case .javascript:
            guard mainURL.pathExtension.lowercased() == "js" else {
                throw invalid(String(localized: "JavaScript plugins need a .js main file.", bundle: .module))
            }
            if manifest.canvas != nil || manifest.process != nil {
                throw invalid(String(localized: "“canvas” and “process” are only available to process plugins.", bundle: .module))
            }
        case .process:
            if let interpreter = manifest.process?.interpreter {
                guard allowedInterpreters.contains(interpreter) else {
                    throw invalid(String(localized: "“\(interpreter)” is not an allowed interpreter. Use a system interpreter such as /usr/bin/python3 or ship an executable.", bundle: .module))
                }
                interpreterURL = URL(fileURLWithPath: interpreter)
            } else if !FileManager.default.isExecutableFile(atPath: mainURL.path) {
                throw invalid(String(localized: "“\(manifest.main)” is not executable.", bundle: .module))
            }
            if let canvas = manifest.canvas {
                let url = try contained(canvas.entry, in: root)
                guard ["html", "htm"].contains(url.pathExtension.lowercased()), FileManager.default.fileExists(atPath: url.path) else {
                    throw invalid(String(localized: "The canvas entry must be an HTML file in the plugin folder.", bundle: .module))
                }
                canvasURL = url
            }
        }
        return PluginDescriptor(manifest: manifest, directory: root, source: source, mainURL: mainURL,
                                interpreterURL: interpreterURL, canvasURL: canvasURL)
    }

    /// Resolves `relative` inside `root`, refusing absolute paths, `..` and symlinks that escape.
    static func contained(_ relative: String, in root: URL) throws -> URL {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasPrefix("~") else {
            throw PluginError.invalidManifest(String(localized: "Paths must stay inside the plugin folder.", bundle: .module))
        }
        let url = root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else {
            throw PluginError.invalidManifest(String(localized: "Paths must stay inside the plugin folder.", bundle: .module))
        }
        return url
    }
}

/// Which plugins are turned on and which permissions the user granted. Stored as JSON.
public final class PluginSettingsStore: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        var enabled = true
        var granted: [PluginPermission] = []
    }

    private let url: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(url: URL) {
        self.url = url
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))) ?? [:]
    }

    public func isEnabled(_ id: String) -> Bool {
        lock.withLock { entries[id]?.enabled ?? true }
    }

    public func setEnabled(_ enabled: Bool, for id: String) {
        mutate(id) { $0.enabled = enabled }
    }

    public func granted(_ id: String) -> Set<PluginPermission> {
        lock.withLock { Set(entries[id]?.granted ?? []) }
    }

    /// Permissions the plugin declares but the user has not granted.
    public func missing(for plugin: PluginDescriptor) -> [PluginPermission] {
        let granted = granted(plugin.id)
        return plugin.permissions.filter { !granted.contains($0) }
    }

    public func grant(_ permissions: [PluginPermission], to id: String) {
        mutate(id) { $0.granted = Array(Set($0.granted).union(permissions)).sorted() }
    }

    public func revoke(_ permission: PluginPermission, from id: String) {
        mutate(id) { $0.granted.removeAll { $0 == permission } }
    }

    public func revokeAll(from id: String) {
        mutate(id) { $0.granted = [] }
    }

    /// Drops everything stored for a plugin (when it is uninstalled): a reinstall starts
    /// enabled and asks for its permissions again.
    public func forget(_ id: String) {
        let snapshot: [String: Entry] = lock.withLock {
            entries[id] = nil
            return entries
        }
        save(snapshot)
    }

    private func mutate(_ id: String, _ change: (inout Entry) -> Void) {
        let snapshot: [String: Entry] = lock.withLock {
            var entry = entries[id] ?? Entry()
            change(&entry)
            entries[id] = entry
            return entries
        }
        save(snapshot)
    }

    private func save(_ snapshot: [String: Entry]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
