import RefbinCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var isCreatingFolder = false
    @State private var newFolderName = ""

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            LibrarySwitcher()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            List(selection: $model.sidebarSelection) {
                if model.session != nil {
                    Section {
                        row("All Items", systemImage: "photo.on.rectangle", count: model.summary.totalCount)
                            .tag(SidebarItem.all)
                        row("Untagged", systemImage: "tag.slash", count: model.summary.untaggedCount)
                            .tag(SidebarItem.untagged)
                        Label("Duplicates", systemImage: "square.on.square")
                            .tag(SidebarItem.duplicates)
                        row("Trash", systemImage: "trash", count: model.summary.trashCount)
                            .tag(SidebarItem.trash)
                    }

                    Section {
                        ForEach(model.smartFolders) { folder in
                            if let id = folder.id {
                                Label {
                                    Text(verbatim: folder.name).lineLimit(1)
                                } icon: {
                                    Image(systemName: "gearshape.2")
                                }
                                .tag(SidebarItem.smartFolder(id))
                                .contextMenu {
                                    Button("Edit Smart Folder…") { model.editSmartFolder(id) }
                                    Divider()
                                    Button("Delete Smart Folder", role: .destructive) { model.deleteSmartFolder(id) }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Smart Folders")
                            Spacer()
                            Button {
                                model.newSmartFolder(fromCurrentFilter: false)
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.borderless)
                            .help(Text("New Smart Folder"))
                        }
                    }

                    Section {
                        OutlineGroup(model.folders, children: \.children) { node in
                            let coverage = model.analysisSettings.coverage(of: node.folder)
                            // Filled: analysed, when the library only analyses chosen folders.
                            row(verbatim: node.folder.name,
                                systemImage: coverage == .folder || coverage == .enclosingFolder ? "folder.fill" : "folder",
                                count: node.assetCount)
                                .tag(SidebarItem.folder(node.id))
                                .contextMenu { folderMenu(node, coverage: coverage) }
                        }
                    } header: {
                        HStack {
                            Text("Folders")
                            Spacer()
                            Button {
                                newFolderName = ""
                                isCreatingFolder = true
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.borderless)
                            .help(Text("New Folder"))
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            if model.summary.pendingIndexCount > 0 {
                progressFooter(Text("Indexing \(model.summary.pendingIndexCount) items…"))
            } else if model.summary.pendingAnalysisCount > 0 {
                progressFooter(Text("Analyzing \(model.summary.pendingAnalysisCount) items (text, colors, similarity)…"))
            } else if model.session != nil, model.analysisSettings.policy == .selectedFolders,
                      model.analysisSettings.folders.isEmpty {
                basicIndexFooter
            }
        }
        .alert(Text("New Folder"), isPresented: $isCreatingFolder) {
            TextField(text: $newFolderName) { Text("Name") }
            Button("Create") { model.createFolder(named: newFolderName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The folder is created on disk inside the selected folder.")
        }
    }

    @ViewBuilder
    private func folderMenu(_ node: FolderNode, coverage: AnalysisSettings.Coverage) -> some View {
        if coverage != .library {
            Toggle(isOn: Binding(
                get: { coverage != .none },
                set: { model.setAnalysis($0, forFolder: node.id) }
            )) {
                Text("Analyze Text, Colors and Similarity")
            }
            .disabled(coverage == .enclosingFolder)
        }
    }

    /// The library keeps a basic index until a folder is turned on for analysis.
    private var basicIndexFooter: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Basic index only. To search text, colors and similar images, right-click a folder and turn on analysis.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func progressFooter(_ text: Text) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            text
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func row(_ title: LocalizedStringKey, systemImage: String, count: Int) -> some View {
        Label {
            HStack {
                Text(title)
                Spacer()
                countBadge(count)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }

    private func row(verbatim title: String, systemImage: String, count: Int) -> some View {
        Label {
            HStack {
                Text(verbatim: title).lineLimit(1)
                Spacer()
                countBadge(count)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }

    private func countBadge(_ count: Int) -> some View {
        Text(count, format: .number)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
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
