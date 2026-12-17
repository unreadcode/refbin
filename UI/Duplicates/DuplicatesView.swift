import RefbinCore
import SwiftUI

/// Finds identical files (SHA-256) or look-alikes (feature prints) and helps clean them up.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("duplicatesKind") private var kindRaw = DuplicateGroup.Kind.identical.rawValue
    @State private var groups: [DuplicateGroup] = []
    @State private var isLoading = false

    private var kind: DuplicateGroup.Kind { DuplicateGroup.Kind(rawValue: kindRaw) ?? .identical }

    /// Reload whenever the library contents (or the analysis progress) change.
    private var reloadKey: String {
        "\(kindRaw)-\(model.summary.totalCount)-\(model.summary.trashCount)-\(model.summary.pendingIndexCount)-\(model.summary.pendingAnalysisCount)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: reloadKey) { await load() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker(selection: $kindRaw) {
                ForEach(DuplicateGroup.Kind.allCases, id: \.self) { kind in
                    Text(verbatim: kind.localizedName).tag(kind.rawValue)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if isLoading {
                ProgressView().controlSize(.small)
            } else {
                let bytes = groups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }
                Text("\(groups.count) groups · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) reclaimable")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            if kind == .similar, model.summary.pendingAnalysisCount > 0 {
                Label("Still analyzing \(model.summary.pendingAnalysisCount) items", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else if kind == .similar, model.analysisSettings.policy == .selectedFolders {
                Label("Only analyzed folders are compared.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if groups.isEmpty && !isLoading {
            ContentUnavailableView {
                Label(kind == .identical ? "No Identical Files" : "No Similar Images", systemImage: "checkmark.seal")
            } description: {
                Text(kind == .identical
                     ? "Files with the same content (SHA-256) are listed here."
                     : "Images that look nearly the same (resized, re-encoded or lightly edited) are listed here.")
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(groups) { group in
                        DuplicateGroupCard(group: group)
                    }
                }
                .padding(16)
            }
        }
    }

    private func load() async {
        guard let session = model.session else { return }
        isLoading = true
        defer { isLoading = false }
        // Small delay so bursts of library changes trigger one reload.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        do {
            groups = try await session.duplicateGroups(kind)
        } catch {
            model.present(error)
        }
    }
}

private struct DuplicateGroupCard: View {
    @Environment(AppModel.self) private var model
    let group: DuplicateGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(group.assets.count) files")
                    .font(.headline)
                Text(verbatim: "· " + ByteCountFormatter.string(fromByteCount: group.reclaimableBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
                Spacer()
                if let keep = group.assets.first?.id {
                    Button("Keep First, Trash Others") { model.resolveDuplicates(group, keeping: keep) }
                        .help(Text("Keeps the highest-resolution file and moves the others to Trash"))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(group.assets.enumerated()), id: \.element.id) { index, asset in
                        DuplicateTile(asset: asset, isSuggestedKeep: index == 0, group: group)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }
}

private struct DuplicateTile: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    let isSuggestedKeep: Bool
    let group: DuplicateGroup
    @State private var thumbnail: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Color.secondary.opacity(0.1)
                    }
                }
                .frame(width: 160, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                if isSuggestedKeep {
                    Text("Keep")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.green))
                        .foregroundStyle(.white)
                        .padding(6)
                }
            }
            Text(verbatim: asset.fileName)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: details)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: asset.relativePath)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(width: 160)
        .contentShape(Rectangle())
        .contextMenu {
            if let id = asset.id {
                Button("Keep This, Trash Others") { model.resolveDuplicates(group, keeping: id) }
                Button("Move to Trash") { model.trash([id]) }
                Divider()
            }
            Button("Open with Default App") {
                if let session = model.session { NSWorkspace.shared.open(session.fileURL(for: asset)) }
            }
            Button("Reveal in Finder") {
                if let session = model.session { NSWorkspace.shared.activateFileViewerSelecting([session.fileURL(for: asset)]) }
            }
        }
        .task(id: asset.contentVersion) {
            thumbnail = try? await model.session?.thumbnails.thumbnail(for: asset, size: .small)
        }
    }

    private var details: String {
        var parts: [String] = []
        if let width = asset.width, let height = asset.height { parts.append("\(width) × \(height)") }
        parts.append(ByteCountFormatter.string(fromByteCount: asset.fileSize, countStyle: .file))
        return parts.joined(separator: " · ")
    }
}
