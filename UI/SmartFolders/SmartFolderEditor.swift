import RefbinCore
import SwiftUI

/// Sheet for creating or editing a smart folder's rules, with a live match count.
struct SmartFolderEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var folder: SmartFolder
    @State private var matchCount: Int?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(folder.id == nil ? "New Smart Folder" : "Edit Smart Folder")
                .font(.title3.bold())

            TextField(text: $folder.name) { Text("Name") }
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 6) {
                Text("Match")
                Picker(selection: $folder.filter.match) {
                    Text("all").tag(AssetFilter.Match.all)
                    Text("any").tag(AssetFilter.Match.any)
                } label: {
                    EmptyView()
                }
                .labelsHidden()
                .fixedSize()
                Text("of the following conditions:")
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach($folder.filter.conditions) { $condition in
                        ConditionRow(condition: $condition) {
                            folder.filter.conditions.removeAll { $0.id == condition.id }
                        }
                    }
                    if folder.filter.conditions.isEmpty {
                        Text("No conditions: every item matches.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(minHeight: 140, maxHeight: 320)

            HStack {
                Button {
                    folder.filter.conditions.append(FilterCondition(field: .tags))
                } label: {
                    Label("Add Condition", systemImage: "plus")
                }
                Spacer()
            }

            TextField(text: $folder.searchText, prompt: Text("Also contains text (optional)")) { EmptyView() }
                .textFieldStyle(.roundedBorder)

            Divider()

            HStack {
                if let matchCount {
                    Text("\(matchCount) items match")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(folder.id == nil ? "Create" : "Save") {
                    isSaving = true
                    Task {
                        if await model.saveSmartFolder(folder) { dismiss() }
                        isSaving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder.name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
            }
        }
        .padding(20)
        .frame(width: 640)
        .task(id: folder.filter) { await countMatches() }
        .task(id: folder.searchText) { await countMatches() }
    }

    private func countMatches() async {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, let session = model.session else { return }
        // Count with the same SQL the smart folder will use, through a temporary quick filter.
        let query = AssetQuery(scope: .all, text: folder.searchText, filter: folder.filter)
        matchCount = (try? await session.assets(matching: query))?.count
    }
}

/// One editable rule: field · operator · value.
private struct ConditionRow: View {
    @Environment(AppModel.self) private var model
    @Binding var condition: FilterCondition
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Picker(selection: fieldBinding) {
                ForEach(FilterCondition.Field.allCases, id: \.self) { field in
                    Text(verbatim: field.localizedName).tag(field)
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .frame(width: 150)

            if condition.field.operators.count > 1 {
                Picker(selection: $condition.op) {
                    ForEach(condition.field.operators, id: \.self) { op in
                        Text(verbatim: op.localizedName).tag(op)
                    }
                } label: {
                    EmptyView()
                }
                .labelsHidden()
                .frame(width: 160)
            }

            if condition.op.takesValue {
                valueEditor
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer()
            }

            Button(action: remove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help(Text("Remove Condition"))
        }
    }

    /// Switching the field resets the operator to that field's default.
    private var fieldBinding: Binding<FilterCondition.Field> {
        Binding(
            get: { condition.field },
            set: { field in
                guard field != condition.field else { return }
                condition.field = field
                condition.op = field.operators[0]
                switch field {
                case .rating: condition.number = 4
                case .color:
                    condition.number = FilterCondition.defaultColorTolerance
                    if LabColor(hex: condition.text) == nil { condition.text = "#E53935" }
                case .orientation: condition.text = FilterCondition.Orientation.landscape.rawValue
                case .importedDate: condition.number = 7
                default: break
                }
            })
    }

    @ViewBuilder
    private var valueEditor: some View {
        switch condition.field {
        case .anyText, .name, .note, .sourceURL, .ocrText:
            TextField(text: $condition.text) { EmptyView() }
                .textFieldStyle(.roundedBorder)

        case .rating:
            Picker(selection: $condition.number) {
                ForEach(0...5, id: \.self) { stars in
                    Text(verbatim: stars == 0 ? "–" : String(repeating: "★", count: stars)).tag(Double(stars))
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .fixedSize()

        case .fileSize, .width, .height:
            TextField(value: $condition.number, format: .number) { EmptyView() }
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)

        case .importedDate:
            HStack {
                TextField(value: $condition.number, format: .number) { EmptyView() }
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                Text("days")
            }

        case .orientation:
            Picker(selection: $condition.text) {
                ForEach(FilterCondition.Orientation.allCases, id: \.self) { orientation in
                    Text(verbatim: orientation.localizedName).tag(orientation.rawValue)
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .fixedSize()

        case .tags:
            MultiPickMenu(
                options: model.tagCatalog.tags.compactMap { usage in usage.tag.id.map { ($0, usage.tag.name) } },
                selection: $condition.ids,
                emptyTitle: String(localized: "Choose Tags"))

        case .tagGroup:
            MultiPickMenu(
                options: model.tagCatalog.groups.compactMap { group in group.id.map { ($0, group.name) } },
                selection: $condition.ids,
                emptyTitle: String(localized: "Choose Tag Groups"))

        case .folder:
            MultiPickMenu(
                options: flattenedFolders(model.folders, depth: 0),
                selection: $condition.ids,
                emptyTitle: String(localized: "Choose Folders"))

        case .format:
            MultiPickMenu(
                options: SupportedFormat.all.enumerated().map { (Int64($0.offset), $0.element.fileExtension.uppercased()) },
                selection: Binding(
                    get: { condition.strings.compactMap { ext in SupportedFormat.all.firstIndex { $0.fileExtension == ext }.map(Int64.init) } },
                    set: { condition.strings = $0.map { SupportedFormat.all[Int($0)].fileExtension } }),
                emptyTitle: String(localized: "Choose Formats"))

        case .color:
            HStack(spacing: 8) {
                ColorPicker(selection: colorBinding, supportsOpacity: false) { EmptyView() }
                    .labelsHidden()
                Text(verbatim: condition.text).monospaced()
                Stepper(value: $condition.number, in: 2...40, step: 1) {
                    Text("ΔE ≤ \(Int(condition.number))")
                        .monospacedDigit()
                }
                .help(Text("Color tolerance: smaller is stricter"))
            }
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { LabColor(hex: condition.text).map { Color(cgColor: $0.cgColor) } ?? .red },
            set: { newValue in
                guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
                condition.text = LabColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent).hex
            })
    }

    private func flattenedFolders(_ nodes: [FolderNode], depth: Int) -> [(Int64, String)] {
        nodes.flatMap { node -> [(Int64, String)] in
            [(node.id, String(repeating: "    ", count: depth) + node.folder.name)]
                + flattenedFolders(node.children ?? [], depth: depth + 1)
        }
    }
}

/// A menu of checkable options whose label summarises the selection.
private struct MultiPickMenu: View {
    let options: [(Int64, String)]
    @Binding var selection: [Int64]
    let emptyTitle: String

    var body: some View {
        Menu {
            if options.isEmpty {
                Text("Nothing to choose from yet")
            }
            ForEach(options, id: \.0) { option in
                Button {
                    if let index = selection.firstIndex(of: option.0) {
                        selection.remove(at: index)
                    } else {
                        selection.append(option.0)
                    }
                } label: {
                    check(selection.contains(option.0), Text(verbatim: option.1))
                }
            }
        } label: {
            Text(verbatim: summary)
                .lineLimit(1)
        }
        .frame(maxWidth: 260)
    }

    private var summary: String {
        let names = options.filter { selection.contains($0.0) }.map { $0.1.trimmingCharacters(in: .whitespaces) }
        return names.isEmpty ? emptyTitle : names.joined(separator: ", ")
    }
}
