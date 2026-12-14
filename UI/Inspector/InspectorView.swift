import RefbinCore
import SwiftUI

struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = model.selectedAssets
        Group {
            if selected.count == 1, let asset = selected.first, let session = model.session {
                AssetInspector(asset: asset, session: session)
                    .id(asset.id)
            } else if selected.count > 1 {
                MultipleSelectionInspector(count: selected.count)
            } else {
                ContentUnavailableView("No Selection", systemImage: "sidebar.right")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct MultipleSelectionInspector: View {
    @Environment(AppModel.self) private var model
    let count: Int

    var body: some View {
        Form {
            Section {
                Text("\(count) items selected")
                    .font(.headline)
                LabeledContent("Rating") {
                    RatingControl(rating: 0) { model.setRating($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AssetInspector: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    let session: LibrarySession

    @State private var preview: CGImage?
    @State private var note: String
    @State private var sourceURL: String
    @State private var tagText: String
    @State private var fileName: String

    /// The inspector's content is rebuilt each time it opens, so start from what is already
    /// known (thumbnail in memory, the asset's fields, tags last shown) instead of a spinner
    /// and empty fields that fill in a frame later and shift the layout while it slides in.
    init(asset: Asset, session: LibrarySession) {
        self.asset = asset
        self.session = session
        let thumbnails = session.thumbnails
        _preview = State(initialValue: [ThumbnailSize.medium, .large, .small].lazy
            .compactMap { thumbnails.cachedThumbnail(for: asset, size: $0) }.first)
        _note = State(initialValue: asset.note)
        _sourceURL = State(initialValue: asset.sourceURL ?? "")
        _fileName = State(initialValue: asset.fileName)
        _tagText = State(initialValue: asset.id.flatMap { InspectorMemory.tags[$0] } ?? "")
    }

    var body: some View {
        Form {
            Section {
                previewImage
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .listRowInsets(EdgeInsets())
            }

            Section {
                TextField(text: $fileName) { Text("Name") }
                    .onSubmit(commitName)
                LabeledContent("Rating") {
                    RatingControl(rating: asset.rating) { rating in
                        model.update(assetID, with: AssetChange(rating: rating))
                    }
                }
                TextField(text: $tagText, prompt: Text("Comma-separated")) { Text("Tags") }
                    .onSubmit(commitTags)
            }

            Section("Notes") {
                // Grows from 3 to 6 lines; a scroller appears only past that.
                TextField(text: $note, prompt: Text("Add a note"), axis: .vertical) { EmptyView() }
                    .labelsHidden()
                    .lineLimit(3...6)
                    .onChange(of: note) { scheduleNoteCommit() }
            }

            Section("Source URL") {
                HStack {
                    TextField(text: $sourceURL, prompt: Text(verbatim: "https://")) { EmptyView() }
                        .labelsHidden()
                        .onSubmit(commitSourceURL)
                    if let url = URL(string: sourceURL), url.scheme?.hasPrefix("http") == true {
                        Link(destination: url) { Image(systemName: "arrow.up.forward.square") }
                            .help(Text("Open in Browser"))
                    }
                }
            }

            // Audio and fonts are not analysed: no colours, text or similarity.
            if asset.format?.isAnalyzable != false {
                AnalysisSections(asset: asset, session: session)
                DetectedCodesSection(asset: asset)
            }

            Section("Information") {
                LabeledContent("Format", value: asset.fileExtension.uppercased())
                LabeledContent("Kind", value: asset.kind.localizedName)
                if let width = asset.width, let height = asset.height {
                    LabeledContent("Dimensions", value: "\(width) × \(height)")
                }
                MediaDetailRows(asset: asset, url: session.fileURL(for: asset))
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: asset.fileSize, countStyle: .file))
                LabeledContent("Modified", value: asset.fileModifiedAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Added", value: asset.importedAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Path") {
                    Text(verbatim: asset.relativePath)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .truncationMode(.middle)
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([session.fileURL(for: asset)])
                }
            }
        }
        .formStyle(.grouped)
        .task(id: asset.contentVersion) {
            preview = try? await session.thumbnails.thumbnail(for: asset, size: .medium)
        }
        .task(id: asset.id) {
            fileName = asset.fileName
            note = asset.note
            sourceURL = asset.sourceURL ?? ""
            if let tags = try? await session.tags(for: assetID) {
                tagText = tags.map(\.name).joined(separator: ", ")
                InspectorMemory.remember(tags: tagText, for: assetID)
            }
        }
        .onDisappear(perform: flushPendingEdits)
    }

    private var assetID: AssetID { asset.id ?? -1 }

    @ViewBuilder
    private var previewImage: some View {
        if let preview {
            Image(decorative: preview, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .background {
                    if preview.hasAlphaChannel { CheckerboardBackground() }
                }
                .padding(8)
        } else {
            ProgressView()
        }
    }

    // MARK: Commit

    @State private var noteCommitTask: Task<Void, Never>?

    private func scheduleNoteCommit() {
        noteCommitTask?.cancel()
        noteCommitTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            commitNote()
        }
    }

    private func commitNote() {
        guard note != asset.note else { return }
        model.update(assetID, with: AssetChange(note: note))
    }

    private func commitSourceURL() {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (asset.sourceURL ?? "") else { return }
        model.update(assetID, with: AssetChange(sourceURL: .some(trimmed.isEmpty ? nil : trimmed)))
    }

    private func commitTags() {
        let names = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        model.setTags(names, for: assetID)
    }

    private func commitName() {
        guard fileName != asset.fileName else { return }
        model.update(assetID, with: AssetChange(fileName: fileName))
    }

    private func flushPendingEdits() {
        noteCommitTask?.cancel()
        commitNote()
        commitSourceURL()
    }
}

/// Five clickable stars; clicking the current rating clears it.
struct RatingControl: View {
    let rating: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    onChange(value == rating ? 0 : value)
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .foregroundStyle(value <= rating ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("\(value) stars"))
            }
        }
    }
}

/// Dominant colours, recognised text and "find similar", from the background analysis.
private struct AnalysisSections: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    let session: LibrarySession
    @State private var info: AssetAnalysisInfo

    init(asset: Asset, session: LibrarySession) {
        self.asset = asset
        self.session = session
        _info = State(initialValue: asset.id.flatMap { InspectorMemory.analysis[$0] } ?? AssetAnalysisInfo())
    }
    @State private var didCopy = false

    var body: some View {
        Section {
            if info.colors.isEmpty {
                pendingOrEmpty(String(localized: "No colors"))
            } else {
                HStack(spacing: 10) {
                    ForEach(Array(info.colors.enumerated()), id: \.offset) { _, dominant in
                        VStack(spacing: 3) {
                            Swatch(color: dominant.color, size: 26, isSelected: model.quickFilter.color?.hex == dominant.color.hex) {
                                model.filterByColor(dominant.color)
                            }
                            .contextMenu {
                                Button("Copy Hex") { copy(dominant.color.hex) }
                                Button("Find Items with This Color") { model.filterByColor(dominant.color) }
                            }
                            Text(dominant.ratio, format: .percent.precision(.fractionLength(0)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .help(Text("Click a color to find items with a similar color"))
            }
            Button {
                if let id = asset.id { model.findSimilar(to: id) }
            } label: {
                Label("Find Similar Images", systemImage: "photo.stack")
            }
            .disabled(!info.hasFeaturePrint)
        } header: {
            Text("Colors")
        }

        Section {
            if info.ocrText.isEmpty {
                pendingOrEmpty(String(localized: "No text found"))
            } else {
                ScrollView {
                    Text(verbatim: info.ocrText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        } header: {
            HStack {
                Text("Text in Image")
                Spacer()
                if !info.ocrText.isEmpty {
                    Button {
                        copy(info.ocrText)
                        didCopy = true
                    } label: {
                        Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help(Text("Copy the recognized text"))
                }
            }
        }
        .task(id: asset.id) {
            guard let id = asset.id else { return }
            do {
                for try await update in session.observeAnalysis(for: id) {
                    info = update
                    InspectorMemory.remember(analysis: update, for: id)
                }
            } catch {}
        }
        .onChange(of: info.ocrText) { didCopy = false }
    }

    @ViewBuilder
    private func pendingOrEmpty(_ emptyText: String) -> some View {
        switch info.state {
        case .pending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Analyzing…").foregroundStyle(.secondary)
            }
        case .failed:
            Text("This file could not be analyzed.").foregroundStyle(.secondary)
        case .ready:
            Text(verbatim: emptyText).foregroundStyle(.secondary)
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// QR codes and barcodes, read when the item is shown (not during indexing). Hidden when
/// the image has none.
private struct DetectedCodesSection: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    @State private var codes: [DetectedCode] = []

    var body: some View {
        Group {
            if !codes.isEmpty {
                Section {
                    DetectedCodesList(codes: codes)
                } header: {
                    Text(codes.count == 1 ? LocalizedStringKey("Code Found") : LocalizedStringKey("Codes Found"))
                }
            }
        }
        .task(id: asset.id) {
            codes = []
            codes = await model.detectedCodes(for: asset)
        }
    }
}

/// Duration for video / audio, family and faces for fonts. Read lazily from the file.
private struct MediaDetailRows: View {
    let asset: Asset
    let url: URL
    @State private var duration: Double?
    @State private var font: (name: String, family: String, faces: Int)?

    var body: some View {
        Group {
            if let duration {
                LabeledContent("Duration", value: GalleryFormatting.duration(duration))
            }
            if let font {
                LabeledContent("Font", value: font.name)
                LabeledContent("Family", value: font.family)
                if font.faces > 1 {
                    LabeledContent("Faces", value: "\(font.faces)")
                }
            }
        }
        .task(id: "\(asset.id ?? 0)-\(asset.contentVersion)") {
            duration = nil
            font = nil
            if asset.format?.isTimeBased == true {
                duration = await MediaProbe.duration(of: url)
            } else if asset.kind == .font {
                font = MediaRenderer.fontInfo(at: url)
            }
        }
    }
}

/// What the inspector last showed for recent assets, so reopening it draws the same content
/// on its first frame; the live values replace it as soon as they load.
@MainActor
private enum InspectorMemory {
    private static let limit = 64
    private(set) static var tags: [AssetID: String] = [:]
    private(set) static var analysis: [AssetID: AssetAnalysisInfo] = [:]

    static func remember(tags text: String, for id: AssetID) {
        if tags.count >= limit, tags[id] == nil { tags.removeAll(keepingCapacity: true) }
        tags[id] = text
    }

    static func remember(analysis info: AssetAnalysisInfo, for id: AssetID) {
        if analysis.count >= limit, analysis[id] == nil { analysis.removeAll(keepingCapacity: true) }
        analysis[id] = info
    }
}
