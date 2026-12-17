import AppKit
import Observation
import RefbinCore
import SwiftUI

/// Fixed and dynamic entries of the sidebar.
enum SidebarItem: Hashable {
    case all
    case untagged
    case trash
    case duplicates
    case folder(FolderID)
    case smartFolder(SmartFolderID)
}

/// Root UI state. Owns the open `LibrarySession` and turns sidebar / search / sort
/// choices into a live `AssetQuery` observation.
@MainActor
@Observable
final class AppModel {
    // MARK: Libraries

    private(set) var registryState = LibraryRegistryState()
    private(set) var session: LibrarySession?
    private let registry = LibraryRegistry()
    /// Vision runs in the RefbinAnalyzer XPC helper, never in this process.
    @ObservationIgnored let analyzer: any ImageAnalyzing = XPCImageAnalyzer()

    var currentDescriptor: LibraryDescriptor? { session?.descriptor }

    // MARK: Library content

    private(set) var folders: [FolderNode] = []
    private(set) var summary = LibrarySummary()
    private(set) var assets: [Asset] = []
    private(set) var smartFolders: [SmartFolder] = []
    private(set) var tagCatalog = TagCatalog()
    /// Which images get OCR, colours and similarity (see `AppModel+Storage`).
    var analysisSettings = AnalysisSettings()
    /// Bytes in the current library's thumbnail cache; `nil` until measured.
    var thumbnailCacheUsage: Int64?
    /// Background indexing and analysis paused from the sidebar (until resumed or the
    /// library is closed).
    var isBackgroundWorkPaused = false

    var sidebarSelection: SidebarItem? = .all {
        didSet {
            guard oldValue != sidebarSelection else { return }
            selectedAssetIDs = []
            similarityTarget = nil
            restartAssetObservation()
            updateAnalysisFocus()
        }
    }

    /// Filter bar conditions (AND-ed with the sidebar scope and search text).
    var quickFilter = QuickFilter() {
        didSet {
            guard oldValue != quickFilter else { return }
            restartAssetObservation()
        }
    }

    var isFilterBarVisible = UserDefaults.standard.bool(forKey: "filterBarVisible") {
        didSet { UserDefaults.standard.set(isFilterBarVisible, forKey: "filterBarVisible") }
    }

    /// "Find similar images": while set, the gallery is ranked by visual similarity.
    var similarityTarget: SimilarityTarget? {
        didSet {
            guard oldValue != similarityTarget else { return }
            restartAssetObservation()
        }
    }

    /// Smart folder being created or edited (sheet).
    var smartFolderDraft: SmartFolder?
    var isTagManagerPresented = false
    /// ⌘K command palette.
    var isCommandPalettePresented = false
    /// Bumped to ask the toolbar search field to take keyboard focus (⌘F).
    var searchFocusRequest = 0

    var searchText = "" {
        didSet {
            guard oldValue != searchText else { return }
            scheduleSearch()
        }
    }

    var sort: AssetQuery.Sort = .importedNewest {
        didSet {
            guard oldValue != sort else { return }
            restartAssetObservation()
        }
    }

    var selectedAssetIDs: Set<AssetID> = []

