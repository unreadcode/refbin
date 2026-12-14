import Foundation

/// A native panel described by a plugin as JSON and rendered with SwiftUI by the app.
///
/// ```json
/// {"title": "Add Tags", "width": 380, "body": [
///   {"type": "textField", "id": "tags", "label": "Tags", "placeholder": "a, b"},
///   {"type": "toggle", "id": "replace", "label": "Replace existing tags"},
///   {"type": "buttons", "children": [
///     {"type": "button", "id": "cancel", "title": "Cancel", "role": "cancel"},
///     {"type": "button", "id": "apply", "title": "Apply", "role": "primary"}]}]}
/// ```
public struct PluginPanel: Sendable, Hashable, Identifiable {
    public var id: String
    public var pluginID: String
    public var title: String
    public var width: Double?
    public var nodes: [PluginUINode]

    public init(id: String, pluginID: String, title: String, width: Double? = nil, nodes: [PluginUINode]) {
        self.id = id
        self.pluginID = pluginID
        self.title = title
        self.width = width
        self.nodes = nodes
    }

    public init(id: String, pluginID: String, schema: JSONValue) throws {
        guard let object = schema.object else { throw PluginError.invalidParams("panel must be an object") }
        self.id = id
        self.pluginID = pluginID
        title = object["title"]?.string ?? ""
        width = object["width"]?.double.map { min(max($0, 260), 900) }
        nodes = try (object["body"]?.array ?? []).map(PluginUINode.init(schema:))
    }

    /// Initial values of every input, keyed by id.
    public var initialValues: [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        func visit(_ nodes: [PluginUINode]) {
            for node in nodes {
                switch node {
                case let .textField(field): values[field.id] = .string(field.value)
                case let .toggle(id, _, value): values[id] = .bool(value)
                case let .picker(picker): values[picker.id] = .string(picker.value)
                case let .slider(slider): values[slider.id] = .number(slider.value)
                case let .list(list): if list.selectable { values[list.id] = .array([]) }
                case let .group(_, children), let .section(_, children), let .buttons(children): visit(children)
                default: break
                }
            }
        }
        visit(nodes)
        return values
    }
}

public indirect enum PluginUINode: Sendable, Hashable {
    public enum TextStyle: String, Sendable, Hashable { case body, headline, caption, secondary, monospaced }
    public enum ButtonRole: String, Sendable, Hashable { case normal, primary, cancel, destructive }

    public struct TextField: Sendable, Hashable {
        public var id: String, label: String, placeholder: String, value: String, multiline: Bool
    }

    public struct Picker: Sendable, Hashable {
        public var id: String, label: String, value: String
        public var options: [(value: String, label: String)]
        public var segmented: Bool

        public static func == (lhs: Picker, rhs: Picker) -> Bool {
            lhs.id == rhs.id && lhs.label == rhs.label && lhs.value == rhs.value && lhs.segmented == rhs.segmented
                && lhs.options.map(\.value) == rhs.options.map(\.value) && lhs.options.map(\.label) == rhs.options.map(\.label)
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(options.map(\.value))
        }
    }

    public struct Slider: Sendable, Hashable {
        public var id: String, label: String, min: Double, max: Double, step: Double?, value: Double
    }

    public struct ListItem: Sendable, Hashable, Identifiable {
        public var id: String, title: String, subtitle: String?
        /// Shows the item's thumbnail when set.
        public var assetID: AssetID?
        public var symbol: String?
    }

    public struct List: Sendable, Hashable {
        public var id: String, items: [ListItem], selectable: Bool, height: Double?
    }

    public struct Button: Sendable, Hashable {
        public var id: String, title: String, role: ButtonRole, disabled: Bool
    }

    case text(String, TextStyle)
    case textField(TextField)
    case toggle(id: String, label: String, value: Bool)
    case picker(Picker)
    case slider(Slider)
    case list(List)
    case button(Button)
    case progress(Double?, label: String?)
    case image(systemName: String)
    case divider
    case group(String?, [PluginUINode])
    case section(String?, [PluginUINode])
    case buttons([PluginUINode])

    init(schema: JSONValue) throws {
        guard let object = schema.object, let type = object["type"]?.string else {
            throw PluginError.invalidParams("every UI element needs a \"type\"")
        }
        func id() throws -> String {
            guard let id = object["id"]?.string, !id.isEmpty else { throw PluginError.invalidParams("\(type) needs an \"id\"") }
            return id
        }
        func text(_ key: String) -> String { object[key]?.string ?? "" }
        func children() throws -> [PluginUINode] { try (object["children"]?.array ?? []).map(PluginUINode.init(schema:)) }

        switch type {
        case "text":
            self = .text(text("text"), TextStyle(rawValue: text("style")) ?? .body)
        case "textField", "textArea":
            self = .textField(TextField(id: try id(), label: text("label"), placeholder: text("placeholder"),
                                        value: text("value"), multiline: type == "textArea" || object["multiline"]?.bool == true))
        case "toggle":
            self = .toggle(id: try id(), label: text("label"), value: object["value"]?.bool ?? false)
        case "picker", "segmented":
            let options: [(value: String, label: String)] = (object["options"]?.array ?? []).compactMap { option in
                if let value = option.string { return (value, value) }
                guard let value = option["value"].map({ $0.string ?? $0.jsonString }) else { return nil }
                return (value, option["label"]?.string ?? value)
            }
            self = .picker(Picker(id: try id(), label: text("label"),
                                  value: object["value"].map { $0.string ?? $0.jsonString } ?? options.first?.value ?? "",
                                  options: options, segmented: type == "segmented"))
        case "slider":
            let low = object["min"]?.double ?? 0, high = max(object["max"]?.double ?? 1, low)
            self = .slider(Slider(id: try id(), label: text("label"), min: low, max: high, step: object["step"]?.double,
                                  value: min(max(object["value"]?.double ?? low, low), high)))
        case "list":
            let items: [ListItem] = (object["items"]?.array ?? []).enumerated().map { index, item in
                if let title = item.string { return ListItem(id: String(index), title: title, subtitle: nil) }
                return ListItem(id: item["id"].map { $0.string ?? $0.jsonString } ?? String(index),
                                title: item["title"]?.string ?? "", subtitle: item["subtitle"]?.string,
                                assetID: item["asset"]?.int64 ?? item["asset"]?.string.flatMap { Int64($0) },
                                symbol: item["symbol"]?.string)
            }
            self = .list(List(id: (try? id()) ?? "list", items: items, selectable: object["selectable"]?.bool ?? false,
                              height: object["height"]?.double))
        case "button":
            self = .button(Button(id: try id(), title: text("title"), role: ButtonRole(rawValue: text("role")) ?? .normal,
                                  disabled: object["disabled"]?.bool ?? false))
        case "progress":
            self = .progress(object["value"]?.double, label: object["label"]?.string)
        case "image":
            self = .image(systemName: text("symbol"))
        case "divider":
            self = .divider
        case "group", "row":
            self = .group(object["label"]?.string, try children())
        case "section":
            self = .section(object["title"]?.string, try children())
        case "buttons":
            self = .buttons(try children())
        default:
            throw PluginError.invalidParams("unknown UI element \"\(type)\"")
        }
    }
}

/// A WebView canvas requested by a plugin.
public struct PluginCanvasRequest: Sendable, Hashable {
    public var pluginID: String
    public var entryURL: URL
    public var readAccessURL: URL
    public var title: String
    public var width: Double
    public var height: Double
    /// Remote loads are blocked unless the plugin has the network permission.
    public var allowsNetwork: Bool
}
