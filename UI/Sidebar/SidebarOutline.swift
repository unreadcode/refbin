import AppKit
import RefbinCore
import SwiftUI

/// What the sidebar list shows, taken from `AppModel` by `SidebarView`.
struct SidebarSnapshot: Equatable {
    var hasLibrary = false
    var summary = LibrarySummary()
    var smartFolders: [SmartFolder] = []
    var folders: [FolderNode] = []
    var analysis = AnalysisSettings()
    var selection: SidebarItem?
    /// Text the folder tree is filtered by; `folders` holds only the matches and the
    /// folders above them.
    var folderFilter = ""
}

/// The sidebar's list: fixed sections, smart folders and the folder tree, in an
/// `NSOutlineView`. A SwiftUI `List` diffs every row on each change, which with thousands of
/// folders (a drive of photo shoots, say) kept the main thread busy for seconds at a time:
/// switching folders and scrolling stalled. An outline view only lays out the rows on screen.
struct SidebarOutline: NSViewRepresentable {
    var snapshot: SidebarSnapshot
    var actions: SidebarActions

    func makeCoordinator() -> SidebarOutlineCoordinator { SidebarOutlineCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = SidebarOutlineView()
        outline.style = .sourceList
        outline.headerView = nil
        outline.floatsGroupRows = false
        outline.allowsEmptySelection = true
        outline.allowsMultipleSelection = false
        outline.rowSizeStyle = .default
        outline.indentationPerLevel = 13
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu
        context.coordinator.outline = outline

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.actions = actions
        context.coordinator.apply(snapshot)
    }
}

/// What the list's rows and menus ask the app to do.
struct SidebarActions {
    var select: (SidebarItem?) -> Void
    var newFolder: () -> Void
    var newSmartFolder: () -> Void
    var editSmartFolder: (SmartFolderID) -> Void
    var deleteSmartFolder: (SmartFolderID) -> Void
    var setAnalysis: (Bool, FolderID) -> Void
    var analyzeNow: (FolderID) -> Void
}

private final class SidebarOutlineView: NSOutlineView {
    /// Right-clicking a row shows its menu without selecting it, like Finder's sidebar.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let node = item(atRow: row) as? SidebarNode, !node.isGroup else { return nil }
        return super.menu(for: event)
    }
}

// MARK: - Nodes

final class SidebarNode: NSObject {
    enum Key: Hashable {
        case group(Int)
        case item(SidebarItem)
    }

    static let libraryGroup = 0, smartGroup = 1, folderGroup = 2

    let key: Key
    var children: [SidebarNode] = []
    var folder: Folder?
    var count: Int?
    var smartFolder: SmartFolder?

    init(_ key: Key) { self.key = key }

    var isGroup: Bool { if case .group = key { true } else { false } }
    var item: SidebarItem? { if case .item(let item) = key { item } else { nil } }

    // NSOutlineView keeps expansion and selection across reloads for equal items.
    override func isEqual(_ object: Any?) -> Bool { (object as? SidebarNode)?.key == key }
    override var hash: Int { key.hashValue }
}

