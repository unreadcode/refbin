import AppKit
import Quartz
import RefbinCore
import SwiftUI

/// Actions the gallery can trigger, decoupled from `AppModel`.
@MainActor
struct GalleryActions {
    var openInViewer: (AssetID) -> Void
    var openWithDefaultApp: () -> Void
    var revealInFinder: () -> Void
    var moveToTrash: () -> Void
    var restore: () -> Void
    var batchRename: () -> Void
    var export: () -> Void
    var importPayload: (DropPayload) -> Void
    var findSimilar: (AssetID) -> Void
    var analyze: () -> Void
    var selectionNeedsAnalysis: () -> Bool
    var editTags: () -> Void
    var tagByOrientation: () -> Void
    var paletteBoard: () -> Void
    var copySubject: () -> Void
    var saveSubjects: () -> Void
    var canRemoveBackground: () -> Bool
    var pluginCommands: () -> [PluginManager.CommandRef]
    var runPluginCommand: (PluginManager.CommandRef) -> Void
    var canPaste: () -> Bool
    var paste: () -> Void

    init(model: AppModel) {
        openInViewer = { model.openViewer(at: $0) }
        openWithDefaultApp = model.openSelection
        revealInFinder = model.revealSelectionInFinder
        moveToTrash = model.moveSelectionToTrash
        restore = model.restoreSelection
        batchRename = { model.activeSheet = .batchRename }
        export = { model.activeSheet = .export }
        importPayload = model.importPayload
        findSimilar = { model.findSimilar(to: $0) }
        analyze = model.analyzeSelection
        selectionNeedsAnalysis = { model.selectionNeedsAnalysis }
        editTags = model.editSelectionTags
        tagByOrientation = model.tagSelectionByOrientation
        paletteBoard = model.openPaletteBoard
        copySubject = model.copySubjectOfSelection
        saveSubjects = model.saveSubjectsOfSelection
        canRemoveBackground = { model.canRemoveBackground }
        pluginCommands = { model.plugins.commands(for: .gallery) }
        runPluginCommand = { model.plugins.run($0) }
        canPaste = { model.canPasteIntoLibrary }
        paste = model.pasteIntoLibrary
    }
}

/// `NSCollectionView` gallery with masonry / justified / grid / list layouts.
struct GalleryView: NSViewRepresentable {
    let assets: [Asset]
    let thumbnails: ThumbnailService
    let mode: GalleryViewMode
    let itemSize: Double
    @Binding var selection: Set<AssetID>
    let isTrash: Bool
    let actions: GalleryActions

    static let captionHeight: CGFloat = 34

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let collectionView = GalleryCollectionView()
        collectionView.collectionViewLayout = GalleryLayout()
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(GalleryCardItem.self, forItemWithIdentifier: GalleryCardItem.identifier)
        collectionView.register(GalleryListItem.self, forItemWithIdentifier: GalleryListItem.identifier)
        collectionView.registerForDraggedTypes(DropImporter.acceptedTypes)
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.setDraggingSourceOperationMask([], forLocal: true)

        let scrollView = OverlayScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = true

