import AppKit
import Observation
import RefbinCore

/// Owns the installed plugins, their engines and everything they show: permission
/// approvals, native panels, web canvases, progress and notices. Engines are created
/// lazily on a plugin's first command.
@MainActor
@Observable
final class PluginManager: PluginEnvironment {
    struct CommandRef: Identifiable, Hashable {
        let plugin: PluginDescriptor
        let command: PluginManifest.Command
        var id: String { plugin.id + "/" + command.id }
        var title: String { command.title.localized }
    }

    struct Activity: Identifiable {
        let id = UUID()
        let pluginID: String
        let title: String
        var done = 0
        var total = 0
        var message: String?
        var stopRequested = false
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String?
        let isError: Bool
    }

    struct ApprovalRequest: Identifiable {
        let id = UUID()
        let plugin: PluginDescriptor
        let permissions: [PluginPermission]
    }

    struct LogLine: Identifiable {
        let id = UUID()
        let date = Date()
        let pluginID: String
        let pluginName: String
        let level: String
        let message: String
    }

    /// A panel on screen and the current values of its inputs.
    @MainActor
    @Observable
    final class PanelState: Identifiable {
        var panel: PluginPanel
        var values: [String: JSONValue]
        var isBusy = false
        nonisolated let id: String

        init(_ panel: PluginPanel) {
            id = panel.pluginID + "/" + panel.id
            self.panel = panel
            values = panel.initialValues
        }
    }

    private(set) var plugins: [PluginDescriptor] = []
    private(set) var issues: [PluginIssue] = []
    private(set) var activeEngineIDs: Set<String> = []
    /// Console output of every plugin, oldest first (Engine A `console.*`, Engine B stderr,
    /// lifecycle and errors).
    private(set) var consoleLines: [LogLine] = []
    var activity: Activity?
    var notices: [Notice] = []
    var approval: ApprovalRequest?
    var panel: PanelState?
    /// Bumped when grants or enabled state change so views re-read the settings store.
    private(set) var settingsRevision = 0

    let settings = PluginSettingsStore(url: RefbinPaths.applicationSupport.appendingPathComponent("Plugins.json"))
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var engines: [String: any PluginEngine] = [:]
    @ObservationIgnored private var canvases: [String: PluginCanvasWindowController] = [:]
    @ObservationIgnored private var approvalContinuation: CheckedContinuation<Bool, Never>?

    static var userPluginsURL: URL { RefbinPaths.applicationSupport.appendingPathComponent("Plugins", isDirectory: true) }

    nonisolated init() {}

    func attach(_ model: AppModel) {
        self.model = model
        try? FileManager.default.createDirectory(at: Self.userPluginsURL, withIntermediateDirectories: true)
        reload()
    }

    /// Rescans the plugins folder and stops every engine, so the next command runs the
    /// code as it is on disk now. (Refbin ships no plugins of its own: its Palette Board and
    /// Smart Tagging features are native.)
    func reload() {
        let result = PluginCatalog.scan([(Self.userPluginsURL, .user)])
        canvases.values.forEach { $0.close() }
        panel = nil
        for engine in engines.values { Task { await engine.shutdown() } }
        engines = [:]
        plugins = result.plugins
        issues = result.issues
        refreshActivity()
    }

    /// Installs dropped plugin folders or .zip files into the user plugins folder.
    func install(_ urls: [URL]) {
        var installed: [String] = []
        for url in urls {
            do {
                let outcome = try PluginInstaller.install(from: url, into: Self.userPluginsURL, reservedIdentifiers: [])
                installed.append(outcome.plugin.name)
                let message = outcome.replaced
                    ? String(localized: "Updated to version \(outcome.plugin.manifest.version).")
                    : String(localized: "Installed version \(outcome.plugin.manifest.version).")
                post(Notice(title: outcome.plugin.name, message: message, isError: false))
            } catch {
                post(Notice(title: String(localized: "Could Not Install “\(url.lastPathComponent)”"),
                            message: error.localizedDescription, isError: true))
            }
        }
        if !installed.isEmpty { reload() }
    }

    func clearConsole() {
        consoleLines = []
    }

    func logs(for plugin: PluginDescriptor) -> [LogLine] {
        consoleLines.filter { $0.pluginID == plugin.id }
    }

    func commands(for context: PluginManifest.Command.Context) -> [CommandRef] {
        _ = settingsRevision
        return plugins.filter { settings.isEnabled($0.id) }.flatMap { plugin in
            plugin.commands.filter { $0.effectiveContexts.contains(context) }.map { CommandRef(plugin: plugin, command: $0) }
        }
    }

    func isEnabled(_ plugin: PluginDescriptor) -> Bool {
        _ = settingsRevision
        return settings.isEnabled(plugin.id)
    }

