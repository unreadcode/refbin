import RefbinCore
import SwiftUI

/// Horizontal filter strip under the toolbar: colour palette, rating, tags, format,
/// notes and source URL, plus the active "similar images" reference.
struct FilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            // Wraps onto a second row instead of clipping, so every label stays whole
            // at any window width.
            FlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                    if let target = model.similarityTarget {
                        SimilarityChip(label: target.label) { model.clearSimilarity() }
                    }

                    ColorPalette(selection: $model.quickFilter.color, tolerance: $model.quickFilter.colorTolerance)

                    RatingMenu(rating: $model.quickFilter.rating)
                    TagFilterMenu()
                    FormatMenu(formats: $model.quickFilter.formats)
                    PresenceMenu(
                        title: String(localized: "Notes"),
                        systemImage: "note.text",
                        presentTitle: String(localized: "Has Notes"),
                        missingTitle: String(localized: "No Notes"),
                        presence: $model.quickFilter.note)
                    SourceMenu(presence: $model.quickFilter.source, contains: $model.quickFilter.sourceContains)
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if model.quickFilter.isActive || model.similarityTarget != nil {
                HStack(spacing: 12) {
                    if model.analysisSettings.policy == .selectedFolders,
                       model.quickFilter.color != nil || model.similarityTarget != nil {
                        Label("Colors and similar images are only searched in analyzed folders.", systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Clear Filters") {
                        model.quickFilter = QuickFilter()
                        model.clearSimilarity()
                    }
                    .buttonStyle(.link)
                    if model.quickFilter.isActive {
                        Button("Save as Smart Folder…") { model.newSmartFolder(fromCurrentFilter: true) }
                            .buttonStyle(.link)
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            Divider()
        }
        .background(.bar)
    }
}

// MARK: - Pieces

private struct SimilarityChip: View {
    let label: String
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo.stack")
            Text("Similar to “\(label)”")
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220)
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .help(Text("Stop ranking by similarity"))
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
    }
}

/// Preset colour swatches, a custom colour well and the tolerance menu.
struct ColorPalette: View {
    @Binding var selection: LabColor?
    @Binding var tolerance: Double

    /// Twelve frequent hues (one per colour name); the colour well covers the rest.
    static let presets = [
        "#E53935", "#FB8C00", "#FDD835", "#43A047", "#00ACC1", "#1E88E5",
        "#8E24AA", "#D81B60", "#6D4C41", "#9E9E9E", "#212121", "#FAFAFA",
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.presets, id: \.self) { hex in
                let color = LabColor(hex: hex)!
                Swatch(color: color, size: 13, isSelected: selection?.hex == hex) {
                    selection = selection?.hex == hex ? nil : color
                }
            }

            ColorPicker(selection: customBinding, supportsOpacity: false) { EmptyView() }
                .labelsHidden()
                .help(Text("Pick any color"))

            if let selection {
                Menu {
                    Picker(selection: $tolerance) {
                        Text("Exact").tag(6.0)
                        Text("Close").tag(FilterCondition.defaultColorTolerance)
                        Text("Loose").tag(25.0)
                    } label: {
                        Text("Color Tolerance")
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Clear Color") { self.selection = nil }
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color(cgColor: selection.cgColor)).frame(width: 10, height: 10)
                        Text(verbatim: selection.hex).monospaced()
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private var customBinding: Binding<Color> {
        Binding(
            get: { selection.map { Color(cgColor: $0.cgColor) } ?? .gray },
            set: { newValue in
                guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
                selection = LabColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
            })
    }
}

struct Swatch: View {
    let color: LabColor
    var size: CGFloat = 16
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(cgColor: color.cgColor))
                // Keeps the black and white swatches from vanishing into a matching background.
                .overlay(Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1))
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: isSelected ? 2 : 0).padding(-3))
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: color.hex))
        .accessibilityLabel(Text(verbatim: color.hex))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FilterMenuLabel: View {
    let title: String
    let systemImage: String
    let isActive: Bool

    var body: some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(isActive ? Color.accentColor : .primary)
    }
}

private struct RatingMenu: View {
    @Binding var rating: QuickFilter.RatingFilter

    var body: some View {
        Menu {
            Button { rating = .any } label: { check(rating == .any, Text("Any Rating")) }
            Button { rating = .unrated } label: { check(rating == .unrated, Text("Unrated")) }
            Divider()
            ForEach(1...5, id: \.self) { stars in
                Button { rating = .atLeast(stars) } label: {
                    check(rating == .atLeast(stars), Text(verbatim: String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars)))
                }
            }
        } label: {
            FilterMenuLabel(title: title, systemImage: "star", isActive: rating != .any)
        }
        .fixedSize()
    }

    private var title: String {
        switch rating {
        case .any: String(localized: "Rating")
        case .unrated: String(localized: "Unrated")
        case let .atLeast(stars): String(localized: "\(stars)+ Stars")
        }
    }
}

