import AppKit
import RefbinCore
import SwiftUI

/// Three-column layout: sidebar · gallery · inspector.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager
    /// Toolbar widths derived from the detail column (gallery and inspector), the toolbar's
    /// room after the sidebar. Stepped, so a window resize only touches the toolbar a few
    /// times instead of on every animation frame.
    @State private var toolbarBudget = ToolbarBudget(width: 1128)

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            Group {
                if model.session == nil {
                    WelcomeView()
                } else {
                    ZStack {
                        // The gallery stays alive under the viewer so its scroll position survives.
                        Group {
                            if model.isShowingDuplicates {
                                DuplicatesView()
                            } else {
                                VStack(spacing: 0) {
                                    if model.isFilterBarVisible || model.quickFilter.isActive || model.similarityTarget != nil {
                                        FilterBar()
                                    }
                                    GalleryContainer()
                                }
                            }
                        }
                        .opacity(model.viewer == nil ? 1 : 0)
                        .allowsHitTesting(model.viewer == nil)
                        if let viewer = model.viewer {
                            ImageViewer(viewer: viewer)
                                .id(ObjectIdentifier(viewer))
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: model.viewer == nil)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                PluginActivityOverlay()
            }
            .overlay(alignment: .top) {
                if model.isCommandPalettePresented {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.12)
                            .ignoresSafeArea()
                            .onTapGesture { model.isCommandPalettePresented = false }
                        CommandPaletteView()
                            .padding(.top, 56)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
            }
            .animation(.easeOut(duration: 0.12), value: model.isCommandPalettePresented)
            .inspector(isPresented: $model.isInspectorPresented) {
                InspectorView()
                    .inspectorColumnWidth(min: 240, ideal: 280, max: 400)
            }
            .onGeometryChange(for: ToolbarBudget.self, of: {
                ToolbarBudget(width: $0.size.width)
            }) {
                toolbarBudget = $0
                #if DEBUG
                PerfProbe.budgetChanges += 1
                #endif
            }
            .background(WindowChromeTuner(budget: toolbarBudget))
        }
        .modifier(LibraryTitle(title: model.viewTitle, subtitle: subtitle,
                               windowTitle: model.currentDescriptor?.name ?? String(localized: "Refbin")))
        .toolbar { toolbarContent }
        .onAppear {
            model.openWindowHandler = { [openWindow] in openWindow(id: $0) }
            model.undoManager = undoManager
            model.updates.presentWindow = { [openWindow] in openWindow(id: UpdateView.windowID) }
            model.updates.start()
            #if DEBUG
            PerfProbe.toggleInspectorAction = { [model] in model.isInspectorPresented.toggle() }
            PerfProbe.isInspectorPresented = { [model] in model.isInspectorPresented }
            #endif
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .batchRename: BatchRenameSheet()
            case .export: ExportSheet()
            case .batchTags: BatchTagSheet()
            }
        }
        .sheet(item: $model.eagleImport) { plan in
            EagleImportSheet(plan: plan)
        }
        .sheet(item: $model.smartFolderDraft) { draft in
            SmartFolderEditor(folder: draft)
        }
        .sheet(isPresented: $model.isTagManagerPresented) {
            TagManager()
        }
        .sheet(item: Binding(get: { model.plugins.approval }, set: { if $0 == nil { model.plugins.resolveApproval(false) } })) { request in
            PluginApprovalSheet(request: request)
        }
        .sheet(item: Binding(get: { model.plugins.panel }, set: { if $0 == nil { model.plugins.dismissPanel() } })) { state in
            PluginPanelSheet(state: state)
        }
        .alert(
            Text("Something went wrong"),
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            ),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(model.errorMessage ?? "") }
        )
    }

    private var subtitle: String {
        guard model.session != nil else { return "" }
        return String(localized: "\(model.assets.count) items")
    }

    /// Display on the left, tools on the right. Left, after the title: layout and thumbnail
    /// size. Right: Import · sort and filter · search · inspector toggle (far right,
    /// mirroring the sidebar toggle on the far left). Each control is its own item, so
    /// none of them share one oversized capsule.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        leadingToolbarContent

        ToolbarItem {
            Button {
                model.importWithPanel()
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help(Text("Import files into the current folder"))
            .disabled(model.session == nil)
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        ToolbarItem {
            Menu {
                Picker(selection: Bindable(model).sort) {
                    ForEach(AssetQuery.Sort.allCases, id: \.self) { sort in
                        Text(sort.localizedName).tag(sort)
                    }
                } label: {
                    Text("Sort By")
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .help(Text("Sort"))
            .disabled(model.similarityTarget != nil || model.isShowingDuplicates)
        }

        ToolbarItem {
            Button {
                model.isFilterBarVisible.toggle()
            } label: {
                Label("Filter", systemImage: model.quickFilter.isActive
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .help(Text("Show or hide the filter bar: colors, rating, tags, format, notes and source"))
            .disabled(model.session == nil || model.isShowingDuplicates)
        }

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        trailingToolbarContent
    }

    /// Library title, then layout picker and thumbnail size. Leading ("navigation") items
    /// come before the system title, so on macOS 26 and later the title is drawn here instead
    /// (earlier systems keep the system title after these controls).
    @ToolbarContentBuilder
    private var leadingToolbarContent: some ToolbarContent {
        if #available(macOS 26.0, *), toolbarBudget.showsTitle {
            ToolbarItem(placement: .navigation) {
                ToolbarTitle(title: model.viewTitle, subtitle: subtitle,
                             maxWidth: toolbarBudget.titleMaxWidth)
            }
            .standaloneToolbarItem()
        }

        ToolbarItem(placement: .navigation) {
            Picker(selection: Bindable(model).viewMode) {
                ForEach(GalleryViewMode.allCases, id: \.self) { mode in
                    Label {
                        Text(verbatim: mode.localizedName)
                    } icon: {
                        Image(systemName: mode.systemImage)
                    }
                    .tag(mode)
                }
            } label: {
                Text("View")
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .controlSize(.regular)
            .fixedSize()
            .help(Text("Layout: waterfall, justified, grid or list"))
        }

        ToolbarItem(placement: .navigation) {
            Slider(value: Bindable(model).thumbnailEdge, in: 100...480) {
                Text("Thumbnail size")
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: toolbarBudget.sliderWidth)
            .padding(.horizontal, 4) // its track has no capsule: keep it off the neighbours
            .help(Text("Thumbnail size"))
            .disabled(model.viewMode == .list || model.viewer != nil)
        }
        .standaloneToolbarItem()
    }

    /// Search · inspector toggle.
    @ToolbarContentBuilder
    private var trailingToolbarContent: some ToolbarContent {
        ToolbarItem {
            ImageSearchField(
                text: Bindable(model).searchText,
                prompt: String(localized: "Search, or drop an image"),
                focusRequest: model.searchFocusRequest,
                onImageFile: { model.searchSimilar(toFileAt: $0) },
                onImageData: { model.searchSimilar(toImageData: $0) })
            .frame(width: toolbarBudget.searchWidth)
            .modifier(ToolbarSearchCapsule())
            .disabled(model.session == nil)
        }
        .standaloneToolbarItem()

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
        }

        ToolbarItem {
            Button {
                model.isInspectorPresented.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help(Text("Show or hide the inspector"))
        }
    }
}

/// NSToolbar gives each item its ideal width and moves what doesn't fit into the overflow
/// menu ("»"), so the flexible pieces are sized from the width the toolbar has beside the
/// sidebar. Measured on macOS 26 (1100–1720 pt windows, 200–360 pt sidebars): the fixed items
/// plus the minimum gap AppKit keeps for the (empty) system title take 611 pt; that gap alone
/// is about 160 pt. When space runs short, in order: the title truncates and the search field
/// narrows to 130 pt, then the slider narrows, then the title is dropped (the sidebar still
/// shows the library name).
struct ToolbarBudget: Equatable {
    /// Every item except the title and the search field, plus the minimum title gap.
    static let fixedWidth: CGFloat = 611
    /// Kept free so rounding, a longer localisation or a wider control never tips an item over.
    static let safetyMargin: CGFloat = 20
    /// Padding the title and search items add around their content.
    static let titlePadding: CGFloat = 12
    static let searchPadding: CGFloat = 8
    /// Same range as `ImageSearchField.minWidth...maxWidth`.
    static let searchRange: ClosedRange<CGFloat> = 130...220
    static let titleRange: ClosedRange<CGFloat> = 48...220
    static let sliderWidths: (regular: CGFloat, compact: CGFloat) = (84, 60)
    /// Widths change in steps of this size, so a resize re-lays out the toolbar a few times
    /// instead of on every frame.
    static let step: CGFloat = 10

    let searchWidth: CGFloat
    /// Long library names truncate instead of pushing the controls after them.
    let titleMaxWidth: CGFloat
    let showsTitle: Bool
    let sliderWidth: CGFloat

    init(width: CGFloat) {
        func down(_ value: CGFloat) -> CGFloat { (value / Self.step).rounded(.down) * Self.step }
        var available = width - Self.fixedWidth - Self.safetyMargin
        let minimumSearch = Self.searchRange.lowerBound + Self.searchPadding
        let minimumTitle = Self.titleRange.lowerBound + Self.titlePadding
        var sliderWidth = Self.sliderWidths.regular
        if available < minimumSearch + minimumTitle {
            sliderWidth = Self.sliderWidths.compact
            available += Self.sliderWidths.regular - Self.sliderWidths.compact
        }
        showsTitle = available >= minimumSearch + minimumTitle
        self.sliderWidth = sliderWidth
        guard showsTitle else {
            searchWidth = Self.searchRange.lowerBound
            titleMaxWidth = Self.titleRange.lowerBound
            return
        }
        // Share what is left over the minimums: the search field first, then the title.
        let extra = available - minimumSearch - minimumTitle
        let searchExtra = min(Self.searchRange.upperBound - Self.searchRange.lowerBound, down(extra * 0.5))
        let titleExtra = min(Self.titleRange.upperBound - Self.titleRange.lowerBound, down(extra - searchExtra))
        let searchBonus = min(Self.searchRange.upperBound - Self.searchRange.lowerBound - searchExtra,
                              down(extra - searchExtra - titleExtra))
        searchWidth = Self.searchRange.lowerBound + searchExtra + max(0, searchBonus)
        titleMaxWidth = Self.titleRange.lowerBound + titleExtra
    }
}

/// Library name and item count on one line each; long names truncate instead of pushing
/// the controls that follow.
private struct ToolbarTitle: View {
    let title: String
    let subtitle: String
    let maxWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .padding(.horizontal, 6)
        .help(Text(verbatim: title))
    }
}

/// macOS 26 lays the toolbar out around the system title: leading items, title, then a
/// flexible gap before the other items (`ToolbarSpacer` and AppKit flexible spaces are not
/// honoured here, and removing the title removes the gap). So the system title stays but is
/// left empty, and `ToolbarTitle` shows the library ahead of the layout controls.
private struct LibraryTitle: ViewModifier {
    /// The current view (All Items, a folder…); the library name is on the sidebar card.
    let title: String
    let subtitle: String
    /// The library name, for the Window menu and VoiceOver.
    let windowTitle: String

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .navigationTitle(Text(verbatim: ""))
                .background(WindowTitleSetter(title: windowTitle))
        } else {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
    }
}

/// Names the window in the Window menu and for VoiceOver while its title is blank (setting
/// `NSWindow.title` would draw the system title in the toolbar again).
private struct WindowTitleSetter: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        let title = title
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            window.setAccessibilityTitle(title)
            if !window.isExcludedFromWindowsMenu {
                NSApp.changeWindowsItem(window, title: title, filename: false)
            }
        }
    }
}

