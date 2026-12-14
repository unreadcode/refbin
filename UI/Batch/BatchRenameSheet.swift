import RefbinCore
import SwiftUI

/// Rename the selection with a token template; live preview of the first results.
struct BatchRenameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("batchRenamePattern") private var pattern = "{name}_{n:3}"
    @State private var startNumber = 1
    @State private var isRenaming = false

    private var assets: [Asset] { model.orderedSelectedAssets }
    private var template: RenameTemplate { RenameTemplate(pattern: pattern, startNumber: startNumber) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename \(assets.count) items")
                .font(.headline)

            Form {
                TextField(text: $pattern) { Text("Template") }
                    .font(.body.monospaced())
                LabeledContent("Insert") {
                    HStack(spacing: 4) {
                        ForEach(RenameTemplate.tokens, id: \.self) { token in
                            Button {
                                pattern += token
                            } label: {
                                Text(verbatim: token).font(.caption.monospaced())
                            }
                            .controlSize(.small)
                        }
                    }
                }
                Stepper(value: $startNumber, in: 0...999_999) {
                    LabeledContent("Start numbering at") {
                        Text(startNumber, format: .number.grouping(.never))
                            .monospacedDigit()
                    }
                }
            }
            .formStyle(.columns)

            Text("{name} original name · {n} number · {n:3} padded number · {date} today · {mdate} modified date · {w} {h} pixel size. The extension is kept.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(assets.prefix(6).enumerated()), id: \.offset) { index, asset in
                        HStack(spacing: 6) {
                            Text(verbatim: asset.fileName)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text(verbatim: template.fileName(for: asset, index: index))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if assets.count > 6 {
                        Text(verbatim: "…")
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(4)
            } label: {
                Text("Preview")
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    isRenaming = true
                    Task {
                        await model.batchRename(template: template)
                        isRenaming = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(assets.isEmpty || pattern.trimmingCharacters(in: .whitespaces).isEmpty || isRenaming)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
