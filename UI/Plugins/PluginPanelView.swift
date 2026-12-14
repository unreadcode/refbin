import RefbinCore
import SwiftUI

/// Renders a plugin's JSON panel with native SwiftUI controls.
struct PluginPanelSheet: View {
    @Environment(AppModel.self) private var model
    let state: PluginManager.PanelState

    var body: some View {
        let (content, footer) = split(state.panel.nodes)
        VStack(alignment: .leading, spacing: 0) {
            if !state.panel.title.isEmpty {
                Text(verbatim: state.panel.title)
                    .font(.headline)
                    .padding([.horizontal, .top], 20)
            }
            Form {
                PluginNodeList(nodes: content, state: state)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            if !footer.isEmpty {
                HStack(spacing: 8) {
                    if state.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    PluginNodeList(nodes: footer, state: state)
                }
                .padding([.horizontal, .bottom], 20)
            }
        }
        .frame(width: state.panel.width ?? 420)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: 640)
        .onExitCommand { model.plugins.dismissPanel() }
    }

    /// Trailing buttons go to a footer bar, like a native sheet.
    private func split(_ nodes: [PluginUINode]) -> ([PluginUINode], [PluginUINode]) {
        var content = nodes, footer: [PluginUINode] = []
        while let last = content.last {
            switch last {
            case let .buttons(children): footer = children + footer
            case .button: footer = [last] + footer
            default: return (content, footer)
            }
            content.removeLast()
        }
        return (content, footer)
    }
}

private struct PluginNodeList: View {
    let nodes: [PluginUINode]
    let state: PluginManager.PanelState

    var body: some View {
        ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in
            PluginNodeView(node: node, state: state)
        }
    }
}

private struct PluginNodeView: View {
    @Environment(AppModel.self) private var model
    let node: PluginUINode
    @Bindable var state: PluginManager.PanelState

    var body: some View {
        switch node {
        case let .text(text, style):
            styled(Text(verbatim: text), style)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        case let .textField(field):
            if field.multiline {
                VStack(alignment: .leading, spacing: 4) {
                    if !field.label.isEmpty { Text(verbatim: field.label) }
                    TextField(text: string(field.id), prompt: Text(verbatim: field.placeholder), axis: .vertical) { EmptyView() }
                        .lineLimit(3...8)
                }
            } else {
                TextField(text: string(field.id), prompt: Text(verbatim: field.placeholder)) { Text(verbatim: field.label) }
            }
        case let .toggle(id, label, _):
            Toggle(isOn: bool(id)) { Text(verbatim: label) }
        case let .picker(picker):
            Picker(selection: string(picker.id)) {
                ForEach(picker.options, id: \.value) { option in
                    Text(verbatim: option.label).tag(option.value)
                }
            } label: {
                Text(verbatim: picker.label)
            }
            .modifier(SegmentedIf(picker.segmented))
        case let .slider(slider):
            LabeledContent {
                HStack {
                    if let step = slider.step, step > 0 {
                        Slider(value: double(slider.id), in: slider.min...slider.max, step: step)
                    } else {
                        Slider(value: double(slider.id), in: slider.min...slider.max)
                    }
                    Text(verbatim: (state.values[slider.id]?.double ?? slider.value).formatted(.number.precision(.fractionLength(0...2))))
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)
                }
            } label: {
                Text(verbatim: slider.label)
            }
        case let .list(list):
            PluginListView(list: list, selection: list.selectable ? selection(list.id) : nil)
        case let .button(button):
            PluginButton(button: button, isBusy: state.isBusy) {
                model.plugins.panelAction(button.id, role: button.role)
            }
        case let .progress(value, label):
            VStack(alignment: .leading) {
                if let value { ProgressView(value: min(max(value, 0), 1)) } else { ProgressView().progressViewStyle(.linear) }
                if let label { Text(verbatim: label).font(.caption).foregroundStyle(.secondary) }
            }
        case let .image(systemName):
            Image(systemName: systemName).font(.largeTitle).foregroundStyle(.tint)
        case .divider:
            Divider()
        case let .group(label, children):
            LabeledContent {
                HStack { PluginNodeList(nodes: children, state: state) }
            } label: {
                Text(verbatim: label ?? "")
            }
        case let .section(title, children):
            Section {
                PluginNodeList(nodes: children, state: state)
            } header: {
                if let title { Text(verbatim: title) }
            }
        case let .buttons(children):
            HStack {
                Spacer()
                PluginNodeList(nodes: children, state: state)
            }
        }
    }

    @ViewBuilder
    private func styled(_ text: Text, _ style: PluginUINode.TextStyle) -> some View {
        switch style {
        case .body: text
        case .headline: text.font(.headline)
        case .caption: text.font(.caption)
        case .secondary: text.foregroundStyle(.secondary)
        case .monospaced: text.font(.body.monospaced())
        }
    }

    private func string(_ id: String) -> Binding<String> {
        Binding(get: { state.values[id]?.string ?? state.values[id].map(\.jsonString) ?? "" },
                set: { state.values[id] = .string($0) })
    }

    private func bool(_ id: String) -> Binding<Bool> {
        Binding(get: { state.values[id]?.bool ?? false }, set: { state.values[id] = .bool($0) })
    }

    private func double(_ id: String) -> Binding<Double> {
        Binding(get: { state.values[id]?.double ?? 0 }, set: { state.values[id] = .number($0) })
    }

    private func selection(_ id: String) -> Binding<Set<String>> {
        Binding(get: { Set(state.values[id]?.array?.compactMap(\.string) ?? []) },
                set: { state.values[id] = .array($0.sorted().map { .string($0) }) })
    }
}

