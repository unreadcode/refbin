import RefbinCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var isCreatingFolder = false
    @State private var newFolderName = ""
    @State private var folderFilter = ""

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            LibrarySwitcher()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            if model.session != nil, !model.folders.isEmpty {
                FolderFilterField(text: $folderFilter)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }

            SidebarOutline(snapshot: snapshot, actions: actions)
                .overlay(alignment: .bottom) {
                    if !query.isEmpty, snapshot.folders.isEmpty {
                        Text("No Matching Folders")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 24)
                    }
                }

            if model.session != nil {
                footer
            }
        }
        .onChange(of: model.currentDescriptor?.id) { folderFilter = "" }
        .alert(Text("New Folder"), isPresented: $isCreatingFolder) {
            TextField(text: $newFolderName) { Text("Name") }
            Button("Create") { model.createFolder(named: newFolderName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The folder is created on disk inside the selected folder.")
        }
    }

    private var snapshot: SidebarSnapshot {
        SidebarSnapshot(
            hasLibrary: model.session != nil,
            summary: model.summary,
            smartFolders: model.smartFolders,
            folders: query.isEmpty ? model.folders : Self.folders(model.folders, matching: query),
            analysis: model.analysisSettings,
            selection: model.sidebarSelection,
            folderFilter: query)
    }

    private var query: String { folderFilter.trimmingCharacters(in: .whitespaces) }

    /// The folders whose names contain `query`, with the folders above them; a match keeps
    /// only its matching subfolders.
    private static func folders(_ nodes: [FolderNode], matching query: String) -> [FolderNode] {
        nodes.compactMap { node in
            let children = folders(node.children ?? [], matching: query)
            guard !children.isEmpty || node.folder.name.localizedCaseInsensitiveContains(query) else { return nil }
            var copy = node
            copy.children = children.isEmpty ? nil : children
            return copy
        }
    }

    private var actions: SidebarActions {
        SidebarActions(
            select: { model.sidebarSelection = $0 },
            newFolder: {
                newFolderName = ""
                isCreatingFolder = true
            },
            newSmartFolder: { model.newSmartFolder(fromCurrentFilter: false) },
            editSmartFolder: { model.editSmartFolder($0) },
            deleteSmartFolder: { model.deleteSmartFolder($0) },
            setAnalysis: { model.setAnalysis($0, forFolder: $1) },
            analyzeNow: { model.analyzeFolderNow($0) })
    }

    /// Progress with a pause button; what is waiting while paused; or, under the basic
    /// index, the offer to analyse the whole library.
    @ViewBuilder
    private var footer: some View {
        let summary = model.summary
        let waiting = summary.pendingIndexCount + summary.pendingAnalysisCount
        if model.isBackgroundWorkPaused {
            footerBar {
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
                Text(waiting > 0 ? "Paused · \(waiting) items waiting" : "Background work paused")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                footerButton("play.fill", help: Text("Resume")) { model.setBackgroundWorkPaused(false) }
            }
        } else if summary.pendingIndexCount > 0 || summary.pendingAnalysisCount > 0 {
            footerBar {
                ProgressView().controlSize(.small)
                Group {
                    if summary.pendingIndexCount > 0 {
                        Text("Indexing \(summary.pendingIndexCount) items…")
                    } else {
                        Text("Analyzing \(summary.pendingAnalysisCount) items…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                Spacer(minLength: 4)
                footerButton("pause.fill", help: Text("Pause")) { model.setBackgroundWorkPaused(true) }
            }
        } else if model.analysisSettings.policy == .selectedFolders {
            basicIndexFooter
        }
    }

    private func footerBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(minHeight: 32)
    }

    private func footerButton(_ symbol: String, help: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }

    /// A big library or external drive keeps a basic index until the user decides: folder by
    /// folder from the sidebar, or the whole library here.
    private var basicIndexFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Group {
                    if model.analysisSettings.folders.isEmpty {
                        Text("Basic index only. Right-click a folder to analyze text, colors and similar images in it.")
                    } else {
                        Text("Only the folders you turned on are analyzed.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            Button("Analyze All Images") { model.setAnalysisPolicy(.everything) }
                .controlSize(.small)
                .padding(.leading, 18)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Search field that filters the folder tree by name. Escape clears it.
private struct FolderFilterField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(text: $text) { Text("Filter Folders") }
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($isFocused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(Text("Clear"))
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isFocused ? 0.15 : 0.07), lineWidth: 0.5)
                }
        }
    }
}

/// Card at the top of the sidebar showing the open library; clicking it opens the menu for
/// switching, adding, migrating and removing libraries. Inset like the sidebar's selection
/// highlight so it lines up with the list below.
private struct LibrarySwitcher: View {
    @Environment(AppModel.self) private var model
    @State private var isHovering = false

    var body: some View {
        Menu {
            ForEach(model.registryState.libraries) { library in
                Button {
                    Task { await model.open(library) }
                } label: {
                    if library.id == model.currentDescriptor?.id {
                        Label(library.name, systemImage: "checkmark")
                    } else {
                        Text(verbatim: library.name)
                    }
                }
            }
            if !model.registryState.libraries.isEmpty { Divider() }
            Button("Mount Folder…", action: model.mountFolder)
            Button("New Managed Library…", action: model.createManagedLibrary)
            Button("Open Managed Library…", action: model.openManagedLibrary)
            Divider()
            Button("Migrate from Eagle…", action: model.chooseEagleLibrary)
            if let current = model.currentDescriptor {
                Divider()
                AnalysisMenu()
                Divider()
                Button("Remove “\(current.name)” from List") {
                    Task { await model.removeFromList(current) }
                }
            }
        } label: {
            LibraryCard(descriptor: model.currentDescriptor, isHovering: isHovering)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
        .help(model.currentDescriptor.map { Text(verbatim: ($0.rootPath as NSString).abbreviatingWithTildeInPath) }
              ?? Text("No Library"))
    }
}

/// Badge · name over library type · up-down chevron.
private struct LibraryCard: View {
    let descriptor: LibraryDescriptor?
    let isHovering: Bool

    var body: some View {
        HStack(spacing: 10) {
            LibraryBadge(mode: descriptor?.mode)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: descriptor?.name ?? String(localized: "No Library"))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let mode = descriptor?.mode {
                    Text(verbatim: mode.localizedName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 46, maxHeight: 46, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(isHovering ? 0.09 : 0.045))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isHovering ? 0.1 : 0.06), lineWidth: 0.5)
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

/// 28 pt rounded badge: blue folder for a mounted folder, indigo box for a managed library.
private struct LibraryBadge: View {
    let mode: LibraryMode?

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            }
            .frame(width: 28, height: 28)
            .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch mode {
        case .inPlace: "folder.fill"
        case .managed: "shippingbox.fill"
        case nil: "books.vertical.fill"
        }
    }

    private var colors: [Color] {
        switch mode {
        case .inPlace: [Color(red: 0.36, green: 0.66, blue: 1.0), Color(red: 0.16, green: 0.47, blue: 0.95)]
        case .managed: [Color(red: 0.62, green: 0.52, blue: 1.0), Color(red: 0.42, green: 0.32, blue: 0.9)]
        case nil: [Color(white: 0.7), Color(white: 0.55)]
        }
    }
}