    func setEnabled(_ enabled: Bool, for plugin: PluginDescriptor) {
        settings.setEnabled(enabled, for: plugin.id)
        settingsRevision += 1
        if !enabled { stop(plugin) }
    }

    func isGranted(_ permission: PluginPermission, for plugin: PluginDescriptor) -> Bool {
        _ = settingsRevision
        return settings.granted(plugin.id).contains(permission)
    }

    func setGranted(_ granted: Bool, _ permission: PluginPermission, for plugin: PluginDescriptor) {
        if granted { settings.grant([permission], to: plugin.id) } else { settings.revoke(permission, from: plugin.id) }
        settingsRevision += 1
        // A running program keeps what it was started with; restart it with the new grants.
        if permission == .cli && !granted { stop(plugin) }
    }

    func stop(_ plugin: PluginDescriptor) {
        guard let engine = engines[plugin.id] else { return }
        canvases[plugin.id]?.close()
        if panel?.panel.pluginID == plugin.id { panel = nil }
        Task {
            await engine.shutdown()
            refreshActivity()
        }
    }

    /// Stops the plugin, moves its folder to the Trash (so it can be put back) and forgets
    /// its settings.
    func uninstall(_ plugin: PluginDescriptor) {
        guard plugin.source == .user else { return }
        stop(plugin)
        do {
            try FileManager.default.trashItem(at: plugin.directory, resultingItemURL: nil)
            settings.forget(plugin.id)
            settingsRevision += 1
            post(Notice(title: plugin.name, message: String(localized: "Uninstalled. The plugin folder is in the Trash."), isError: false))
        } catch {
            post(Notice(title: String(localized: "Could Not Uninstall “\(plugin.name)”"), message: error.localizedDescription, isError: true))
        }
        reload()
    }

    /// Restarts one plugin with the code on disk (Developer Mode).
    func reload(_ plugin: PluginDescriptor) {
        stop(plugin)
        engines[plugin.id] = nil
        let result = PluginCatalog.scan([(Self.userPluginsURL, .user)])
        plugins = result.plugins
        issues = result.issues
        refreshActivity()
    }

