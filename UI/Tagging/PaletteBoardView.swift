import AppKit
import RefbinCore
import SwiftUI

/// Palette Board: the dominant colours of the items selected in the gallery. Follows the
/// selection live; clicking a colour tags items with its name.
struct PaletteBoardView: View {
    static let windowID = "palette-board"
    /// Cards shown at once; colours are still summarized for the whole selection.
    static let cardLimit = 120

    @Environment(AppModel.self) private var model
    @State private var colors: [AssetID: [DominantColor]] = [:]
    @State private var tagged: [AssetID: ColorName] = [:]
    @State private var reloadToken = 0

    var body: some View {
        let assets = model.taggableSelection
        Group {
            if model.session == nil || assets.isEmpty {
                ContentUnavailableView {
                    Label("No Items Selected", systemImage: "swatchpalette")
                } description: {
                    Text("Select items in the gallery to see their colors here. Click a color to tag items with its name.")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary(assets)
                        commonColors(assets)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                            ForEach(assets.prefix(Self.cardLimit), id: \.id) { asset in
                                card(asset)
                            }
                        }
                        if assets.count > Self.cardLimit {
                            Text("Showing the first \(Self.cardLimit) of \(assets.count) items.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 460, minHeight: 360)
        .navigationTitle(Text("Palette Board"))
        .toolbar {
            ToolbarItem {
                Menu {
                    let palette = exportPalette(assets)
                    ForEach(ExportPalette.Format.allCases, id: \.self) { format in
                        Button(Self.title(for: format)) { copy(palette.code(format), format: format) }
                    }
                    .disabled(palette.entries.isEmpty)
                } label: {
                    Label("Copy Palette", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .help(Text("Copy the main colors of the selection as code"))
            }
            ToolbarItem {
                Button {
                    reloadToken += 1
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .help(Text("Reload colors; Refbin analyzes new items in the background."))
            }
        }
        .task(id: TaskKey(ids: assets.compactMap(\.id), token: reloadToken)) {
            await load(assets.compactMap(\.id))
        }
    }

    // MARK: Copy Palette

    private func exportPalette(_ assets: [Asset]) -> ExportPalette {
        ExportPalette(images: assets.compactMap { $0.id.flatMap { colors[$0] } })
    }

    static func title(for format: ExportPalette.Format) -> LocalizedStringKey {
        switch format {
        case .cssVariables: "CSS Variables"
        case .tailwind: "Tailwind Config"
        case .swiftUI: "SwiftUI Colors"
        case .svg: "SVG Swatch Card"
        }
    }

    private func copy(_ code: String, format: ExportPalette.Format) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if format == .svg {
            // Design apps paste the image; editors get the markup.
            let item = NSPasteboardItem()
            item.setString(code, forType: .string)
            item.setData(Data(code.utf8), forType: NSPasteboard.PasteboardType("public.svg-image"))
            pasteboard.writeObjects([item])
        } else {
            pasteboard.setString(code, forType: .string)
        }
    }

    private struct TaskKey: Equatable {
        let ids: [AssetID]
        let token: Int
    }

    private func load(_ ids: [AssetID]) async {
        guard let session = model.session else { return }
        colors = (try? await session.dominantColors(for: ids)) ?? [:]
        tagged = tagged.filter { ids.contains($0.key) }
    }

    // MARK: - Summary

    private func summary(_ assets: [Asset]) -> some View {
        let size = assets.reduce(Int64(0)) { $0 + $1.fileSize }
        var formats: [String: Int] = [:]
        for asset in assets { formats[asset.fileExtension.uppercased(), default: 0] += 1 }
        let formatText = formats.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("\(assets.count) items")
                Text(verbatim: "·").foregroundStyle(.secondary)
                Text(verbatim: size.formatted(.byteCount(style: .file)))
            }
            .font(.headline)
            Text(verbatim: formatText).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Colour names across the selection, most common first.
    private func commonColors(_ assets: [Asset]) -> some View {
        var holders: [ColorName: [AssetID]] = [:]
        for asset in assets {
            guard let id = asset.id else { continue }
            for name in Set((colors[id] ?? []).filter { $0.ratio >= 0.08 }.map { ColorName.nearest(to: $0.color) }) {
                holders[name, default: []].append(id)
            }
        }
        let ranked = holders.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key.rawValue < $1.key.rawValue }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Colors in the Selection").font(.subheadline.weight(.semibold))
            if ranked.isEmpty {
                Text("No colors yet. Refbin analyzes new items in the background.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                FlowLayout(horizontalSpacing: 6) {
                    ForEach(ranked, id: \.key) { name, ids in
                        Button {
                            Task {
                                if await model.tag(ids, with: name) {
                                    for id in ids { tagged[id] = name }
                                    model.notify(String(localized: "Tagged “\(name.tagName)”"),
                                                 String(localized: "\(ids.count) items"))
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(Color(cgColor: name.reference.cgColor))
                                    .overlay(Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1))
                                    .frame(width: 12, height: 12)
                                Text(verbatim: name.tagName)
                                Text(verbatim: "\(ids.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.1), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Tag every selected item that contains this color"))
                    }
                }
            }
        }
    }

    // MARK: - Cards

    private func card(_ asset: Asset) -> some View {
        let id = asset.id ?? -1
        let palette = colors[id] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            BoardThumbnail(asset: asset)
                .frame(height: 110)
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: 6))
            Text(verbatim: asset.fileName).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if palette.isEmpty {
                Text("No colors yet").font(.caption).foregroundStyle(.secondary).frame(height: 28)
            } else {
                GeometryReader { geometry in
                    let total = palette.reduce(0) { $0 + max($1.ratio, 0.04) }
                    HStack(spacing: 0) {
                        ForEach(Array(palette.enumerated()), id: \.offset) { _, dominant in
                            let name = ColorName.nearest(to: dominant.color)
                            Button {
                                Task { if await model.tag([id], with: name) { tagged[id] = name } }
                            } label: {
                                Rectangle().fill(Color(cgColor: dominant.color.cgColor))
                            }
                            .buttonStyle(.plain)
                            .frame(width: geometry.size.width * max(dominant.ratio, 0.04) / total)
                            .help(Text(verbatim: "\(dominant.color.hex) · \(name.tagName) · \(Int((dominant.ratio * 100).rounded()))%"))
                            .contextMenu {
                                Button("Tag “\(name.tagName)”") { Task { if await model.tag([id], with: name) { tagged[id] = name } } }
                                Button("Copy Hex") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(dominant.color.hex, forType: .string)
                                }
                                Button("Find Items with This Color") { model.filterByColor(dominant.color) }
                            }
                        }
                    }
                    .clipShape(.rect(cornerRadius: 5))
                }
                .frame(height: 28)
            }
            Group {
                if let name = tagged[id] {
                    Label("Tagged “\(name.tagName)”", systemImage: "checkmark").foregroundStyle(.green)
                } else {
                    Text(verbatim: " ")
                }
            }
            .font(.caption)
        }
        .padding(10)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
    }
}

/// Small cached thumbnail.
private struct BoardThumbnail: View {
    @Environment(AppModel.self) private var model
    let asset: Asset
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }
        }
        .task(id: asset.id) {
            guard let thumbnails = model.session?.thumbnails else { return }
            image = thumbnails.cachedThumbnail(for: asset, size: .small)
            if image == nil { image = try? await thumbnails.thumbnail(for: asset, size: .small) }
        }
    }
}
