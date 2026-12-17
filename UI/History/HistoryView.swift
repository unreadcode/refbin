import RefbinCore
import SwiftUI

/// Window › History: every recorded batch of changes to items, by anyone (you, plugins, AI
/// assistants, other apps), with what each one changed and a button to undo it.
struct HistoryView: View {
    static let windowID = "history"

    enum SourceFilter: Hashable, CaseIterable {
        case all, user, assistant, plugin, api

        var kind: ChangeSource.Kind? {
            switch self {
            case .all: nil
            case .user: .user
            case .assistant: .assistant
            case .plugin: .plugin
            case .api: .api
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .all: "All Sources"
            case .user: "You"
            case .assistant: "AI Assistants"
            case .plugin: "Plugins"
            case .api: "Other Apps"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var selection: Int64?
    @State private var filter = SourceFilter.all

    private var visibleSets: [ChangeSet] {
        guard let kind = filter.kind else { return model.changeSets }
        return model.changeSets.filter { $0.source.kind == kind }
    }

    var body: some View {
        NavigationSplitView {
            list
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 420)
        } detail: {
            if let id = selection, let set = model.changeSets.first(where: { $0.id == id }) {
                HistoryDetail(set: set)
                    .id(set.id)
            } else {
                ContentUnavailableView("Select a Change", systemImage: "clock.arrow.circlepath",
                                       description: Text("See which items it changed, with the values before and after."))
            }
        }
        .frame(minWidth: 760, minHeight: 420)
        .navigationTitle(Text("History"))
        .toolbar {
            ToolbarItem {
                Picker(selection: $filter) {
                    ForEach(SourceFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Label("Source", systemImage: "line.3.horizontal.decrease.circle")
                }
                .pickerStyle(.menu)
                .help(Text("Show changes made by"))
            }
        }
    }

    @ViewBuilder private var list: some View {
        if model.session == nil {
            ContentUnavailableView("No Library Open", systemImage: "clock.arrow.circlepath")
        } else if visibleSets.isEmpty {
            ContentUnavailableView {
                Label("No Changes Yet", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Changes to tags, ratings, notes, file names and the trash appear here, whether you, a plugin, an AI assistant or another app made them. Each one can be undone.")
            }
        } else {
            List(selection: $selection) {
                ForEach(days(of: visibleSets), id: \.day) { group in
                    Section {
                        ForEach(group.sets) { set in
                            HistoryRow(set: set, title: set.title(original: model.originalOfUndo(set)))
                                .tag(set.id)
                        }
                    } header: {
                        Text(group.day, format: .dateTime.weekday(.wide).month().day())
                    }
                }
                Text("History is kept for 90 days.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .selectionDisabled()
            }
        }
    }

    private func days(of sets: [ChangeSet]) -> [(day: Date, sets: [ChangeSet])] {
        let calendar = Calendar.current
        var result: [(day: Date, sets: [ChangeSet])] = []
        for set in sets {
            let day = calendar.startOfDay(for: set.createdAt)
            if result.last?.day == day {
                result[result.count - 1].sets.append(set)
            } else {
                result.append((day, [set]))
            }
        }
        return result
    }
}

// MARK: - Row

private struct HistoryRow: View {
    let set: ChangeSet
    let title: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SourceBadge(source: set.source)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .strikethrough(set.undoneAt != nil)
                    if set.undoneAt != nil {
                        Text("Undone")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                    }
                }
                Text("\(set.source.displayName) · \(set.createdAt.formatted(date: .omitted, time: .shortened)) · \(set.itemCount) items")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .opacity(set.undoneAt != nil ? 0.65 : 1)
    }
}

private struct SourceBadge: View {
    let source: ChangeSource

    var body: some View {
        Image(systemName: source.symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(tint.gradient, in: .circle)
            .help(Text(verbatim: source.kindName))
            .accessibilityLabel(Text(verbatim: source.kindName))
    }

    private var tint: Color {
        switch source.kind {
        case .user: .blue
        case .assistant: .purple
        case .plugin: .orange
        case .api: .teal
        }
    }
}

// MARK: - Detail

private struct HistoryDetail: View {
    @Environment(AppModel.self) private var model
    let set: ChangeSet
    @State private var entries: [ChangeEntry] = []
    @State private var assets: [AssetID: Asset] = [:]
    @State private var isLoading = true
    @State private var isUndoing = false
    @State private var notice: String?

    private var assetIDs: [AssetID] {
        var seen = Set<AssetID>()
        return entries.map(\.assetID).filter { seen.insert($0).inserted }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let notice {
                    Label(notice, systemImage: "info.circle")
                        .font(.callout)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background.secondary, in: .rect(cornerRadius: 8))
                }
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(assetIDs, id: \.self) { id in
                            ItemChangeRow(asset: assets[id], assetID: id, entries: entries.filter { $0.assetID == id })
                            Divider()
                        }
                    }
                }
            }
            .padding(20)
        }
        .task(id: set) { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceBadge(source: set.source)
                .scaleEffect(1.3)
                .padding(4)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: set.title(original: model.originalOfUndo(set)))
                    .font(.title2.weight(.semibold))
                Text("\(set.source.displayName) · \(set.createdAt.formatted(date: .abbreviated, time: .standard))")
                    .foregroundStyle(.secondary)
                if set.source.kind != .user, set.source.name != nil {
                    Text(verbatim: set.source.kindName)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let undone = set.undoneAt {
                    Text("Undone \(undone.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Show in Gallery") {
                let present = assetIDs.filter { assets[$0] != nil }
                let trashed = present.contains { assets[$0]?.deletedAt != nil }
                model.revealInGallery(present, includesTrash: trashed && present.allSatisfy { assets[$0]?.deletedAt != nil })
            }
            .disabled(assets.isEmpty)
            Button(set.action == .undo ? LocalizedStringKey("Redo") : LocalizedStringKey("Undo")) {
                Task { await undo() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(set.undoneAt != nil || isUndoing || isLoading)
            .help(Text("Put back the values from before this change. Items changed again since are left as they are."))
        }
    }

    private func load() async {
        guard let session = model.session else { return }
        do {
            let loaded = try await session.changeEntries(of: set.id)
            let items = try await session.assets(withIDs: Array(Set(loaded.map(\.assetID))))
            entries = loaded
            assets = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.id.map { ($0, item) } })
        } catch {
            notice = error.localizedDescription
        }
        isLoading = false
    }