/// AppKit details SwiftUI has no API for, re-applied when the toolbar budget changes (in case
/// SwiftUI rebuilt the items):
/// - If the toolbar still runs out of room, NSToolbar overflows low-priority items first: keep
///   the search field and the inspector toggle (the far-right item) out of the "»" menu, so it
///   never holds that toggle on its own.
/// - The inspector opens by narrowing the gallery inside the window. Its split item otherwise
///   keeps the gallery's width and widens the split view (normally growing the window); a
///   window that can't grow then draws the content past its edge and snaps back when the
///   animation ends, which shows as a flash.
private struct WindowChromeTuner: NSViewRepresentable {
    /// Wide enough for every toolbar item beside a sidebar of any width and an open
    /// inspector (see `ToolbarBudget`). An Auto Layout constraint on the window's content view
    /// rather than a SwiftUI frame: SwiftUI turns a minimum on the root (or the detail column)
    /// into a minimum for the gallery while the inspector animates open, so the inspector
    /// pushed the content past the window edge and snapped back; and it overwrites the
    /// window's own `contentMinSize` from the content on every layout.
    static let minimumSize = NSSize(width: 1100, height: 560)
    static let minimumSizeIdentifier = "RefbinMinimumWindowSize"

    let budget: ToolbarBudget

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            if let content = window.contentView {
                if !content.constraints.contains(where: { $0.identifier == Self.minimumSizeIdentifier }) {
                    let width = content.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumSize.width)
                    let height = content.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumSize.height)
                    for constraint in [width, height] {
                        constraint.identifier = Self.minimumSizeIdentifier
                        constraint.isActive = true
                    }
                }
                for split in content.allSubviews(of: NSSplitView.self) {
                    guard let controller = split.delegate as? NSSplitViewController else { continue }
                    for item in controller.splitViewItems
                    where item.behavior == .inspector && item.collapseBehavior != .preferResizingSiblingsWithFixedSplitView {
                        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
                    }
                }
            }
            guard let toolbar = window.toolbar else { return }
            let inspector = String(localized: "Inspector")
            for item in toolbar.items where item.visibilityPriority != .high {
                if item.label == inspector || item.view?.firstSubview(of: NSSearchField.self) != nil {
                    item.visibilityPriority = .high
                }
            }
        }
    }
}

