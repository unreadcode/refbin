import AppKit
import RefbinCore
import SwiftUI

/// One entry of the ⌘K command palette.
struct PaletteItem: Identifiable {
    enum Category: Int, CaseIterable {
        case navigation, library, view, color, plugin, action

        var title: String {
            switch self {
            case .navigation: String(localized: "Go To")
            case .library: String(localized: "Libraries")
            case .view: String(localized: "View")
            case .color: String(localized: "Color Filter")
            case .plugin: String(localized: "Plugins")
            case .action: String(localized: "Actions")
            }
        }
    }

    let id: String
    let category: Category
    let title: String
    var subtitle: String?
    var symbol: String = "command"
    var swatch: LabColor?
    /// Extra words the item can be found by (English names for localized titles, paths).
    var keywords: [String] = []
    /// The current state (the open folder, the active view mode).
    var isCurrent = false
    let perform: @MainActor () -> Void
}

/// Builds the palette's items from the app state and ranks them for a query.
@MainActor
enum CommandPalette {
    static let recentsKey = "commandPaletteRecents"
    static let maxRecents = 6

    struct Actions {
        var openSettingsTab: (String) -> Void
        var openWindow: (String) -> Void
    }

    static func items(_ model: AppModel, actions: Actions) -> [PaletteItem] {
        var items: [PaletteItem] = []
        let hasLibrary = model.session != nil

        // MARK: Go to
        if hasLibrary {
            let places: [(SidebarItem, String, String, [String])] = [
                (.all, String(localized: "All Items"), "photo.on.rectangle", ["all", "everything"]),
                (.untagged, String(localized: "Untagged"), "tag.slash", ["untagged", "no tags"]),
                (.duplicates, String(localized: "Duplicates"), "square.on.square", ["duplicates", "same"]),
                (.trash, String(localized: "Trash"), "trash", ["trash", "deleted", "bin"]),
            ]
            for (place, title, symbol, keywords) in places {
                items.append(PaletteItem(
                    id: "go.\(place)", category: .navigation, title: title, symbol: symbol, keywords: keywords,
                    isCurrent: model.sidebarSelection == place) { model.sidebarSelection = place })
            }
            for (node, path) in flatten(model.folders, parents: []) {
                guard let id = node.folder.id else { continue }
                let parents = path.dropLast().joined(separator: " › ")
                items.append(PaletteItem(
                    id: "folder.\(id)", category: .navigation, title: node.folder.name,
                    subtitle: parents.isEmpty ? String(localized: "Folder") : parents,
                    symbol: "folder", keywords: [path.joined(separator: " "), "folder"],
                    isCurrent: model.sidebarSelection == .folder(id)) { model.sidebarSelection = .folder(id) })
            }
            for folder in model.smartFolders {
                guard let id = folder.id else { continue }
                items.append(PaletteItem(
                    id: "smart.\(id)", category: .navigation, title: folder.name, subtitle: String(localized: "Smart Folder"),
                    symbol: "folder.badge.gearshape", keywords: ["smart folder"],
                    isCurrent: model.sidebarSelection == .smartFolder(id)) { model.sidebarSelection = .smartFolder(id) })
            }
        }

        // MARK: Libraries
        for library in model.registryState.libraries {
            let isOpen = library.id == model.currentDescriptor?.id
            items.append(PaletteItem(
                id: "library.\(library.id)", category: .library,
                title: String(localized: "Open “\(library.name)”"),
                subtitle: (library.rootPath as NSString).abbreviatingWithTildeInPath,
                symbol: library.mode == .managed ? "books.vertical" : "externaldrive",
                keywords: [library.name, "library", "switch"], isCurrent: isOpen) {
                guard !isOpen else { return }
                Task { await model.open(library) }
            })
        }
        items.append(PaletteItem(id: "library.mount", category: .library, title: String(localized: "Mount Folder…"),
                                 symbol: "folder.badge.plus", keywords: ["mount", "add folder", "library"]) { model.mountFolder() })
        items.append(PaletteItem(id: "library.openManaged", category: .library, title: String(localized: "Open Managed Library…"),
                                 symbol: "books.vertical", keywords: ["open", "library"]) { model.openManagedLibrary() })

        // MARK: View
        if hasLibrary {
            for mode in GalleryViewMode.allCases {
                items.append(PaletteItem(
                    id: "view.\(mode.rawValue)", category: .view, title: String(localized: "View as \(mode.localizedName)"),
                    symbol: mode.systemImage, keywords: ["view", "layout", mode.rawValue],
                    isCurrent: model.viewMode == mode) { model.viewMode = mode })
            }
            items.append(PaletteItem(
                id: "view.filterBar", category: .view,
                title: model.isFilterBarVisible ? String(localized: "Hide Filter Bar") : String(localized: "Show Filter Bar"),
                symbol: "line.3.horizontal.decrease.circle", keywords: ["filter bar"]) { model.isFilterBarVisible.toggle() })
            items.append(PaletteItem(
                id: "view.inspector", category: .view,
                title: model.isInspectorPresented ? String(localized: "Hide Inspector") : String(localized: "Show Inspector"),
                symbol: "sidebar.right", keywords: ["inspector", "info"]) { model.isInspectorPresented.toggle() })
        }

        // MARK: Color filter
        if hasLibrary {
            for (hex, name) in colorNames {
                guard let color = LabColor(hex: hex) else { continue }
                let isCurrent = model.quickFilter.color?.hex == hex
                items.append(PaletteItem(
                    id: "color.\(hex)", category: .color, title: String(localized: "Filter by Color: \(name)"),
                    subtitle: hex, symbol: "circle.fill", swatch: color, keywords: ["color", "colour", hex],
                    isCurrent: isCurrent) {
                    model.quickFilter.color = color
                    model.isFilterBarVisible = true
                })
            }
            if model.quickFilter.color != nil {
                items.append(PaletteItem(id: "color.clear", category: .color, title: String(localized: "Clear Color Filter"),
                                         symbol: "circle.slash", keywords: ["color", "clear"]) { model.quickFilter.color = nil })
            }
            if model.quickFilter.isActive || model.similarityTarget != nil {
                items.append(PaletteItem(id: "filter.clear", category: .color, title: String(localized: "Clear Filters"),
                                         symbol: "xmark.circle", keywords: ["clear", "reset", "filter"]) {
                    model.quickFilter = QuickFilter()
                    model.clearSimilarity()
                })
            }
        }

        // MARK: Plugins
        if hasLibrary {
            var seen = Set<String>()
            let gallery = model.selectedAssetIDs.isEmpty ? [] : model.plugins.commands(for: .gallery)
            for ref in model.plugins.commands(for: .menu) + gallery where seen.insert(ref.id).inserted {
                items.append(PaletteItem(
                    id: "plugin.\(ref.id)", category: .plugin, title: ref.title, subtitle: ref.plugin.name,
                    symbol: ref.plugin.manifest.engine == .javascript ? "curlybraces" : "terminal",
                    keywords: [ref.plugin.name, ref.command.id, "plugin"]) { model.plugins.run(ref) })
            }
        }

        // MARK: Actions
        if hasLibrary {
            items.append(PaletteItem(id: "action.import", category: .action, title: String(localized: "Import…"),
                                     symbol: "square.and.arrow.down", keywords: ["import", "add"]) { model.importWithPanel() })
            items.append(PaletteItem(id: "action.paste", category: .action, title: String(localized: "Import from Clipboard"),
                                     symbol: "doc.on.clipboard", keywords: ["paste", "clipboard"]) { model.importFromClipboard() })
            items.append(PaletteItem(id: "action.search", category: .action, title: String(localized: "Search Library"),
                                     symbol: "magnifyingglass", keywords: ["search", "find"]) { model.searchFocusRequest += 1 })
            items.append(PaletteItem(id: "action.smartFolder", category: .action, title: String(localized: "New Smart Folder…"),
                                     symbol: "folder.badge.gearshape", keywords: ["smart folder", "new"]) {
                model.newSmartFolder(fromCurrentFilter: model.quickFilter.isActive)
            })
            items.append(PaletteItem(id: "action.paletteBoard", category: .action, title: String(localized: "Palette Board"),
                                     symbol: "swatchpalette", keywords: ["palette", "colors", "colours", "swatch", "board"]) {
                actions.openWindow(PaletteBoardView.windowID)
            })
            items.append(PaletteItem(id: "action.history", category: .action, title: String(localized: "Show History"),
                                     symbol: "clock.arrow.circlepath",
                                     keywords: ["history", "undo", "log", "changes", "ai", "assistant", "revert"]) {
                actions.openWindow(HistoryView.windowID)
            })
            items.append(PaletteItem(id: "action.tags", category: .action, title: String(localized: "Manage Tags…"),
                                     symbol: "tag", keywords: ["tags", "manage"]) { model.isTagManagerPresented = true })
            if !model.selectedAssetIDs.isEmpty {
                if model.selectedAssetIDs.count == 1, let id = model.orderedSelectedAssets.first?.id {
                    items.append(PaletteItem(id: "action.similar", category: .action, title: String(localized: "Find Similar Images"),
                                             symbol: "sparkle.magnifyingglass", keywords: ["similar"]) { model.findSimilar(to: id) })
                }
                if model.canTagSelection {
                    items.append(PaletteItem(id: "action.editTags", category: .action, title: String(localized: "Edit Tags & Rating…"),
                                             symbol: "tag.square", keywords: ["tags", "rating", "stars", "batch", "edit"]) {
                        model.editSelectionTags()
                    })
                    if model.canRemoveBackground {
                        if model.cutoutCandidates.count == 1 {
                            items.append(PaletteItem(id: "action.cutoutCopy", category: .action, title: String(localized: "Remove Background and Copy"),
                                                     symbol: "person.and.background.dotted",
                                                     keywords: ["remove background", "cutout", "subject", "transparent", "png", "copy"]) {
                                model.copySubjectOfSelection()
                            })
                        }
                        items.append(PaletteItem(id: "action.cutoutSave", category: .action, title: String(localized: "Remove Background and Save as PNG"),
                                                 symbol: "person.and.background.dotted",
                                                 keywords: ["remove background", "cutout", "subject", "transparent", "png", "save"]) {
                            model.saveSubjectsOfSelection()
                        })
                    }
                    items.append(PaletteItem(id: "action.orientation", category: .action, title: String(localized: "Tag by Orientation"),
                                             symbol: "rectangle.portrait.rotate", keywords: ["orientation", "landscape", "portrait", "square", "tags"]) {
                        model.tagSelectionByOrientation()
                    })
                }
                items.append(PaletteItem(id: "action.reveal", category: .action, title: String(localized: "Reveal in Finder"),
                                         symbol: "finder", keywords: ["reveal", "finder", "show"]) { model.revealSelectionInFinder() })
                if !model.isShowingTrash {
                    items.append(PaletteItem(id: "action.rename", category: .action, title: String(localized: "Batch Rename…"),
                                             symbol: "pencil", keywords: ["rename"]) { model.activeSheet = .batchRename })
                }
                items.append(PaletteItem(id: "action.export", category: .action, title: String(localized: "Export As…"),
                                         symbol: "square.and.arrow.up", keywords: ["export"]) { model.activeSheet = .export })
            }
        }
        items.append(PaletteItem(id: "action.dropzone", category: .action,
                                 title: model.dropzone.isVisible ? String(localized: "Hide Dropzone") : String(localized: "Show Dropzone"),
                                 symbol: "tray.and.arrow.down", keywords: ["dropzone", "collect"]) { model.dropzone.toggle() })
        items.append(PaletteItem(id: "action.plugins", category: .action, title: String(localized: "Manage Plugins…"),
                                 symbol: "puzzlepiece.extension", keywords: ["plugins", "settings"]) { actions.openSettingsTab("plugins") })
        items.append(PaletteItem(id: "action.console", category: .action, title: String(localized: "Plugin Console"),
                                 symbol: "apple.terminal", keywords: ["console", "log", "developer"]) {
            actions.openWindow(PluginConsoleView.windowID)
        })
        items.append(PaletteItem(id: "action.api", category: .action, title: String(localized: "Local REST API…"),
                                 symbol: "network", keywords: ["api", "rest", "server", "settings"]) { actions.openSettingsTab("api") })
        items.append(PaletteItem(id: "action.mcp", category: .action, title: String(localized: "AI Assistants (MCP)…"),
                                 symbol: "sparkles", keywords: ["mcp", "ai", "assistant", "claude", "cursor", "codex", "settings"]) {
            actions.openSettingsTab("mcp")
        })
        items.append(PaletteItem(id: "action.settings", category: .action, title: String(localized: "Settings…"),
                                 symbol: "gearshape", keywords: ["settings", "preferences"]) { actions.openSettingsTab("general") })
        // Chinese titles can also be found by pinyin.
        return items.map { item in
            var item = item
            item.keywords += FuzzyMatcher.pinyinKeys(for: item.title) + FuzzyMatcher.pinyinKeys(for: item.subtitle ?? "")
            return item
        }
    }