    private func undo() async {
        guard let session = model.session else { return }
        isUndoing = true
        defer { isUndoing = false }
        do {
            let result = try await session.undoChangeSet(set.id)
            if result.skipped.isEmpty {
                notice = nil
            } else {
                notice = String(localized: "\(result.skipped.count) items were left as they are because they were changed again later or no longer exist.")
            }
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// One item: thumbnail, name, and each field's before → after.
private struct ItemChangeRow: View {
    let asset: Asset?
    let assetID: AssetID
    let entries: [ChangeEntry]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HistoryThumbnail(asset: asset)
                .frame(width: 48, height: 48)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                if let asset {
                    Text(verbatim: asset.fileName).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Deleted item (#\(String(assetID)))").foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    EntryLine(entry: entry)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }
}

private struct EntryLine: View {
    let entry: ChangeEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: entry.field.localizedName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            switch entry.field {
            case .tags:
                let (added, removed) = entry.tagDifference
                TagChips(added: added, removed: removed)
            case .trashed:
                if case .trashed(true) = entry.after {
                    Text("Moved to Trash")
                } else {
                    Text("Restored from Trash")
                }
            default:
                Text(verbatim: describe(entry.before)).foregroundStyle(.secondary).strikethrough()
                    .lineLimit(2)
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                Text(verbatim: describe(entry.after))
                    .lineLimit(2)
            }
        }
        .font(.callout)
    }

    private func describe(_ value: ChangeValue) -> String {
        switch value {
        case let .rating(stars):
            stars == 0 ? String(localized: "No rating") : String(repeating: "★", count: stars)
        case let .text(text):
            (text?.isEmpty ?? true) ? String(localized: "(empty)") : text!
        case let .tags(names):
            names.joined(separator: ", ")
        case let .trashed(isTrashed):
            isTrashed ? String(localized: "In Trash") : String(localized: "Not in Trash")
        }
    }
}

private struct TagChips: View {
    let added: [String]
    let removed: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(added, id: \.self) { chip("+ " + $0, color: .green, struck: false) }
            ForEach(removed, id: \.self) { chip("− " + $0, color: .red, struck: true) }
        }
    }

    private func chip(_ text: String, color: Color, struck: Bool) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.medium))
            .strikethrough(struck)
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: .capsule)
    }
}

private struct HistoryThumbnail: View {
    @Environment(AppModel.self) private var model
    let asset: Asset?
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if asset == nil {
                Image(systemName: "questionmark").foregroundStyle(.tertiary)
            }
        }
        .task(id: asset?.id) {
            guard let asset, let thumbnails = model.session?.thumbnails else { return }
            image = thumbnails.cachedThumbnail(for: asset, size: .small)
            if image == nil { image = try? await thumbnails.thumbnail(for: asset, size: .small) }
        }
    }
}