        context.coordinator.attach(collectionView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(with: self)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate,
        QLPreviewPanelDataSource, QLPreviewPanelDelegate {
        private(set) weak var collectionView: GalleryCollectionView?
        private var parent: GalleryView?
        var actions: GalleryActions? { parent?.actions }
        private(set) var orderedIDs: [AssetID] = []
        private var indexByID: [AssetID: Int] = [:]
        private var assets: [Asset] = []
        private var isSyncingSelection = false
        /// Most recently focused item: keyboard navigation and Quick Look start here.
        private(set) var focusIndex: Int?

        private var layout: GalleryLayout? { collectionView?.collectionViewLayout as? GalleryLayout }
        private var scale: CGFloat { collectionView?.window?.backingScaleFactor ?? 2 }

        func attach(_ collectionView: GalleryCollectionView) {
            self.collectionView = collectionView
            collectionView.dataSource = self
            collectionView.delegate = self
            collectionView.coordinator = self
            layout?.onWidthChange = { [weak self] in self?.widthDidChange() }
        }

        // MARK: Window resize

        /// True while the gallery's width is changing (live resize, zoom animation, columns
        /// toggling). New cards then reuse thumbnails already in memory instead of decoding
        /// sharper sizes on every frame; visible cards are refreshed once it settles.
        private(set) var isResizing = false
        private var settleWork: DispatchWorkItem?

        func widthDidChange() {
            isResizing = true
            scheduleSettle(after: 0.25)
        }

        func liveResizeDidStart() {
            isResizing = true
            settleWork?.cancel()
        }

        func liveResizeDidEnd() {
            scheduleSettle(after: 0)
        }

        private func scheduleSettle(after delay: TimeInterval) {
            settleWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.collectionView?.inLiveResize != true else { return }
                self.isResizing = false
                self.reconfigureVisibleItems()
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        func update(with view: GalleryView) {
            #if DEBUG
            PerfProbe.galleryUpdates += 1
            #endif
            let previous = parent
            parent = view
            guard let collectionView, let layout else { return }

            let metrics = GalleryLayoutEngine.Metrics(
                targetSize: view.itemSize,
                captionHeight: view.mode == .list ? 0 : GalleryView.captionHeight
            )
            let modeChanged = previous?.mode != view.mode
            let sizeChanged = previous?.itemSize != view.itemSize
            let contentChanged = previous?.assets != view.assets
            var idsChanged = false

            if contentChanged {
                assets = view.assets
                let ids = view.assets.compactMap(\.id)
                idsChanged = ids != orderedIDs
                if idsChanged {
                    orderedIDs = ids
                    indexByID = Dictionary(orderedIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                }
                if let focus = focusIndex, focus >= orderedIDs.count { focusIndex = nil }
            }

            if contentChanged || modeChanged || sizeChanged {
                let anchor = sizeChanged && !modeChanged ? scrollAnchor() : nil
                layout.engine = GalleryLayoutEngine(mode: view.mode, metrics: metrics)
                layout.aspectRatios = view.assets.map { CGFloat($0.aspectRatio ?? 1) }
                if idsChanged || modeChanged {
                    collectionView.reloadData()
                } else if contentChanged {
                    // Same items, new fields (indexing fills in sizes and hashes batch by
                    // batch): relayout and refresh the visible cells in place. A reload would
                    // recycle every cell and cancel its thumbnail on each batch, so a large
                    // folder never showed a single thumbnail while it was being indexed.
                    collectionView.layoutSubtreeIfNeeded()
                    reconfigureVisibleItems()
                } else {
                    // Zooming: re-request sharper thumbnails for visible cells only.
                    collectionView.layoutSubtreeIfNeeded()
                    reconfigureVisibleItems()
                }
                if let anchor { restore(anchor) }
                applySelection(view.selection, force: true)
                refreshQuickLookIfVisible()
            } else {
                applySelection(view.selection, force: false)
            }
        }

        // MARK: Zoom anchoring

        private struct ScrollAnchor {
            var index: Int
            var offset: CGFloat
        }

        /// Keeps the item at the top of the viewport in place while the slider changes size.
        private func scrollAnchor() -> ScrollAnchor? {
            guard let collectionView, let layout else { return nil }
            let visible = collectionView.visibleRect
            let candidates = collectionView.indexPathsForVisibleItems().map(\.item).sorted()
            guard let index = candidates.first(where: { (layout.frame(at: $0)?.minY ?? -1) >= visible.minY }) ?? candidates.first,
                  let frame = layout.frame(at: index)
            else { return nil }
            return ScrollAnchor(index: index, offset: frame.minY - visible.minY)
        }

        private func restore(_ anchor: ScrollAnchor) {
            guard let collectionView, let layout, let frame = layout.frame(at: anchor.index),
                  let clipView = collectionView.enclosingScrollView?.contentView
            else { return }
            let maxY = max(0, collectionView.frame.height - clipView.bounds.height)
            let y = min(max(0, frame.minY - anchor.offset), maxY)
            clipView.scroll(to: NSPoint(x: 0, y: y))
            collectionView.enclosingScrollView?.reflectScrolledClipView(clipView)
        }

        private func reconfigureVisibleItems() {
            guard let collectionView else { return }
            for indexPath in collectionView.indexPathsForVisibleItems() {
                if let item = collectionView.item(at: indexPath) {
                    configure(item, at: indexPath.item)
                }
            }
        }

        // MARK: Data source

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            orderedIDs.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let identifier = parent?.mode == .list ? GalleryListItem.identifier : GalleryCardItem.identifier
            let item = collectionView.makeItem(withIdentifier: identifier, for: indexPath)
            configure(item, at: indexPath.item)
            return item
        }

        private func configure(_ item: NSCollectionViewItem, at index: Int) {
            guard let parent, assets.indices.contains(index) else { return }
            let asset = assets[index]
            let frame = layout?.frame(at: index) ?? .zero
            if let card = item as? GalleryCardItem {
                let cardSize = CGSize(width: frame.width, height: max(0, frame.height - GalleryView.captionHeight))
                card.configure(
                    asset: asset, thumbnails: parent.thumbnails, cardSize: cardSize, scale: scale,
                    fill: parent.mode != .grid, captionHeight: GalleryView.captionHeight, deferSharp: isResizing)
            } else if let row = item as? GalleryListItem {
                row.configure(asset: asset, thumbnails: parent.thumbnails, rowHeight: frame.height, scale: scale)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
            // Scrolled out of view: stop decoding.
            (item as? GalleryBaseItem)?.cancelLoading()
        }

        // MARK: Selection

        private func applySelection(_ selection: Set<AssetID>, force: Bool) {
            guard let collectionView else { return }
            let current = selectedIDs()
            guard force || current != selection else { return }
            isSyncingSelection = true
            defer { isSyncingSelection = false }
            collectionView.selectionIndexPaths = Set(selection.compactMap { indexByID[$0] }.map { IndexPath(item: $0, section: 0) })
        }

        private func selectedIDs() -> Set<AssetID> {
            Set(collectionView?.selectionIndexPaths.compactMap { id(at: $0.item) } ?? [])
        }

        private func id(at index: Int) -> AssetID? {
            orderedIDs.indices.contains(index) ? orderedIDs[index] : nil
        }

        private func publishSelection() {
            guard !isSyncingSelection, let parent else { return }
            let ids = selectedIDs()
            if ids != parent.selection {
                parent.selection = ids
            }
            refreshQuickLookIfVisible()
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            if let index = indexPaths.map(\.item).max() { focusIndex = index }
            publishSelection()
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            if let focus = focusIndex, indexPaths.contains(IndexPath(item: focus, section: 0)) {
                focusIndex = collectionView.selectionIndexPaths.map(\.item).max()
            }
            publishSelection()
        }

        /// Arrow-key navigation; `extend` adds to the selection (Shift).
        func move(_ direction: GalleryLayout.NavigationDirection, extend: Bool) {
            guard let collectionView, let layout, !orderedIDs.isEmpty else { return }
            let start = focusIndex ?? collectionView.selectionIndexPaths.map(\.item).max()
            let target: Int?
            if let start {
                target = layout.neighbor(of: start, direction: direction)
            } else {
                target = 0
            }
            guard let target else { return }
            let path = IndexPath(item: target, section: 0)
            focusIndex = target
            if extend {
                collectionView.selectionIndexPaths.insert(path)
            } else {
                collectionView.selectionIndexPaths = [path]
            }
            collectionView.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            if let frame = layout.frame(at: target) {
                collectionView.scrollToVisible(frame.insetBy(dx: 0, dy: -12))
            }
            publishSelection()
        }

        // MARK: Drop to import

        func collectionView(
            _ collectionView: NSCollectionView,
            validateDrop draggingInfo: NSDraggingInfo,
            proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
            dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
        ) -> NSDragOperation {
            guard (draggingInfo.draggingSource as? NSCollectionView) !== collectionView,
                  parent?.isTrash == false
            else { return [] }
            proposedDropOperation.pointee = .before
            return .copy
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            acceptDrop draggingInfo: NSDraggingInfo,
            indexPath: IndexPath,
            dropOperation: NSCollectionView.DropOperation
        ) -> Bool {
            guard let payload = DropImporter.payload(from: draggingInfo.draggingPasteboard) else { return false }
            parent?.actions.importPayload(payload)
            return true
        }

        // MARK: Drag out (original files → Finder, Figma, WeChat, browsers, …)

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
            true
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
            guard let url = fileURL(at: indexPath.item) else { return nil }
            return url as NSURL
        }

        func fileURL(at index: Int) -> URL? {
            guard assets.indices.contains(index), let root = parent?.thumbnails.rootURL else { return nil }
            return root.appendingPathComponent(assets[index].relativePath)
        }

        // MARK: Quick Look

        var quickLookStartIndex: Int {
            focusIndex ?? collectionView?.selectionIndexPaths.map(\.item).min() ?? 0
        }

        func toggleQuickLook() {
            guard let panel = QLPreviewPanel.shared() else { return }
            if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
                panel.orderOut(nil)
            } else if !orderedIDs.isEmpty {
                if collectionView?.selectionIndexPaths.isEmpty == true { move(.right, extend: false) }
                collectionView?.window?.makeFirstResponder(collectionView)
                panel.makeKeyAndOrderFront(nil)
                // The panel finds its controller through the key window's responder chain.
                // If none attached (e.g. the window was not key), drive it directly.
                if panel.dataSource == nil {
                    panel.dataSource = self
                    panel.delegate = self
                    panel.reloadData()
                    panel.currentPreviewItemIndex = quickLookStartIndex
                }
            }
        }

        private func refreshQuickLookIfVisible() {
            guard QLPreviewPanel.sharedPreviewPanelExists(),
                  let panel = QLPreviewPanel.shared(),
                  panel.isVisible,
                  panel.dataSource === self
            else { return }
            panel.reloadData()
            panel.currentPreviewItemIndex = quickLookStartIndex
        }

        nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
            MainActor.assumeIsolated { orderedIDs.count }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
            MainActor.assumeIsolated { fileURL(at: index) as NSURL? }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
            // Delivered on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event = event!
            return MainActor.assumeIsolated {
                guard event.type == .keyDown, let collectionView else { return false }
                // Arrow keys move the gallery selection; the panel follows it.
                switch event.keyCode {
                case 123, 124, 125, 126:
                    collectionView.keyDown(with: event)
                    return true
                default:
                    return false
                }
            }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
            let url = item?.previewItemURL
            return MainActor.assumeIsolated {
                guard let url, let index = index(of: url),
                      let collectionView, let window = collectionView.window,
                      let cell = collectionView.item(at: index)
                else { return .zero }
                let rect = cell.view.convert(cell.view.bounds, to: nil)
                return window.convertToScreen(rect)
            }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
            let url = item?.previewItemURL
            let thumbnail: CGImage? = MainActor.assumeIsolated {
                guard let url, let index = index(of: url),
                      let cell = collectionView?.item(at: index) as? GalleryBaseItem
                else { return nil }
                return cell.thumbnailView.image
            }
            return thumbnail.map { NSImage(cgImage: $0, size: .zero) }
        }

        private func index(of url: URL) -> Int? {
            guard let root = parent?.thumbnails.rootURL,
                  let relative = RefbinPaths.relativePath(of: url, in: root)
            else { return nil }
            return assets.firstIndex { $0.relativePath == relative }
        }

        // MARK: Actions from the collection view

        func openFocusedInViewer() {
            guard let index = focusIndex ?? collectionView?.selectionIndexPaths.map(\.item).min(),
                  let id = id(at: index)
            else { return }
            parent?.actions.openInViewer(id)
        }

        func handleDoubleClick(at point: NSPoint) {
            guard let collectionView, let indexPath = collectionView.indexPathForItem(at: point),
                  let id = id(at: indexPath.item)
            else { return }
            focusIndex = indexPath.item
            parent?.actions.openInViewer(id)
        }

        func handleDeleteKey() {
            guard let parent, !parent.selection.isEmpty, !parent.isTrash else { return }
            parent.actions.moveToTrash()
        }

        /// "Plugins" submenu with every enabled gallery command, grouped by plugin.
        static func pluginMenu(_ actions: GalleryActions) -> NSMenuItem? {
            let refs = actions.pluginCommands()
            guard !refs.isEmpty else { return nil }
            let submenu = NSMenu()
            var order: [String] = []
            let groups = Dictionary(grouping: refs) { ref in
                if !order.contains(ref.plugin.id) { order.append(ref.plugin.id) }
                return ref.plugin.id
            }
            for id in order {
                guard let group = groups[id] else { continue }
                if order.count > 1 { submenu.addItem(.sectionHeader(title: group[0].plugin.name)) }
                for ref in group {
                    submenu.addItem(ClosureMenuItem(title: ref.title) { actions.runPluginCommand(ref) })
                }
            }
            let item = NSMenuItem(title: String(localized: "Plugins"), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
            item.submenu = submenu
            return item
        }

        /// Tools ▸ background removal, Palette Board, Tag by Orientation.
        static func toolsMenu(_ actions: GalleryActions) -> NSMenuItem {
            let submenu = NSMenu()
            let copy = ClosureMenuItem(title: String(localized: "Remove Background and Copy"), action: actions.copySubject)
            let save = ClosureMenuItem(title: String(localized: "Remove Background and Save as PNG"), action: actions.saveSubjects)
            if !actions.canRemoveBackground() {
                copy.action = nil
                save.action = nil
            }
            submenu.addItem(copy)
            submenu.addItem(save)
            submenu.addItem(.separator())
            submenu.addItem(ClosureMenuItem(title: String(localized: "Palette Board"), action: actions.paletteBoard))
            submenu.addItem(ClosureMenuItem(title: String(localized: "Tag by Orientation"), action: actions.tagByOrientation))
            let item = NSMenuItem(title: String(localized: "Tools"), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
            item.submenu = submenu
            return item
        }

        func contextMenu() -> NSMenu? {
            guard let parent, !parent.selection.isEmpty else { return nil }
            let actions = parent.actions
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem(title: String(localized: "Open in Viewer")) { [weak self] in self?.openFocusedInViewer() })
            menu.addItem(ClosureMenuItem(title: String(localized: "Open with Default App"), action: actions.openWithDefaultApp))
            menu.addItem(ClosureMenuItem(title: String(localized: "Quick Look")) { [weak self] in self?.toggleQuickLook() })
            menu.addItem(ClosureMenuItem(title: String(localized: "Reveal in Finder"), action: actions.revealInFinder))
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: String(localized: "Find Similar Images")) { [weak self] in
                guard let self, let index = self.focusIndex ?? self.collectionView?.selectionIndexPaths.map(\.item).min(),
                      let id = self.id(at: index) else { return }
                actions.findSimilar(id)
            })
            menu.addItem(ClosureMenuItem(
                title: actions.selectionNeedsAnalysis() ? String(localized: "Analyze Now") : String(localized: "Analyze Again"),
                action: actions.analyze))
            menu.addItem(.separator())
            if !parent.isTrash {
                menu.addItem(ClosureMenuItem(title: String(localized: "Edit Tags & Rating…"), action: actions.editTags))
                menu.addItem(Self.toolsMenu(actions))
                menu.addItem(.separator())
            }
            menu.addItem(ClosureMenuItem(title: String(localized: "Batch Rename…"), action: actions.batchRename))
            menu.addItem(ClosureMenuItem(title: String(localized: "Export As…"), action: actions.export))
            if !parent.isTrash, let plugins = Self.pluginMenu(actions) {
                menu.addItem(.separator())
                menu.addItem(plugins)
            }
            menu.addItem(.separator())
            if parent.isTrash {
                menu.addItem(ClosureMenuItem(title: String(localized: "Restore"), action: actions.restore))
            } else {
                menu.addItem(ClosureMenuItem(title: String(localized: "Move to Trash"), action: actions.moveToTrash))
            }
            return menu
        }
    }
}