    /// Ranked for `query`; with no query, recently used items first, then everything by category.
    static func ranked(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            let recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let recent = recents.compactMap { byID[$0] }
            let recentIDs = Set(recent.map(\.id))
            return recent + items.filter { !recentIDs.contains($0.id) }.sorted { $0.category.rawValue < $1.category.rawValue }
        }
        let recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        return items.compactMap { item -> (PaletteItem, Int)? in
            let fields = [item.title, item.subtitle ?? "", item.category.title] + item.keywords
            guard var score = FuzzyMatcher.score(trimmed, in: fields) else { return nil }
            if let index = recents.firstIndex(of: item.id) { score += 6 - index }
            return (item, score)
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.category.rawValue < $1.0.category.rawValue }
        .map(\.0)
    }

    static func noteUsed(_ item: PaletteItem) {
        var recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        recents.removeAll { $0 == item.id }
        recents.insert(item.id, at: 0)
        UserDefaults.standard.set(Array(recents.prefix(maxRecents)), forKey: recentsKey)
    }

    private static func flatten(_ nodes: [FolderNode], parents: [String]) -> [(FolderNode, [String])] {
        nodes.flatMap { node -> [(FolderNode, [String])] in
            let path = parents + [node.folder.name]
            return [(node, path)] + flatten(node.children ?? [], parents: path)
        }
    }

    /// Names for the filter bar's preset colours (same order).
    static var colorNames: [(String, String)] {
        [
            ("#E53935", String(localized: "Red")), ("#FB8C00", String(localized: "Orange")),
            ("#FDD835", String(localized: "Yellow")), ("#7CB342", String(localized: "Light Green")),
            ("#43A047", String(localized: "Green")), ("#00ACC1", String(localized: "Cyan")),
            ("#1E88E5", String(localized: "Blue")), ("#3949AB", String(localized: "Indigo")),
            ("#8E24AA", String(localized: "Purple")), ("#D81B60", String(localized: "Magenta")),
            ("#F8BBD0", String(localized: "Pink")), ("#6D4C41", String(localized: "Brown")),
            ("#9E9E9E", String(localized: "Gray")), ("#212121", String(localized: "Black")),
            ("#FAFAFA", String(localized: "White")),
        ]
    }
}