    /// Gallery layout, persisted.
    var viewMode: GalleryViewMode = GalleryViewMode(rawValue: UserDefaults.standard.string(forKey: "galleryViewMode") ?? "") ?? .masonry {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: "galleryViewMode") }
    }

    /// Zoom slider: column width (waterfall, grid) or row height (justified), in points.
    var thumbnailEdge: Double = {
        let stored = UserDefaults.standard.double(forKey: "galleryItemSize")
        return stored > 0 ? stored : 220
    }() {
        didSet { UserDefaults.standard.set(thumbnailEdge, forKey: "galleryItemSize") }
    }

    var isInspectorPresented = true

    /// In-app image viewer; `nil` while browsing the gallery.
    private(set) var viewer: ViewerModel?

    enum Sheet: String, Identifiable {
        case batchRename, export, batchTags
        var id: String { rawValue }
    }

    var activeSheet: Sheet?
    /// Opens a window scene by id; set by the main window (AppKit menus have no `openWindow`).
    @ObservationIgnored var openWindowHandler: ((String) -> Void)?
    /// QR / barcode results by asset version (see `detectedCodes(for:)`).
    @ObservationIgnored var codeCache: [String: [DetectedCode]] = [:]
    /// Eagle migration in preparation or progress (Phase 4). Survives switching libraries.
    var eagleImport: EagleImportPlan?

    // MARK: Dropzone & global shortcut

    let dropzone = DropzoneController()
    /// Checks GitHub Releases for new versions (Refbin › Check for Updates…).
    let updates = UpdateController()
    private(set) var dropzoneHotKey: HotKeySpec? = HotKeySpec.load()
    private(set) var hotKeyRegistrationFailed = false

    var errorMessage: String?

    // MARK: History

    /// Recorded batches of changes, newest first (History window).
    var changeSets: [ChangeSet] = []
    /// Newest batch already seen; batches after it get an Edit › Undo entry.
    @ObservationIgnored var lastSeenChangeSetID: Int64?
    /// The main window's undo manager, for ⌘Z.
    @ObservationIgnored weak var undoManager: UndoManager?

    // MARK: Host services (Phase 5 plugin / API boundary)

    let notificationService = LocalNotificationService()
    let commandRegistry = CommandRegistry()
    let plugins = PluginManager()
    let localAPI = LocalAPIController()

    @ObservationIgnored private var assetTask: Task<Void, Never>?
    @ObservationIgnored var libraryTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    // MARK: - Lifecycle

    @ObservationIgnored private var didSetUpGlobalServices = false

    /// Dropzone + global shortcut. Done from `bootstrap()` rather than `init()` because
    /// SwiftUI may construct throwaway `App` values (and thus models) during launch.
    private func setUpGlobalServices() {
        guard !didSetUpGlobalServices else { return }
        didSetUpGlobalServices = true
        dropzone.attach(self)
        GlobalHotKey.shared.action = { [weak self] in self?.dropzone.toggle() }
        hotKeyRegistrationFailed = !GlobalHotKey.shared.register(dropzoneHotKey)
        plugins.attach(self)
        localAPI.attach(self)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Plugin programs must not outlive Refbin.
            ProcessPluginEngine.terminateAllProcesses()
        }
    }

    func setDropzoneHotKey(_ spec: HotKeySpec?) {
        dropzoneHotKey = spec
        HotKeySpec.save(spec)
        hotKeyRegistrationFailed = !GlobalHotKey.shared.register(spec)
    }

    func bootstrap() async {
        setUpGlobalServices()
        guard session == nil else { return }
        registryState = registry.load()
        let target = registryState.libraries.first { $0.id == registryState.lastOpenedID }
            ?? registryState.libraries.first
        if let target {
            await open(target)
        }
    }

    func open(_ descriptor: LibraryDescriptor) async {
        await closeCurrentLibrary()
        do {
            let resolved = try LibraryRegistry.resolveRoot(of: descriptor)
            let effective = resolved.updated ?? descriptor
            let session = try LibrarySession(descriptor: effective, rootURL: resolved.url, analyzer: analyzer)
            session.thumbnails.setDiskCacheLimit(Self.thumbnailCacheLimitBytes)
            self.session = session
            remember(effective, makeCurrent: true)
            sidebarSelection = .all
            startLibraryObservation(session)
            startHistoryObservation(session)
            restartAssetObservation()
            await session.start()
        } catch {
            present(error)
        }
    }

    private func closeCurrentLibrary() async {
        closeViewer()
        activeSheet = nil
        assetTask?.cancel()
        libraryTasks.forEach { $0.cancel() }
        libraryTasks = []
        assets = []
        folders = []
        smartFolders = []
        tagCatalog = TagCatalog()
        analysisSettings = AnalysisSettings()
        thumbnailCacheUsage = nil
        isBackgroundWorkPaused = false
        resetHistory()
        quickFilter = QuickFilter()
        similarityTarget = nil
        summary = LibrarySummary()
        selectedAssetIDs = []
        if let session {
            self.session = nil
            await session.stop()
        }
    }

    private func remember(_ descriptor: LibraryDescriptor, makeCurrent: Bool) {
        if let index = registryState.libraries.firstIndex(where: { $0.id == descriptor.id }) {
            registryState.libraries[index] = descriptor
        } else {
            registryState.libraries.append(descriptor)
        }
        if makeCurrent { registryState.lastOpenedID = descriptor.id }
        do {
            try registry.save(registryState)
        } catch {
            present(error)
        }
    }

    func removeFromList(_ descriptor: LibraryDescriptor) async {
        if descriptor.id == currentDescriptor?.id {
            await closeCurrentLibrary()
        }
        registryState.libraries.removeAll { $0.id == descriptor.id }
        if registryState.lastOpenedID == descriptor.id {
            registryState.lastOpenedID = nil
        }
        try? registry.save(registryState)
    }

    // MARK: - Observation

    private func startLibraryObservation(_ session: LibrarySession) {
        libraryTasks.append(Task { [weak self] in
            do {
                for try await settings in session.observeAnalysisSettings() {
                    self?.analysisSettings = settings
                }
            } catch {
                self?.present(error)
            }
        })
        libraryTasks.append(Task { [weak self] in
            do {
                for try await tree in session.observeFolderTree() {
                    self?.folders = tree
                }
            } catch {
                self?.present(error)
            }
        })
        libraryTasks.append(Task { [weak self] in
            do {
                for try await summary in session.observeSummary() {
                    self?.summary = summary
                }
            } catch {
                self?.present(error)
            }
        })
        libraryTasks.append(Task { [weak self] in
            do {
                for try await folders in session.observeSmartFolders() {
                    guard let self else { return }
                    self.smartFolders = folders
                    if case let .smartFolder(id) = self.sidebarSelection, !folders.contains(where: { $0.id == id }) {
                        self.sidebarSelection = .all
                    }
                }
            } catch {
                self?.present(error)
            }
        })
        libraryTasks.append(Task { [weak self] in
            do {
                for try await catalog in session.observeTagCatalog() {
                    guard let self else { return }
                    self.tagCatalog = catalog
                    // Forget filter choices for tags or groups that no longer exist.
                    let tagIDs = Set(catalog.tags.compactMap(\.tag.id)), groupIDs = Set(catalog.groups.compactMap(\.id))
                    if !self.quickFilter.tagIDs.isSubset(of: tagIDs) { self.quickFilter.tagIDs.formIntersection(tagIDs) }
                    if !self.quickFilter.tagGroupIDs.isSubset(of: groupIDs) { self.quickFilter.tagGroupIDs.formIntersection(groupIDs) }
                }
            } catch {
                self?.present(error)
            }
        })
    }

    var currentQuery: AssetQuery {
        let scope: AssetQuery.Scope = switch sidebarSelection ?? .all {
        case .all: .all
        case .untagged: .untagged
        case .trash: .trash
        case .duplicates: .all // the duplicates view has its own data
        case let .folder(id): .folder(id, includeSubfolders: true)
        case let .smartFolder(id): .smartFolder(id)
        }
        return AssetQuery(
            scope: scope,
            text: searchText,
            sort: sort,
            filter: quickFilter.assetFilter,
            similarity: similarityTarget?.similarity)
    }

    var isShowingDuplicates: Bool { sidebarSelection == .duplicates }

    private func restartAssetObservation() {
        assetTask?.cancel()
        guard let session else { return }
        let query = currentQuery
        assetTask = Task { [weak self] in
            do {
                for try await assets in session.observeAssets(matching: query) {
                    guard let self else { return }
                    self.assets = assets
                    self.syncViewerWithAssets()
                    // Drop selections that are no longer visible.
                    let visible = Set(assets.compactMap(\.id))
                    if !self.selectedAssetIDs.isSubset(of: visible) {
                        self.selectedAssetIDs.formIntersection(visible)
                    }
                }
            } catch is CancellationError {
            } catch {
                self?.present(error)
            }
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.restartAssetObservation()
        }
    }

    // MARK: - Selection helpers

    var selectedAssets: [Asset] { orderedSelectedAssets }

    /// Selected assets in gallery order (batch operations number them in this order).
    var orderedSelectedAssets: [Asset] {
        assets.filter { $0.id.map(selectedAssetIDs.contains) ?? false }
    }

    var isShowingTrash: Bool { sidebarSelection == .trash }

    /// Folder that imports and "New Folder" target.
    var targetFolderID: FolderID? {
        if case let .folder(id) = sidebarSelection { return id }
        return nil
    }

    var targetFolderName: String? {
        guard let id = targetFolderID else { return nil }
        func find(_ nodes: [FolderNode]) -> String? {
            for node in nodes {
                if node.id == id { return node.folder.name }
                if let found = find(node.children ?? []) { return found }
            }
            return nil
        }
        return find(folders)
    }

    // MARK: - Viewer

    func openViewer(at id: AssetID) {
        guard let session, let index = assets.firstIndex(where: { $0.id == id }) else { return }
        selectedAssetIDs = [id]
        if let viewer {
            viewer.show(assets[index], index: index, total: assets.count)
        } else {
            viewer = ViewerModel(asset: assets[index], index: index, total: assets.count, session: session)
        }
    }

    func stepViewer(by delta: Int) {
        guard let viewer else { return }
        let index = viewer.index + delta
        guard assets.indices.contains(index), let id = assets[index].id else { return }
        openViewer(at: id)
    }

    func closeViewer() {
        viewer?.tearDown()
        viewer = nil
    }

    /// Keeps the viewer pointing at the right asset as the gallery list changes.
    private func syncViewerWithAssets() {
        guard let viewer, let id = viewer.asset.id else { return }
        if let index = assets.firstIndex(where: { $0.id == id }) {
            viewer.show(assets[index], index: index, total: assets.count)
        } else {
            closeViewer()
        }
    }

    // MARK: - Library actions

    func mountFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Mount")
        panel.message = String(localized: "Choose a folder to browse in place. Refbin will not move or copy its files.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let descriptor = try LibraryRegistry.mountFolder(url)
            Task { await open(descriptor) }
        } catch {
            present(error)
        }
    }

    func createManagedLibrary() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "My Library")
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Create")
        panel.message = String(localized: "Refbin will copy imported files into this new library folder.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let descriptor = try LibraryRegistry.createManagedLibrary(at: url)
            Task { await open(descriptor) }
        } catch {
            present(error)
        }
    }

    func openManagedLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Open")
        panel.message = String(localized: "Choose an existing Refbin managed library folder.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let descriptor = try LibraryRegistry.openManagedLibrary(at: url)
            Task { await open(descriptor) }
        } catch {
            present(error)
        }
    }

    // MARK: - Content actions

    func importWithPanel() {
        guard session != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Import")
        guard panel.runModal() == .OK else { return }
        importItems(panel.urls)
    }

    /// Imports whatever a drag or paste carried (files, browser images, raw image data).
    func importPayload(_ payload: DropPayload) {
        guard let session else { return }
        let folder = targetFolderID
        Task {
            do {
                let result = try await DropImporter.perform(payload, session: session, folder: folder)
                if !result.failures.isEmpty {
                    errorMessage = String(localized: "\(result.failures.count) items could not be imported.")
                }
            } catch {
                present(error)
            }
        }
    }

    /// ⌘V in the main window: what the clipboard holds goes into the current folder.
    var canPasteIntoLibrary: Bool {
        session != nil && !isShowingTrash && !isShowingDuplicates && viewer == nil
            && DropImporter.canImport(from: .general)
    }

    func pasteIntoLibrary() {
        guard canPasteIntoLibrary else { return }
        importFromClipboard()
    }

    func importFromClipboard() {
        guard session != nil else { return }
        guard let payload = DropImporter.payload(from: .general) else {
            errorMessage = String(localized: "The clipboard has no images or files to import.")
            return
        }
        importPayload(payload)
    }

    // MARK: - Batch

    func batchRename(template: RenameTemplate) async {
        guard let session else { return }
        let ids = orderedSelectedAssets.compactMap(\.id)
        do {
            let result = try await session.batchRename(ids, template: template)
            await session.rescan()
            if !result.failures.isEmpty {
                errorMessage = String(localized: "\(result.failures.count) items could not be renamed.")
            }
        } catch {
            present(error)
        }
    }

    func export(options: ExportOptions, to directory: URL, progress: @escaping @Sendable (Int, Int) -> Void) async -> ExportResult? {
        guard let session else { return nil }
        let ids = orderedSelectedAssets.compactMap(\.id)
        do {
            return try await session.export(ids, options: options, to: directory, progress: progress)
        } catch {
            present(error)
            return nil
        }
    }

    /// Original and predicted size of exporting the selection (a few items are encoded in memory).
    func exportEstimate(options: ExportOptions) async -> ExportEstimate? {
        guard let session else { return nil }
        let sources = orderedSelectedAssets.map { (url: session.fileURL(for: $0), bytes: $0.fileSize) }
        return await ImageExporter.estimate(sources, options: options)
    }

    func importItems(_ urls: [URL]) {
        guard let session, !urls.isEmpty else { return }
        let folder = targetFolderID
        Task {
            do {
                let result = try await session.importItems(at: urls, into: folder)
                if !result.failures.isEmpty {
                    errorMessage = String(localized: "\(result.failures.count) items could not be imported.")
                }
            } catch {
                present(error)
            }
        }
    }

    func createFolder(named name: String) {
        guard let session else { return }
        let parent = targetFolderID
        Task {
            do {
                let folder = try await session.createFolder(named: name, parent: parent)
                if let id = folder.id { sidebarSelection = .folder(id) }
            } catch {
                present(error)
            }
        }
    }

    func moveSelectionToTrash() {
        perform { session, ids in try await session.moveToTrash(ids) }
    }

    func restoreSelection() {
        perform { session, ids in try await session.restoreFromTrash(ids) }
    }

    func emptyTrash() {
        guard let session else { return }
        Task {
            do {
                _ = try await session.emptyTrash()
            } catch {
                present(error)
            }
        }
    }

    func setRating(_ rating: Int) {
        perform { session, ids in try await session.update(ids, with: AssetChange(rating: rating)) }
    }

    func update(_ id: AssetID, with change: AssetChange) {
        guard let session else { return }
        Task {
            do {
                try await session.update([id], with: change)
            } catch {
                present(error)
            }
        }
    }

    func setTags(_ names: [String], for id: AssetID) {
        guard let session else { return }
        Task {
            do {
                try await session.setTags(names, for: [id])
            } catch {
                present(error)
            }
        }
    }

    func revealSelectionInFinder() {
        guard let session else { return }
        let urls = selectedAssets.map(session.fileURL(for:))
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openSelection() {
        guard let session else { return }
        for asset in selectedAssets {
            NSWorkspace.shared.open(session.fileURL(for: asset))
        }
    }

    private func perform(_ action: @escaping @Sendable (LibrarySession, [AssetID]) async throws -> Void) {
        guard let session else { return }
        let ids = Array(selectedAssetIDs)
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await action(session, ids)
            } catch {
                present(error)
            }
        }
    }

    func present(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
