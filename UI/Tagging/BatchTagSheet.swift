import RefbinCore
import SwiftUI

/// Edit Tags & Rating: adds, removes or replaces tags and sets the rating of every
/// selected item at once.
struct BatchTagSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var ids: [AssetID] = []
    /// Existing tags of the selection and how many items carry each.
    @State private var existing: [(name: String, count: Int)] = []
    @State private var removed: Set<String> = []
    @State private var tagText = ""
    @State private var replacesTags = false
    @State private var rating = -1 // -1 keeps each item's rating

    private var edit: BatchTagEdit {
        BatchTagEdit(tags: BatchTagEdit.parseTags(tagText), replacesTags: replacesTags,
                     removedTags: replacesTags ? [] : Array(removed), rating: rating < 0 ? nil : rating)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit Tags & Rating").font(.headline)
                Text("\(ids.count) items selected").font(.callout).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)

            Form {
                Section {
                    TextField(replacesTags ? LocalizedStringKey("New tags") : LocalizedStringKey("Add tags"),
                              text: $tagText, prompt: Text("Comma-separated, e.g. moodboard, blue"))
                    Toggle("Replace all existing tags", isOn: $replacesTags)
                } footer: {
                    if replacesTags {
                        Text("Every selected item gets exactly these tags; leave the field empty to remove all tags.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if !replacesTags && !existing.isEmpty {
                    Section {
                        FlowLayout(horizontalSpacing: 6) {
                            ForEach(existing, id: \.name) { tag in
                                TagChip(name: tag.name, count: tag.count, total: ids.count, isRemoved: removed.contains(tag.name)) {
                                    if removed.contains(tag.name) { removed.remove(tag.name) } else { removed.insert(tag.name) }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text("Current Tags")
                    } footer: {
                        Text("Click a tag to remove it from every selected item.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("Rating", selection: $rating) {
                        Text("Keep").tag(-1)
                        Text(verbatim: "0").tag(0)
                        ForEach(1...5, id: \.self) { value in
                            Text(verbatim: String(repeating: "★", count: value)).tag(value)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(existing.count < 12)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    model.applyBatchEdit(edit, to: ids)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(edit.isEmpty || ids.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 480)
        .frame(minHeight: 360)
        .task {
            ids = model.taggableSelection.compactMap(\.id)
            guard let session = model.session, let tags = try? await session.tagNames(for: ids) else { return }
            var counts: [String: Int] = [:]
            for names in tags.values { for name in names { counts[name, default: 0] += 1 } }
            existing = counts.map { ($0.key, $0.value) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

private struct TagChip: View {
    let name: String
    let count: Int
    let total: Int
    let isRemoved: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isRemoved ? "minus.circle.fill" : "tag")
                    .foregroundStyle(isRemoved ? Color.red : Color.secondary)
                Text(verbatim: name).strikethrough(isRemoved)
                if count < total {
                    Text(verbatim: "\(count)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isRemoved ? Color.red.opacity(0.1) : Color.secondary.opacity(0.1), in: .capsule)
        }
        .buttonStyle(.plain)
        .help(count < total ? Text("On \(count) of the selected items") : Text("On every selected item"))
    }
}
