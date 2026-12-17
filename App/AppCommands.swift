import RefbinCore
import SwiftUI

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                openWindow(id: UpdateView.windowID)
                model.updates.checkForUpdates(userInitiated: true)
            }
            .disabled(model.updates.phase.isBusy)
        }

        CommandGroup(replacing: .newItem) {
            Button("Mount Folder…") { model.mountFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("New Managed Library…") { model.createManagedLibrary() }
            Button("Open Managed Library…") { model.openManagedLibrary() }
            Button("Import Eagle Library…") { model.chooseEagleLibrary() }
            Divider()
            Button("Import…") { model.importWithPanel() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model.session == nil)
            Button("Import from Clipboard") { model.importFromClipboard() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(model.session == nil)
            Button("Rescan Library") { model.rescanLibrary() }
                .disabled(model.session == nil)
            Divider()
            Button("Batch Rename…") { model.activeSheet = .batchRename }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.selectedAssetIDs.isEmpty || model.isShowingTrash)
            Button("Export As…") { model.activeSheet = .export }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.selectedAssetIDs.isEmpty)
        }

        CommandGroup(after: .undoRedo) {
            Button("Show History") { openWindow(id: HistoryView.windowID) }
                .keyboardShortcut("y", modifiers: .command)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Move to Trash") { model.moveSelectionToTrash() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.selectedAssetIDs.isEmpty || model.isShowingTrash)
            Button("Reveal in Finder") { model.revealSelectionInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedAssetIDs.isEmpty)
        }

        CommandGroup(replacing: .textEditing) {
            Button("Search Library") { model.searchFocusRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.session == nil)
        }

        CommandMenu("Plugins") {
            let refs = model.plugins.commands(for: .menu)
            let pluginIDs = refs.reduce(into: [String]()) { if !$0.contains($1.plugin.id) { $0.append($1.plugin.id) } }
            ForEach(pluginIDs, id: \.self) { id in
                let group = refs.filter { $0.plugin.id == id }
                Section {
                    ForEach(group) { ref in
                        Button {
                            model.plugins.run(ref)
                        } label: {
                            Text(verbatim: ref.title)
                        }
                        .disabled(model.session == nil)
                    }
                } header: {
                    Text(verbatim: group[0].plugin.name)
                }
            }
            if refs.isEmpty {
                Text("No Plugin Commands")
            }
            Divider()
            Button("Manage Plugins…") {
                UserDefaults.standard.set("plugins", forKey: "settingsTab")
                openSettings()
            }
            Button("Plugin Console") { openWindow(id: PluginConsoleView.windowID) }
            Button("Local REST API…") {
                UserDefaults.standard.set("api", forKey: "settingsTab")
                openSettings()
            }
        }

        CommandMenu("Gallery") {
            Picker(selection: Binding(get: { model.viewMode }, set: { model.viewMode = $0 })) {
                ForEach(Array(GalleryViewMode.allCases.enumerated()), id: \.element) { index, mode in
                    Text(verbatim: mode.localizedName)
                        .tag(mode)
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            } label: {
                Text("Layout")
            }
            .pickerStyle(.inline)
            Divider()
            Button("Larger Thumbnails") { model.thumbnailEdge = min(480, model.thumbnailEdge + 40) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Smaller Thumbnails") { model.thumbnailEdge = max(100, model.thumbnailEdge - 40) }
                .keyboardShortcut("-", modifiers: .command)
            Divider()
            Button(model.isFilterBarVisible ? LocalizedStringKey("Hide Filter Bar") : LocalizedStringKey("Show Filter Bar")) {
                model.isFilterBarVisible.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(model.session == nil)
            Button("Find Similar Images") {
                if let id = model.orderedSelectedAssets.first?.id { model.findSimilar(to: id) }
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(model.selectedAssetIDs.count != 1)
            Button("Clear Filters") {
                model.quickFilter = QuickFilter()
                model.clearSimilarity()
            }
            .disabled(!model.quickFilter.isActive && model.similarityTarget == nil)
            Button(model.selectionNeedsAnalysis ? LocalizedStringKey("Analyze Now") : LocalizedStringKey("Analyze Again")) {
                model.analyzeSelection()
            }
            .disabled(model.selectedAssetIDs.isEmpty)
            Divider()
            Button("Edit Tags & Rating…") { model.editSelectionTags() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!model.canTagSelection)
            Button("Tag by Orientation") { model.tagSelectionByOrientation() }
                .disabled(!model.canTagSelection)
            Button("Remove Background and Copy") { model.copySubjectOfSelection() }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
                .disabled(model.cutoutCandidates.count != 1)
            Button("Remove Background and Save as PNG") { model.saveSubjectsOfSelection() }
                .disabled(!model.canRemoveBackground)
            Button("Palette Board") { openWindow(id: PaletteBoardView.windowID) }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(model.session == nil)
            Divider()
            Button("New Smart Folder…") { model.newSmartFolder(fromCurrentFilter: model.quickFilter.isActive) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model.session == nil)
            Button("Manage Tags…") { model.isTagManagerPresented = true }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(model.session == nil)
            Button("Show Duplicates") { model.sidebarSelection = .duplicates }
                .disabled(model.session == nil)
            Divider()
            Button(model.dropzone.isVisible ? LocalizedStringKey("Hide Dropzone") : LocalizedStringKey("Show Dropzone")) {
                model.dropzone.toggle()
            }
        }

        CommandGroup(after: .sidebar) {
            Button("Command Palette…") { model.isCommandPalettePresented.toggle() }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button(model.isInspectorPresented ? LocalizedStringKey("Hide Inspector") : LocalizedStringKey("Show Inspector")) {
                model.isInspectorPresented.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}