private struct SegmentedIf: ViewModifier {
    let segmented: Bool
    init(_ segmented: Bool) { self.segmented = segmented }

    func body(content: Content) -> some View {
        if segmented { content.pickerStyle(.segmented) } else { content }
    }
}

private struct PluginButton: View {
    let button: PluginUINode.Button
    let isBusy: Bool
    let action: () -> Void

    var body: some View {
        let base = Button(role: button.role == .destructive ? .destructive : nil, action: action) {
            Text(verbatim: button.title)
        }
        .disabled(button.disabled || (isBusy && button.role != .cancel))
        switch button.role {
        case .primary: base.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        case .cancel: base.keyboardShortcut(.cancelAction)
        default: base
        }
    }
}

private struct PluginListView: View {
    let list: PluginUINode.List
    let selection: Binding<Set<String>>?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(list.items) { item in
                    let selected = selection?.wrappedValue.contains(item.id) == true
                    HStack(spacing: 8) {
                        if let assetID = item.assetID {
                            PluginThumbnail(assetID: assetID).frame(width: 32, height: 32)
                        } else if let symbol = item.symbol {
                            Image(systemName: symbol).frame(width: 20)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.title).lineLimit(1)
                            if let subtitle = item.subtitle, !subtitle.isEmpty {
                                Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
                    .onTapGesture {
                        guard let selection else { return }
                        if selected { selection.wrappedValue.remove(item.id) } else { selection.wrappedValue.insert(item.id) }
                    }
                }
            }
        }
        .frame(height: list.height ?? min(Double(list.items.count) * 40 + 8, 220))
    }
}

/// Small thumbnail of a library item, loaded from the thumbnail cache.
struct PluginThumbnail: View {
    @Environment(AppModel.self) private var model
    let assetID: AssetID
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .clipShape(.rect(cornerRadius: 4))
        .task(id: assetID) {
            guard let session = model.session, let asset = try? await session.asset(id: assetID) else { return }
            image = try? await session.thumbnails.thumbnail(for: asset, size: .small)
        }
    }
}

/// Asks before a plugin gets permissions it has not been granted yet.
struct PluginApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let request: PluginManager.ApprovalRequest

    var body: some View {
        let plugin = request.plugin
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                PluginIcon(engine: plugin.manifest.engine).font(.system(size: 30))
                VStack(alignment: .leading, spacing: 3) {
                    Text("“\(plugin.name)” would like to:")
                        .font(.headline)
                    Text(verbatim: PluginsSettingsView.byline(plugin))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(request.permissions) { permission in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: permission.symbolName)
                            .foregroundStyle(.tint)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: permission.title).fontWeight(.medium)
                            Text(verbatim: permission.explanation)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            Text("Only allow plugins you trust. You can change this at any time in Settings › Plugins.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Don’t Allow") { model.plugins.resolveApproval(false) }
                    .keyboardShortcut(.cancelAction)
                Button("Allow") { model.plugins.resolveApproval(true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct PluginIcon: View {
    let engine: PluginManifest.Engine

    var body: some View {
        Image(systemName: engine == .javascript ? "curlybraces.square.fill" : "terminal.fill")
            .foregroundStyle(engine == .javascript ? Color.orange : Color.indigo)
            .accessibilityHidden(true)
    }
}

/// Batch progress and plugin notices, bottom-right of the main window.
struct PluginActivityOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let manager = model.plugins
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(manager.notices) { notice in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "puzzlepiece.extension.fill")
                        .foregroundStyle(notice.isError ? Color.orange : Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: notice.title).fontWeight(.semibold)
                        if let message = notice.message {
                            Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        manager.notices.removeAll { $0.id == notice.id }
                    } label: {
                        Image(systemName: "xmark").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Close"))
                }
                .padding(12)
                .frame(width: 320, alignment: .leading)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if let activity = manager.activity {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(verbatim: activity.title).fontWeight(.semibold)
                        Spacer()
                        Button(activity.stopRequested ? LocalizedStringKey("Stopping…") : LocalizedStringKey("Stop")) {
                            manager.stopActivity()
                        }
                        .controlSize(.small)
                        .disabled(activity.stopRequested)
                    }
                    if activity.total > 0 {
                        ProgressView(value: Double(min(activity.done, activity.total)), total: Double(activity.total))
                        Text("\(activity.done) of \(activity.total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    if let message = activity.message, !message.isEmpty {
                        Text(verbatim: message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(12)
                .frame(width: 320)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            }
        }
        .padding(16)
        .animation(.easeOut(duration: 0.2), value: manager.notices)
    }
}
