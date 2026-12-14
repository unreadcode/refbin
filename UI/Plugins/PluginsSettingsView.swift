import RefbinCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Plugins: a compact list of installed plugins (one row each); everything else
/// lives in a details sheet. Drop a folder or .zip anywhere on the page to install.
struct PluginsSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage("pluginDeveloperMode") private var developerMode = false
    @State private var isDropTargeted = false
    @State private var search = ""
    @State private var detail: PluginDescriptor?

    /// Rows shown before the list gets a search field.
    static let searchThreshold = 6

    var body: some View {
        let manager = model.plugins
        let visible = manager.plugins.filter(matches)
        VStack(spacing: 0) {
            if manager.plugins.isEmpty && manager.issues.isEmpty {
                emptyState
            } else {
                if manager.plugins.count >= Self.searchThreshold {
                    TextField(text: $search, prompt: Text("Filter Plugins")) { Text("Filter Plugins") }
                        .textFieldStyle(.roundedBorder)
                        .padding([.horizontal, .top], 20)
                }
                Form {
                    Section {
                        if visible.isEmpty {
                            Text("No plugins match “\(search)”.").foregroundStyle(.secondary)
                        }
                        ForEach(visible) { plugin in
                            PluginRow(plugin: plugin) { detail = plugin }
                        }
                    } header: {
                        Text("Installed Plugins")
                    }
                    if !manager.issues.isEmpty {
                        Section("Could Not Load") {
                            ForEach(manager.issues) { issue in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: issue.directory.lastPathComponent).fontWeight(.medium)
                                    Text(verbatim: issue.message).font(.caption).foregroundStyle(.red)
                                        .lineLimit(3)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            Divider()
            footer
        }
        .frame(minWidth: SettingsLayout.width, idealWidth: SettingsLayout.width, maxWidth: SettingsLayout.width)
        .frame(height: 520)
        .sheet(item: $detail) { plugin in
            PluginDetailSheet(pluginID: plugin.id, developerMode: developerMode)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 12))
                    .overlay {
                        Label("Drop to Install", systemImage: "square.and.arrow.down")
                            .font(.title3.weight(.semibold))
                            .padding(14)
                            .background(.regularMaterial, in: .rect(cornerRadius: 10))
                    }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            Task {
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.fileURL(from: provider) { urls.append(url) }
                }
                manager.install(urls)
            }
            return true
        }
        .onAppear { manager.refreshActivity() }
    }

    private func matches(_ plugin: PluginDescriptor) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [plugin.name, plugin.id, plugin.manifest.description?.localized ?? "", plugin.manifest.author ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("No Plugins Installed").font(.title3.weight(.semibold))
            Text("Drag a plugin folder or .zip file here to install it.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Label("Plugins add commands to the gallery’s context menu, the Plugins menu and ⌘K.", systemImage: "command")
                Label("Build your own with an AI assistant: the refbin-plugin Agent Skill in the Refbin repository has the guide, templates and a validator.", systemImage: "sparkles")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: 420, alignment: .leading)
            .background(.background.secondary, in: .rect(cornerRadius: 10))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("Developer Mode", isOn: $developerMode)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Button {
                    model.plugins.revealPluginsFolder()
                } label: {
                    Label("Plugins Folder", systemImage: "folder")
                }
                .help(Text("Open the plugins folder in Finder"))
                if developerMode {
                    Button {
                        openWindow(id: PluginConsoleView.windowID)
                    } label: {
                        Label("Console", systemImage: "apple.terminal")
                    }
                    Button {
                        model.plugins.reload()
                    } label: {
                        Label("Reload All", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help(Text("Rescans the plugins folder and restarts every plugin, so the next command runs your latest code."))
                }
            }
            .controlSize(.small)
            Text("Drag a plugin folder or .zip file onto this page to install or update it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    static func byline(_ plugin: PluginDescriptor) -> String {
        let version = String(localized: "Version \(plugin.manifest.version)")
        return [version, engineName(plugin), plugin.manifest.author].compactMap { $0 }.joined(separator: " · ")
    }

    static func engineName(_ plugin: PluginDescriptor) -> String {
        plugin.manifest.engine == .javascript ? String(localized: "JavaScript") : String(localized: "Program")
    }
}

/// One compact line per plugin: icon, name, one-line description, badges, Details, switch.
private struct PluginRow: View {
    @Environment(AppModel.self) private var model
    let plugin: PluginDescriptor
    let showDetails: () -> Void

    var body: some View {
        let manager = model.plugins
        let enabled = manager.isEnabled(plugin)
        HStack(spacing: 10) {
            PluginIcon(engine: plugin.manifest.engine).font(.title3).frame(width: 24)
                .opacity(enabled ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: plugin.name).fontWeight(.medium).lineLimit(1)
                    Badge(text: Text(verbatim: PluginsSettingsView.engineName(plugin)), color: .secondary)
                    if manager.activeEngineIDs.contains(plugin.id) { Badge(text: Text("Running"), color: .green) }
                    if !manager.settings.missing(for: plugin).isEmpty && enabled {
                        Badge(text: Text("Needs Permission"), color: .orange)
                    }
                }
                if let description = plugin.manifest.description?.localized {
                    Text(verbatim: description).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            Button("Details…", action: showDetails)
                .controlSize(.small)
            Toggle(isOn: Binding(get: { enabled }, set: { manager.setEnabled($0, for: plugin) })) {
                Text("Turn On")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
        .contentShape(.rect)
        .onTapGesture(count: 2, perform: showDetails)
        .accessibilityElement(children: .contain)
    }
}

/// Everything about one plugin: description, version and author, permissions, commands,
/// Show in Finder, reload (Developer Mode) and uninstall.
private struct PluginDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pluginID: String
    let developerMode: Bool
    @State private var isConfirmingUninstall = false
    @State private var isShowingLog = false

    var body: some View {
        let manager = model.plugins
        if let plugin = manager.plugins.first(where: { $0.id == pluginID }) {
            content(plugin, manager)
        } else {
            // Uninstalled (or removed on disk) while the sheet was open.
            VStack(spacing: 12) {
                Text("This plugin is no longer installed.").foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(30)
            .frame(width: 400)
        }
    }

    private func content(_ plugin: PluginDescriptor, _ manager: PluginManager) -> some View {
        let enabled = manager.isEnabled(plugin)
        let running = manager.activeEngineIDs.contains(plugin.id)
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                PluginIcon(engine: plugin.manifest.engine).font(.system(size: 30)).frame(width: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: plugin.name).font(.title3.weight(.semibold))
                    Text(verbatim: PluginsSettingsView.byline(plugin)).font(.callout).foregroundStyle(.secondary)
                    if developerMode {
                        Text(verbatim: plugin.id).font(.caption.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
                    }
                }
                Spacer()
                Toggle(isOn: Binding(get: { enabled }, set: { manager.setEnabled($0, for: plugin) })) {
                    Text("Turn On")
                }
                .toggleStyle(.switch)
                .labelsHidden()
            }
            .padding(20)

            Form {
                if let description = plugin.manifest.description?.localized {
                    Section {
                        Text(verbatim: description).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section("Permissions") {
                    if plugin.permissions.isEmpty {
                        Text("This plugin needs no permissions.").foregroundStyle(.secondary)
                    }
                    ForEach(plugin.permissions) { permission in
                        Toggle(isOn: Binding(get: { manager.isGranted(permission, for: plugin) },
                                             set: { manager.setGranted($0, permission, for: plugin) })) {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: permission.title)
                                    Text(verbatim: permission.explanation).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: permission.symbolName)
                            }
                        }
                        .disabled(!enabled)
                    }
                }
                if !plugin.commands.isEmpty {
                    Section("Commands") {
                        ForEach(plugin.commands, id: \.id) { command in
                            Text(verbatim: command.title.localized)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 8) {
                Button(role: .destructive) {
                    isConfirmingUninstall = true
                } label: {
                    Text("Uninstall…")
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([plugin.directory]) }
                if developerMode {
                    Button("Reload") { manager.reload(plugin) }
                        .help(Text("Restarts this plugin with the code on disk."))
                    Button("Show Log") { isShowingLog = true }
                        .popover(isPresented: $isShowingLog, arrowEdge: .top) {
                            PluginLogList(lines: manager.logs(for: plugin), showsPlugin: false)
                                .frame(width: 520, height: 280)
                        }
                }
                if running {
                    Button("Stop") { manager.stop(plugin) }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 500, height: 520)
        .confirmationDialog(Text("Uninstall “\(plugin.name)”?"), isPresented: $isConfirmingUninstall) {
            Button("Uninstall", role: .destructive) {
                manager.uninstall(plugin)
                dismiss()
            }
        } message: {
            Text("The plugin stops and its folder moves to the Trash, so you can put it back. Its permissions are forgotten.")
        }
    }

}

private struct Badge: View {
    let text: Text
    let color: Color

    var body: some View {
        text
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: .capsule)
    }
}

/// Window › Plugin Console: live output of every plugin.
struct PluginConsoleView: View {
    static let windowID = "plugin-console"
    @Environment(AppModel.self) private var model
    @State private var pluginFilter = ""
    @State private var search = ""

    var body: some View {
        let manager = model.plugins
        let lines = manager.consoleLines.filter { line in
            (pluginFilter.isEmpty || line.pluginID == pluginFilter)
                && (search.isEmpty || line.message.localizedCaseInsensitiveContains(search))
        }
        PluginLogList(lines: lines, showsPlugin: pluginFilter.isEmpty)
            .frame(minWidth: 560, minHeight: 260)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Picker(selection: $pluginFilter) {
                        Text("All Plugins").tag("")
                        Divider()
                        ForEach(manager.plugins) { plugin in
                            Text(verbatim: plugin.name).tag(plugin.id)
                        }
                    } label: {
                        Text("Plugin")
                    }
                    .frame(width: 180)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        let text = lines.map(PluginLogList.format).joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } label: {
                        Label("Copy All", systemImage: "doc.on.doc")
                    }
                    .disabled(lines.isEmpty)
                    Button {
                        manager.clearConsole()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .disabled(manager.consoleLines.isEmpty)
                }
            }
            .searchable(text: $search, placement: .toolbar)
            .navigationTitle(Text("Plugin Console"))
    }
}

/// Monospaced, auto-scrolling list of plugin log lines.
struct PluginLogList: View {
    let lines: [PluginManager.LogLine]
    let showsPlugin: Bool

    static func format(_ line: PluginManager.LogLine) -> String {
        "\(line.date.formatted(.dateTime.hour().minute().second())) [\(line.pluginName)] \(line.level): \(line.message)"
    }

    var body: some View {
        if lines.isEmpty {
            Text("No messages yet.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(lines) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: line.date.formatted(.dateTime.hour().minute().second()))
                                    .foregroundStyle(.tertiary)
                                if showsPlugin {
                                    Text(verbatim: line.pluginName)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 110, alignment: .leading)
                                }
                                Text(verbatim: line.level)
                                    .foregroundStyle(Self.color(line.level))
                                    .frame(width: 54, alignment: .leading)
                                Text(verbatim: line.message)
                                    .foregroundStyle(line.level == "error" || line.level == "stderr" ? Color.red : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .id(line.id)
                        }
                    }
                    .padding(10)
                }
                .onAppear { proxy.scrollTo(lines.last?.id, anchor: .bottom) }
                .onChange(of: lines.last?.id) { _, last in
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
    }

    static func color(_ level: String) -> Color {
        switch level {
        case "error", "stderr": .red
        case "warning": .orange
        case "system": .blue
        case "debug": .secondary
        default: .primary
        }
    }
}
