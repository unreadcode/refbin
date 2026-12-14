import Foundation

/// Text that is either a plain string or `{"en": …, "zh-Hans": …, "zh-Hant": …}`.
public struct LocalizedText: Sendable, Hashable, Codable {
    public var values: [String: String]

    public init(_ text: String) { values = ["en": text] }
    public init(values: [String: String]) { self.values = values }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            values = ["en": text]
        } else {
            values = try container.decode([String: String].self)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if values.count == 1, let english = values["en"] { try container.encode(english) } else { try container.encode(values) }
    }

    public func resolved(for language: String = PluginLanguage.current) -> String {
        if let exact = values[language] { return exact }
        if language.hasPrefix("zh"), let chinese = values["zh-Hans"] ?? values["zh-Hant"] ?? values["zh"] { return chinese }
        return values["en"] ?? values.sorted { $0.key < $1.key }.first?.value ?? ""
    }

    public var localized: String { resolved() }
}

/// The UI language plugins should use: one of `en`, `zh-Hans`, `zh-Hant`.
public enum PluginLanguage {
    public static var current: String {
        let supported = ["en", "zh-Hans", "zh-Hant"]
        if let app = Bundle.main.preferredLocalizations.first, supported.contains(app), Bundle.main.bundleIdentifier != nil,
           Bundle.main.bundleURL.pathExtension == "app" {
            return app
        }
        return normalize(Locale.preferredLanguages.first ?? "en")
    }

    static func normalize(_ identifier: String) -> String {
        let lower = identifier.lowercased()
        guard lower.hasPrefix("zh") else { return "en" }
        if lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo") { return "zh-Hant" }
        return "zh-Hans"
    }
}

/// What a plugin may do. Everything not covered here (reading folders, showing UI) is always allowed.
public enum PluginPermission: String, Sendable, Hashable, Codable, CaseIterable, Identifiable, Comparable {
    /// Read and edit metadata of the selected items.
    case selection
    /// Read item files from disk and add new files to the library.
    case files
    /// Make network requests.
    case network
    /// Run the plugin's own program as a separate process (engine B).
    case cli

    public var id: String { rawValue }

    public static func < (lhs: PluginPermission, rhs: PluginPermission) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    public var title: String {
        switch self {
        case .selection: String(localized: "Selected Items", bundle: .module)
        case .files: String(localized: "Files", bundle: .module)
        case .network: String(localized: "Network", bundle: .module)
        case .cli: String(localized: "Run Programs", bundle: .module)
        }
    }

    public var explanation: String {
        switch self {
        case .selection: String(localized: "Read the items you select and change their tags, rating, notes and source.", bundle: .module)
        case .files: String(localized: "Read the files of your items and add new files to the library.", bundle: .module)
        case .network: String(localized: "Send and receive data over the internet.", bundle: .module)
        case .cli: String(localized: "Start the plugin’s own program on this Mac. It runs in a separate process with your user’s rights.", bundle: .module)
        }
    }

    public var symbolName: String {
        switch self {
        case .selection: "checkmark.rectangle.stack"
        case .files: "doc.on.doc"
        case .network: "network"
        case .cli: "terminal"
        }
    }
}

public struct PluginManifest: Sendable, Hashable, Codable {
    public enum Engine: String, Sendable, Hashable, Codable {
        /// Engine A: JavaScriptCore inside Refbin, native SwiftUI panels.
        case javascript
        /// Engine B: a separate process speaking JSON-RPC 2.0 over stdio.
        case process
    }

    public struct Command: Sendable, Hashable, Codable, Identifiable {
        public enum Context: String, Sendable, Hashable, Codable {
            /// The gallery's right-click menu (needs a selection).
            case gallery
            /// The Plugins menu in the menu bar.
            case menu
        }

        public var id: String
        public var title: LocalizedText
        public var contexts: [Context]?
        /// Batch commands report progress and can be stopped.
        public var batch: Bool?
        /// Minimum number of selected items (default: 1 for gallery commands, 0 otherwise).
        public var minSelection: Int?

        public var effectiveContexts: [Context] { contexts ?? [.gallery, .menu] }
    }

    public struct ProcessOptions: Sendable, Hashable, Codable {
        /// System interpreter for script plugins (see `PluginCatalog.allowedInterpreters`).
        public var interpreter: String?
        public var arguments: [String]?
        /// Seconds without activity before the process is stopped (default 20).
        public var idleTimeout: Double?
    }

    public struct Canvas: Sendable, Hashable, Codable {
        /// HTML page inside the plugin folder.
        public var entry: String
        public var width: Double?
        public var height: Double?
    }

    public var id: String
    public var name: LocalizedText
    public var version: String
    public var apiVersion: Int?
    public var engine: Engine
    public var main: String
    public var description: LocalizedText?
    public var author: String?
    public var homepage: String?
    public var permissions: [PluginPermission]?
    public var commands: [Command]?
    public var process: ProcessOptions?
    public var canvas: Canvas?

    public static let supportedAPIVersion = 1
}

/// A plugin found on disk with a valid manifest.
public struct PluginDescriptor: Sendable, Hashable, Identifiable {
    public enum Source: String, Sendable, Hashable { case builtIn, user }

    public var manifest: PluginManifest
    public var directory: URL
    public var source: Source
    public var mainURL: URL
    public var interpreterURL: URL?
    public var canvasURL: URL?

    public var id: String { manifest.id }
    public var name: String { manifest.name.localized }
    public var commands: [PluginManifest.Command] { manifest.commands ?? [] }

    /// Declared permissions; process plugins always need `cli`.
    public var permissions: [PluginPermission] {
        var set = Set(manifest.permissions ?? [])
        if manifest.engine == .process { set.insert(.cli) }
        return set.sorted()
    }
}

public enum PluginError: LocalizedError, Sendable, Equatable {
    case invalidManifest(String)
    case permissionDenied(PluginPermission)
    case unknownMethod(String)
    case invalidParams(String)
    case unknownCommand(String)
    case crashed(status: Int32, detail: String)
    case script(String)
    case unsupported(String)
    case disabled
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .invalidManifest(reason):
            String(localized: "The plugin manifest is invalid: \(reason)", bundle: .module)
        case let .permissionDenied(permission):
            String(localized: "The plugin needs the “\(permission.title)” permission.", bundle: .module)
        case let .unknownMethod(method):
            String(localized: "Unknown plugin API “\(method)”.", bundle: .module)
        case let .invalidParams(reason):
            String(localized: "Invalid parameters: \(reason)", bundle: .module)
        case let .unknownCommand(command):
            String(localized: "The plugin has no command “\(command)”.", bundle: .module)
        case let .crashed(status, detail):
            detail.isEmpty
                ? String(localized: "The plugin stopped unexpectedly (exit code \(String(status))).", bundle: .module)
                : String(localized: "The plugin stopped unexpectedly (exit code \(String(status))): \(detail)", bundle: .module)
        case let .script(message):
            String(localized: "The plugin reported an error: \(message)", bundle: .module)
        case let .unsupported(reason):
            reason
        case .disabled:
            String(localized: "The plugin is turned off.", bundle: .module)
        case .cancelled:
            String(localized: "The plugin was stopped.", bundle: .module)
        }
    }

    /// JSON-RPC error code.
    var rpcCode: Int {
        switch self {
        case .unknownMethod: -32601
        case .invalidParams: -32602
        case .permissionDenied: -32001
        case .cancelled: -32800
        default: -32000
        }
    }
}