/// Keyboard (Space, arrows, Return, Delete), double-click, context menu and Quick Look control.
final class GalleryCollectionView: NSCollectionView {
    weak var coordinator: GalleryView.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        coordinator?.liveResizeDidStart()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        coordinator?.liveResizeDidEnd()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            coordinator?.handleDoubleClick(at: convert(event.locationInWindow, from: nil))
        }
    }

    override func keyDown(with event: NSEvent) {
        let extend = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: coordinator?.toggleQuickLook() // Space
        case 123: coordinator?.move(.left, extend: extend)
        case 124: coordinator?.move(.right, extend: extend)
        case 125: coordinator?.move(.down, extend: extend)
        case 126: coordinator?.move(.up, extend: extend)
        case 36, 76: coordinator?.openFocusedInViewer() // Return, Enter
        case 51, 117: coordinator?.handleDeleteKey() // Delete, Forward Delete
        default: super.keyDown(with: event)
        }
    }

    /// Edit › Paste (⌘V) while the gallery has focus: import the clipboard.
    @objc func paste(_ sender: Any?) {
        coordinator?.actions?.paste()
    }

    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(paste(_:)) {
            // Menu validation runs on the main thread; anything else just gets "no".
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { coordinator?.actions?.canPaste() ?? false }
        }
        return super.responds(to: selector)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let indexPath = indexPathForItem(at: point), !selectionIndexPaths.contains(indexPath) {
            // Right-clicking an unselected item selects it, as in Finder.
            selectionIndexPaths = [indexPath]
            delegate?.collectionView?(self, didSelectItemsAt: [indexPath])
        }
        return coordinator?.contextMenu()
    }

    // MARK: QLPreviewPanelController

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    // QuickLook calls these on the main thread, but they are declared nonisolated.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = coordinator
            panel.delegate = coordinator
            panel.currentPreviewItemIndex = coordinator?.quickLookStartIndex ?? 0
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

/// Scroll view whose scrollers always float over the content and fade out,
/// regardless of the "Show scroll bars" system setting.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}

/// `NSMenuItem` that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}