    func revealPluginsFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.userPluginsURL])
    }

    // MARK: - Running commands

    func run(_ ref: CommandRef) {
        Task { await perform(ref) }
    }

    func perform(_ ref: CommandRef) async {
        let plugin = ref.plugin
        guard settings.isEnabled(plugin.id) else { return }
        let missing = settings.missing(for: plugin)
        if !missing.isEmpty {
            guard await requestApproval(plugin, missing) else { return }
        }
        let selection = pluginSelection()
        let needed = ref.command.minSelection ?? (ref.command.effectiveContexts == [.gallery] ? 1 : 0)
        guard selection.count >= needed else {
            post(Notice(title: ref.title, message: String(localized: "Select at least one item first."), isError: true))
            return
        }
        let engine = engine(for: plugin)
        if ref.command.batch == true {
            activity = Activity(pluginID: plugin.id, title: ref.title, total: selection.count)
        }
        defer {
            if activity?.pluginID == plugin.id { activity = nil }
        }
        refreshActivity(soon: true)
        do {
            _ = try await engine.run(command: ref.command.id, context: [
                "command": .string(ref.command.id),
                "selection": .array(selection.map { .string(String($0)) }),
            ])
        } catch PluginError.cancelled {
            // Stopped by the user.
        } catch {
            post(Notice(title: plugin.name, message: error.localizedDescription, isError: true))
            pluginLog(plugin, level: "error", message: error.localizedDescription)
        }
        refreshActivity()
    }

    func stopActivity() {
        guard var activity else { return }
        activity.stopRequested = true
        self.activity = activity
        if let engine = engines[activity.pluginID] {
            Task { await engine.cancel() }
        }
    }

    private func engine(for plugin: PluginDescriptor) -> any PluginEngine {
        if let engine = engines[plugin.id] { return engine }
        let api = PluginHostAPI(
            plugin: plugin, settings: settings, environment: self,
            dataDirectory: RefbinPaths.applicationSupport.appendingPathComponent("PluginData/\(plugin.id)", isDirectory: true),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        let engine: any PluginEngine = switch plugin.manifest.engine {
        case .javascript: JavaScriptPluginEngine(api: api)
        case .process: ProcessPluginEngine(api: api)
        }
        engines[plugin.id] = engine
        return engine
    }

    /// Updates which plugins have a live context or process (management page).
    func refreshActivity(soon: Bool = false) {
        let engines = self.engines
        Task {
            if soon { try? await Task.sleep(for: .milliseconds(300)) }
            var active = Set<String>()
            for (id, engine) in engines where await engine.isActive { active.insert(id) }
            if active != activeEngineIDs { activeEngineIDs = active }
        }
    }

    // MARK: - Approval

    private func requestApproval(_ plugin: PluginDescriptor, _ permissions: [PluginPermission]) async -> Bool {
        approvalContinuation?.resume(returning: false)
        approval = ApprovalRequest(plugin: plugin, permissions: permissions)
        return await withCheckedContinuation { approvalContinuation = $0 }
    }

    func resolveApproval(_ allowed: Bool) {
        if allowed, let approval {
            settings.grant(approval.permissions, to: approval.plugin.id)
            settingsRevision += 1
        }
        approval = nil
        approvalContinuation?.resume(returning: allowed)
        approvalContinuation = nil
    }

    // MARK: - Panels

    func panelAction(_ action: String, role: PluginUINode.ButtonRole) {
        guard let state = panel, let engine = engines[state.panel.pluginID] else { return }
        let payload: JSONValue = ["panel": .string(state.panel.id), "action": .string(action), "values": .object(state.values)]
        if role == .cancel {
            dismissPanel()
            return
        }
        state.isBusy = true
        Task {
            await engine.deliver(event: "ui.action", payload: payload)
            state.isBusy = false
        }
    }

    /// Closed by the user (Cancel, Esc).
    func dismissPanel() {
        guard let state = panel else { return }
        panel = nil
        if let engine = engines[state.panel.pluginID] {
            Task { await engine.deliver(event: "ui.closed", payload: ["panel": .string(state.panel.id)]) }
        }
    }

    // MARK: - Notices

    func post(_ notice: Notice) {
        notices.append(notice)
        if notices.count > 4 { notices.removeFirst(notices.count - 4) }
        if !NSApp.isActive {
            model?.notificationService.post(title: notice.title, body: notice.message)
        }
        let id = notice.id
        Task {
            try? await Task.sleep(for: .seconds(notice.isError ? 10 : 6))
            notices.removeAll { $0.id == id }
        }
    }

    // MARK: - PluginEnvironment

    func pluginLibrary() -> LibrarySession? { model?.session }

    func pluginSelection() -> [AssetID] { model?.orderedSelectedAssets.compactMap(\.id) ?? [] }

    func pluginNotify(_ plugin: PluginDescriptor, title: String, message: String?) {
        post(Notice(title: title, message: message, isError: false))
    }

    func pluginProgress(_ plugin: PluginDescriptor, done: Int, total: Int, message: String?) -> Bool {
        guard var activity, activity.pluginID == plugin.id else { return false }
        activity.done = done
        activity.total = total
        activity.message = message
        self.activity = activity
        return activity.stopRequested
    }

    func pluginShowPanel(_ newPanel: PluginPanel) {
        if let state = panel, state.panel.pluginID == newPanel.pluginID, state.panel.id == newPanel.id {
            // Update in place; keep what the user typed for inputs that still exist.
            let fresh = newPanel.initialValues
            state.values = fresh.merging(state.values.filter { fresh[$0.key] != nil }) { _, typed in typed }
            state.panel = newPanel
        } else {
            if panel != nil { dismissPanel() }
            panel = PanelState(newPanel)
        }
    }

    func pluginClosePanel(pluginID: String, panelID: String) {
        if panel?.panel.pluginID == pluginID, panel?.panel.id == panelID { panel = nil }
    }

    func pluginOpenCanvas(_ request: PluginCanvasRequest) {
        if let existing = canvases[request.pluginID] {
            existing.showWindow(nil)
            return
        }
        let controller = PluginCanvasWindowController(request: request) { [weak self] message in
            guard let engine = self?.engines[request.pluginID] else { return }
            Task { await engine.deliver(event: "canvas.message", payload: message) }
        } onClose: { [weak self] in
            guard let self else { return }
            canvases[request.pluginID] = nil
            if let engine = engines[request.pluginID] {
                Task { await engine.deliver(event: "canvas.closed", payload: [:]) }
            }
        }
        canvases[request.pluginID] = controller
        controller.showWindow(nil)
    }

    func pluginPostToCanvas(pluginID: String, message: JSONValue) {
        canvases[pluginID]?.post(message)
    }

    func pluginCloseCanvas(pluginID: String) {
        canvases[pluginID]?.close()
    }

    func pluginLog(_ plugin: PluginDescriptor, level: String, message: String) {
        consoleLines.append(LogLine(pluginID: plugin.id, pluginName: plugin.name, level: level,
                                    message: String(message.prefix(4000))))
        if consoleLines.count > 2000 { consoleLines.removeFirst(consoleLines.count - 2000) }
    }

    /// Stops every engine (app quit).
    func shutdownAll() {
        canvases.values.forEach { $0.close() }
        for engine in engines.values { Task { await engine.shutdown() } }
    }
}