extension NSView {
    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for sub in subviews {
            if let match = sub as? T { return match }
            if let match = sub.firstSubview(of: type) { return match }
        }
        return nil
    }

    func allSubviews<T: NSView>(of type: T.Type) -> [T] {
        subviews.flatMap { sub -> [T] in
            let own: [T] = (sub as? T).map { [$0] } ?? []
            return own + sub.allSubviews(of: type)
        }
    }
}

extension ToolbarContent {
    /// On macOS 26 and later, adjacent toolbar items share one glass capsule. The slider and
    /// the search field draw their own track and bezel, so they stand on their own instead of
    /// joining the buttons next to them.
    @ToolbarContentBuilder
    func standaloneToolbarItem() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// Outside the shared glass, the toolbar draws NSSearchField without a bezel on macOS 26
/// and later; give it a capsule of its own so it still reads as a field.
private struct ToolbarSearchCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .glassEffect(.regular, in: .capsule)
        } else {
            content
        }
    }
}

/// Gallery plus its empty / trash states.
struct GalleryContainer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if let session = model.session {
                GalleryView(
                    assets: model.assets,
                    thumbnails: session.thumbnails,
                    mode: model.viewMode,
                    itemSize: model.thumbnailEdge,
                    selection: Bindable(model).selectedAssetIDs,
                    isTrash: model.isShowingTrash,
                    actions: GalleryActions(model: model)
                )
            }
            if model.assets.isEmpty {
                // Lets drops fall through to the collection view underneath.
                emptyState
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isShowingTrash && !model.assets.isEmpty {
                HStack {
                    Text("Items in Trash are hidden from the library. Emptying Trash moves their files to the Finder Trash.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Empty Trash", role: .destructive) { model.emptyTrash() }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.searchText.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else if model.isShowingTrash {
            ContentUnavailableView("Trash Is Empty", systemImage: "trash")
        } else {
            ContentUnavailableView {
                Label("No Items", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Drag images here or use Import to add them.")
            }
        }
    }
}

extension AppModel {
    /// Title of the content area: the sidebar item being shown. The library's own name is
    /// on the switcher card at the top of the sidebar, so it isn't repeated here.
    var viewTitle: String {
        guard session != nil else { return String(localized: "Refbin") }
        switch sidebarSelection {
        case .all, nil: return String(localized: "All Items")
        case .untagged: return String(localized: "Untagged")
        case .duplicates: return String(localized: "Duplicates")
        case .trash: return String(localized: "Trash")
        case .smartFolder(let id):
            return smartFolders.first { $0.id == id }?.name ?? String(localized: "All Items")
        case .folder(let id):
            func find(_ nodes: [FolderNode]) -> String? {
                for node in nodes {
                    if node.id == id { return node.folder.name }
                    if let name = find(node.children ?? []) { return name }
                }
                return nil
            }
            return find(folders) ?? String(localized: "All Items")
        }
    }
}