private struct TagFilterMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let filter = model.quickFilter
        let catalog = model.tagCatalog
        Menu {
            if catalog.tags.isEmpty {
                Text("No tags yet")
            }
            ForEach(catalog.groups) { group in
                if let groupID = group.id {
                    Menu {
                        Button {
                            model.toggleTagGroupFilter(groupID)
                        } label: {
                            check(filter.tagGroupIDs.contains(groupID), Text("Any Tag in “\(group.name)”"))
                        }
                        Divider()
                        tagButtons(catalog.tags(in: groupID), filter: filter)
                    } label: {
                        Text(verbatim: group.name)
                    }
                }
            }
            tagButtons(catalog.tags(in: nil), filter: filter)
            Divider()
            Toggle(isOn: Bindable(model).quickFilter.matchAllTags) { Text("Match All Selected Tags") }
            if !filter.tagIDs.isEmpty || !filter.tagGroupIDs.isEmpty {
                Button("Clear Tag Filter") {
                    model.quickFilter.tagIDs = []
                    model.quickFilter.tagGroupIDs = []
                }
            }
            Divider()
            Button("Manage Tags…") { model.isTagManagerPresented = true }
        } label: {
            FilterMenuLabel(title: title(filter), systemImage: "tag", isActive: !filter.tagIDs.isEmpty || !filter.tagGroupIDs.isEmpty)
        }
        .fixedSize()
    }

    @ViewBuilder
    private func tagButtons(_ tags: [TagUsage], filter: QuickFilter) -> some View {
        ForEach(tags, id: \.tag.id) { usage in
            if let id = usage.tag.id {
                Button {
                    model.toggleTagFilter(id)
                } label: {
                    check(filter.tagIDs.contains(id), Text(verbatim: "\(usage.tag.name)  (\(usage.count))"))
                }
            }
        }
    }

    private func title(_ filter: QuickFilter) -> String {
        let count = filter.tagIDs.count + filter.tagGroupIDs.count
        return count == 0 ? String(localized: "Tags") : String(localized: "Tags (\(count))")
    }
}

private struct FormatMenu: View {
    @Binding var formats: Set<String>

    var body: some View {
        Menu {
            ForEach(AssetKind.allCases.filter { kind in SupportedFormat.all.contains { $0.kind == kind } }, id: \.self) { kind in
                let extensions = SupportedFormat.all.filter { $0.kind == kind }.map(\.fileExtension)
                Menu {
                    Button {
                        let all = Set(extensions)
                        if all.isSubset(of: formats) { formats.subtract(all) } else { formats.formUnion(all) }
                    } label: {
                        check(Set(extensions).isSubset(of: formats), Text("All \(kind.localizedName) Formats"))
                    }
                    Divider()
                    ForEach(extensions, id: \.self) { ext in
                        Button {
                            if formats.contains(ext) { formats.remove(ext) } else { formats.insert(ext) }
                        } label: {
                            check(formats.contains(ext), Text(verbatim: ext.uppercased()))
                        }
                    }
                } label: {
                    check(!formats.isDisjoint(with: extensions), Text(verbatim: kind.localizedName))
                }
            }
            if !formats.isEmpty {
                Divider()
                Button("Any Format") { formats = [] }
            }
        } label: {
            FilterMenuLabel(
                title: formatTitle,
                systemImage: "doc",
                isActive: !formats.isEmpty)
        }
        .fixedSize()
    }
}

extension FormatMenu {
    /// "Format", a short list, or a count when many formats are selected (keeps the pill narrow).
    fileprivate var formatTitle: String {
        if formats.isEmpty { return String(localized: "Format") }
        if formats.count <= 2 { return formats.sorted().map { $0.uppercased() }.joined(separator: ", ") }
        return String(localized: "Formats (\(formats.count))")
    }
}

private struct PresenceMenu: View {
    let title: String
    let systemImage: String
    let presentTitle: String
    let missingTitle: String
    @Binding var presence: QuickFilter.Presence

    var body: some View {
        Menu {
            Button { presence = .any } label: { check(presence == .any, Text("Any")) }
            Button { presence = .present } label: { check(presence == .present, Text(verbatim: presentTitle)) }
            Button { presence = .missing } label: { check(presence == .missing, Text(verbatim: missingTitle)) }
        } label: {
            FilterMenuLabel(
                title: presence == .present ? presentTitle : presence == .missing ? missingTitle : title,
                systemImage: systemImage,
                isActive: presence != .any)
        }
        .fixedSize()
    }
}

private struct SourceMenu: View {
    @Binding var presence: QuickFilter.Presence
    @Binding var contains: String
    @State private var isEditing = false
    @State private var draft = ""

    var body: some View {
        Menu {
            Button { presence = .any } label: { check(presence == .any, Text("Any")) }
            Button { presence = .present } label: { check(presence == .present, Text("Has Source URL")) }
            Button { presence = .missing } label: { check(presence == .missing, Text("No Source URL")) }
            Divider()
            Button("Source Contains…") {
                draft = contains
                isEditing = true
            }
            if !contains.isEmpty {
                Button("Clear “\(contains)”") { contains = "" }
            }
        } label: {
            FilterMenuLabel(title: title, systemImage: "link", isActive: presence != .any || !contains.isEmpty)
        }
        .fixedSize()
        .alert(Text("Source Contains"), isPresented: $isEditing) {
            TextField(text: $draft, prompt: Text(verbatim: "pinterest.com")) { EmptyView() }
            Button("Apply") { contains = draft.trimmingCharacters(in: .whitespaces) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Show items whose source URL contains this text.")
        }
    }

    private var title: String {
        if !contains.isEmpty { return String(localized: "Source: \(contains)") }
        switch presence {
        case .any: return String(localized: "Source")
        case .present: return String(localized: "Has Source URL")
        case .missing: return String(localized: "No Source URL")
        }
    }
}

/// Menu item label with a leading checkmark when selected.
@ViewBuilder
func check(_ isOn: Bool, _ text: Text) -> some View {
    if isOn {
        Label { text } icon: { Image(systemName: "checkmark") }
    } else {
        text
    }
}

/// Left-aligned layout that wraps its children onto further rows when they don't fit.
struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + verticalSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size))
                x += size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if needed > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