@MainActor
final class SidebarOutlineCoordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var outline: NSOutlineView?
    var actions = SidebarActions(select: { _ in }, newFolder: {}, newSmartFolder: {},
                                 editSmartFolder: { _ in }, deleteSmartFolder: { _ in }, setAnalysis: { _, _ in },
                                 analyzeNow: { _ in })

    private var snapshot = SidebarSnapshot()
    private var structure: [Int] = []
    private var groups: [SidebarNode] = []
    private var nodes: [SidebarNode.Key: SidebarNode] = [:]
    /// Folder id → parent folder id, to reveal a selected folder inside collapsed ones.
    private var parents: [FolderID: FolderID] = [:]
    private var isApplying = false
    private var hasLoaded = false
    private var openedGroups: Set<SidebarNode.Key> = []
    /// Open folders before a filter opened them all, outermost first.
    private var savedExpansion: [SidebarNode.Key] = []

    private func expandedFolderKeys() -> [SidebarNode.Key] {
        guard let outline, let folderGroup = groups.last else { return [] }
        var keys: [SidebarNode.Key] = []
        func walk(_ nodes: [SidebarNode]) {
            for node in nodes where outline.isItemExpanded(node) {
                keys.append(node.key)
                walk(node.children)
            }
        }
        walk(folderGroup.children)
        return keys
    }

    private static let countFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    // MARK: Updates

    func apply(_ new: SidebarSnapshot) {
        guard let outline, new != snapshot || !hasLoaded else { return }
        let old = snapshot
        snapshot = new
        isApplying = true
        defer { isApplying = false }

        let wasFiltering = !old.folderFilter.isEmpty, isFiltering = !new.folderFilter.isEmpty
        if isFiltering && !wasFiltering {
            savedExpansion = expandedFolderKeys()
        }
        let newStructure = Self.structure(of: new)
        if !hasLoaded || newStructure != structure || isFiltering != wasFiltering {
            structure = newStructure
            rebuild()
            outline.reloadData()
            // Groups start open; the library may open after the first update.
            for group in groups where !openedGroups.contains(group.key) {
                outline.expandItem(group)
                openedGroups.insert(group.key)
            }
            hasLoaded = true
            if let folderGroup = groups.last, isFiltering {
                // Show every match: open the whole filtered tree.
                outline.expandItem(folderGroup, expandChildren: true)
            } else if wasFiltering, let folderGroup = groups.last {
                outline.collapseItem(folderGroup, collapseChildren: true)
                outline.expandItem(folderGroup)
                for key in savedExpansion { if let node = nodes[key] { outline.expandItem(node) } }
                savedExpansion = []
            }
        } else {
            refreshFields()
            // Only rows on screen have views; the rest are configured when they scroll in.
            let visible = outline.rows(in: outline.visibleRect)
            for row in visible.lowerBound..<visible.upperBound {
                guard let node = outline.item(atRow: row) as? SidebarNode,
                      let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell
                else { continue }
                configure(cell, for: node)
            }
        }

        if selectedItem != new.selection { select(new.selection) }
    }

    /// Changes here need a reload; anything else only changes what rows show.
    private static func structure(of snapshot: SidebarSnapshot) -> [Int] {
        guard snapshot.hasLibrary else { return [] }
        var ids: [Int] = [1]
        ids += snapshot.smartFolders.map { Int($0.id ?? 0) }
        ids.append(-1)
        func walk(_ nodes: [FolderNode]) {
            for node in nodes {
                ids.append(Int(node.id))
                if let children = node.children {
                    ids.append(-2)
                    walk(children)
                    ids.append(-3)
                }
            }
        }
        walk(snapshot.folders)
        return ids
    }

    private func node(_ key: SidebarNode.Key) -> SidebarNode {
        if let existing = nodes[key] { return existing }
        let node = SidebarNode(key)
        nodes[key] = node
        return node
    }

    private func rebuild() {
        var used: [SidebarNode.Key: SidebarNode] = [:]
        func take(_ key: SidebarNode.Key) -> SidebarNode {
            let node = node(key)
            used[key] = node
            return node
        }
        parents = [:]
        guard snapshot.hasLibrary else {
            groups = []
            nodes = [:]
            return
        }
        let library = take(.group(SidebarNode.libraryGroup))
        library.children = [SidebarItem.all, .untagged, .duplicates, .trash].map { take(.item($0)) }
        let smart = take(.group(SidebarNode.smartGroup))
        smart.children = snapshot.smartFolders.compactMap { folder in
            folder.id.map { take(.item(.smartFolder($0))) }
        }
        let folderGroup = take(.group(SidebarNode.folderGroup))
        func build(_ folders: [FolderNode], parent: FolderID?) -> [SidebarNode] {
            folders.map { tree in
                let node = take(.item(.folder(tree.id)))
                if let parent { parents[tree.id] = parent }
                node.children = build(tree.children ?? [], parent: tree.id)
                return node
            }
        }
        folderGroup.children = build(snapshot.folders, parent: nil)
        groups = [library, smart, folderGroup]
        nodes = used
        refreshFields()
    }

    private func refreshFields() {
        let summary = snapshot.summary
        nodes[.item(.all)]?.count = summary.totalCount
        nodes[.item(.untagged)]?.count = summary.untaggedCount
        nodes[.item(.trash)]?.count = summary.trashCount
        for folder in snapshot.smartFolders {
            if let id = folder.id { nodes[.item(.smartFolder(id))]?.smartFolder = folder }
        }
        func walk(_ folders: [FolderNode]) {
            for tree in folders {
                if let node = nodes[.item(.folder(tree.id))] {
                    node.folder = tree.folder
                    node.count = tree.assetCount
                }
                if let children = tree.children { walk(children) }
            }
        }
        walk(snapshot.folders)
    }

    // MARK: Selection

    private var selectedItem: SidebarItem? {
        guard let outline, outline.selectedRow >= 0 else { return nil }
        return (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.item
    }

    private func select(_ item: SidebarItem?) {
        guard let outline else { return }
        guard let item, let node = nodes[.item(item)] else {
            outline.deselectAll(nil)
            return
        }
        if case .folder(let id) = item {
            // Open the folders above it, outermost first.
            var chain: [FolderID] = []
            var current = parents[id]
            while let parent = current {
                chain.insert(parent, at: 0)
                current = parents[parent]
            }
            for ancestor in chain {
                if let ancestorNode = nodes[.item(.folder(ancestor))] { outline.expandItem(ancestorNode) }
            }
        }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        if outline.selectedRow != row {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        outline.scrollRowToVisible(row)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else { return }
        let item = selectedItem
        guard item != snapshot.selection else { return }
        snapshot.selection = item
        actions.select(item)
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return groups.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return groups[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.isGroup || !node.children.isEmpty
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isGroup == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? SidebarNode)?.isGroup == false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        (item as? SidebarNode)?.isGroup == false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        (item as? SidebarNode)?.isGroup == false
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? SidebarNode else { return 28 }
        if node.key == .group(SidebarNode.libraryGroup) { return 4 }
        return 28
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        if case .group(let group) = node.key {
            guard group != SidebarNode.libraryGroup else { return NSView() }
            let header = outlineView.makeView(withIdentifier: SidebarHeader.identifier, owner: nil) as? SidebarHeader
                ?? SidebarHeader()
            if group == SidebarNode.smartGroup {
                header.configure(title: String(localized: "Smart Folders"), help: String(localized: "New Smart Folder")) { [weak self] in
                    self?.actions.newSmartFolder()
                }
            } else {
                header.configure(title: String(localized: "Folders"), help: String(localized: "New Folder")) { [weak self] in
                    self?.actions.newFolder()
                }
            }
            return header
        }
        let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
        configure(cell, for: node)
        return cell
    }

    private func configure(_ cell: SidebarCell, for node: SidebarNode) {
        guard let item = node.item else { return }
        let count = node.count.flatMap { Self.countFormatter.string(from: NSNumber(value: $0)) }
        switch item {
        case .all: cell.configure(title: String(localized: "All Items"), symbol: "photo.on.rectangle", count: count)
        case .untagged: cell.configure(title: String(localized: "Untagged"), symbol: "tag.slash", count: count)
        case .duplicates: cell.configure(title: String(localized: "Duplicates"), symbol: "square.on.square", count: nil)
        case .trash: cell.configure(title: String(localized: "Trash"), symbol: "trash", count: count)
        case .smartFolder:
            cell.configure(title: node.smartFolder?.name ?? "", symbol: "gearshape.2", count: nil)
        case .folder:
            guard let folder = node.folder else { return }
            // Filled: analysed, when the library only analyses chosen folders.
            let coverage = snapshot.analysis.coverage(of: folder)
            let filled = coverage == .folder || coverage == .enclosingFolder
            cell.configure(title: folder.name, symbol: filled ? "folder.fill" : "folder", count: count)
        }
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let outline, outline.clickedRow >= 0,
              let node = outline.item(atRow: outline.clickedRow) as? SidebarNode else { return }
        switch node.item {
        case .smartFolder(let id):
            menu.addItem(MenuAction(String(localized: "Edit Smart Folder…")) { [weak self] in self?.actions.editSmartFolder(id) })
            menu.addItem(.separator())
            menu.addItem(MenuAction(String(localized: "Delete Smart Folder")) { [weak self] in self?.actions.deleteSmartFolder(id) })
        case .folder(let id):
            guard let folder = node.folder else { return }
            // Runs once, even when the library does not analyse this folder.
            let now = MenuAction(String(localized: "Analyze Now")) { [weak self] in self?.actions.analyzeNow(id) }
            now.isEnabled = !snapshot.analysis.options.parts.isEmpty
            menu.addItem(now)
            let coverage = snapshot.analysis.coverage(of: folder)
            guard coverage != .library else { return }
            let isOn = coverage != .none
            let toggle = MenuAction(String(localized: "Always Analyze This Folder")) { [weak self] in
                self?.actions.setAnalysis(!isOn, id)
            }
            toggle.state = isOn ? .on : .off
            // Covered by a folder above it: turn that one off instead.
            toggle.isEnabled = coverage != .enclosingFolder
            menu.addItem(toggle)
        default:
            break
        }
    }
}

/// A menu item that runs a closure.
private final class MenuAction: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

// MARK: - Row views

/// Icon · name · count.
private final class SidebarCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
    private let countLabel = NSTextField(labelWithString: "")
    private var symbol = ""

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        let icon = NSImageView()
        icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        for view in [icon, title, countLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        imageView = icon
        textField = title
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
            countLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            countLabel.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title: String, symbol: String, count: String?) {
        if textField?.stringValue != title { textField?.stringValue = title }
        if self.symbol != symbol {
            self.symbol = symbol
            imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        countLabel.stringValue = count ?? ""
        countLabel.isHidden = count == nil
    }
}

/// Section title with a "+" button.
private final class SidebarHeader: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHeader")
    private let title = NSTextField(labelWithString: "")
    private let button = NSButton()
    private var handler: () -> Void = {}

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        title.textColor = .secondaryLabelColor
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(run)
        for view in [title, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = title
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            button.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title: String, help: String, action: @escaping () -> Void) {
        self.title.stringValue = title
        button.toolTip = help
        button.setAccessibilityLabel(help)
        handler = action
    }

    @objc private func run() { handler() }
}
