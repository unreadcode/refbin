import AppKit
import RefbinCore
import SwiftUI

/// Convert / resize the selection into a folder outside the library.
struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var formatRaw = ExportFormat.jpeg.rawValue
    @AppStorage("exportQuality") private var quality = 0.85
    @AppStorage("exportResize") private var resize = false
    @AppStorage("exportMaxPixels") private var maxPixels = 2048
    @AppStorage("exportRemovePrivateMetadata") private var removesPrivateMetadata = true
    @State private var estimate: ExportEstimate?
    @State private var isEstimating = false

    @State private var progress: (done: Int, total: Int)?
    @State private var result: ExportResult?
    @State private var destination: URL?
    @State private var exportTask: Task<Void, Never>?

    private let formats = ExportFormat.available.filter { $0 != .tiff }
    private var format: ExportFormat { ExportFormat(rawValue: formatRaw).flatMap { formats.contains($0) ? $0 : nil } ?? .png }
    private var count: Int { model.selectedAssetIDs.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export \(count) items")
                .font(.headline)

            Form {
                Picker(selection: $formatRaw) {
                    ForEach(formats, id: \.self) { format in
                        Text(verbatim: format.displayName).tag(format.rawValue)
                    }
                } label: {
                    Text("Format")
                }
                .pickerStyle(.segmented)

                if format.supportsQuality {
                    LabeledContent("Quality") {
                        HStack {
                            Slider(value: $quality, in: 0.1...1)
                            Text(quality, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }

                Toggle("Limit size", isOn: $resize)
                if resize {
                    LabeledContent("Longest edge") {
                        HStack {
                            TextField(value: $maxPixels, format: .number.grouping(.never)) { EmptyView() }
                                .labelsHidden()
                                .frame(width: 80)
                            Text(verbatim: "px").foregroundStyle(.secondary)
                        }
                    }
                }

                Toggle(isOn: $removesPrivateMetadata) {
                    Text("Remove GPS and camera EXIF metadata")
                    Text("Location, capture date, camera and lens details are not written to the exported files.")
                }

                LabeledContent("Size") {
                    sizeEstimate
                }
            }
            .formStyle(.columns)

            if !format.supportsAlpha {
                Text("Transparent areas become white in JPEG.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !formats.contains(.webp) {
                Text("This Mac can read WebP but can’t write it, so WEBP isn’t offered.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                    Text("Exporting \(progress.done) of \(progress.total)…")
                        .font(.caption)
                }
            }

            if let result {
                HStack {
                    Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result.failures.isEmpty ? .green : .orange)
                    Text("Exported \(result.exported.count) items, \(result.failures.count) failed.")
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(result.exported.isEmpty ? [destination].compactMap { $0 } : result.exported)
                    }
                }
                .font(.callout)
            }

            HStack {
                Spacer()
                if result != nil {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) {
                        exportTask?.cancel()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Export…", action: chooseDestinationAndExport)
                        .keyboardShortcut(.defaultAction)
                        .disabled(count == 0 || progress != nil)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .task(id: options) {
            // Debounce slider drags, then encode a few items in memory.
            isEstimating = true
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let result = await model.exportEstimate(options: options)
            guard !Task.isCancelled else { return }
            estimate = result
            isEstimating = false
        }
    }

    private var options: ExportOptions {
        ExportOptions(format: format, quality: quality, maxPixelSize: resize ? max(16, maxPixels) : nil,
                      removesPrivateMetadata: removesPrivateMetadata)
    }

    @ViewBuilder
    private var sizeEstimate: some View {
        HStack(spacing: 6) {
            if let estimate {
                Text(verbatim: ByteCountFormatter.string(fromByteCount: estimate.originalBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: (estimate.isExact ? "" : "≈ ") + ByteCountFormatter.string(fromByteCount: estimate.estimatedBytes, countStyle: .file))
                    .fontWeight(.medium)
                if estimate.originalBytes > 0 {
                    let change = Double(estimate.estimatedBytes) / Double(estimate.originalBytes) - 1
                    Text(change, format: .percent.precision(.fractionLength(0)).sign(strategy: .always()))
                        .font(.caption)
                        .foregroundStyle(change <= 0 ? .green : .orange)
                }
            } else if !isEstimating {
                Text("Not available").foregroundStyle(.secondary)
            }
            if isEstimating {
                ProgressView().controlSize(.mini)
            }
        }
        .monospacedDigit()
        .help(Text(estimate?.isExact == false ? "Estimated from a few of the selected items." : "Size of the exported file."))
    }

    private func chooseDestinationAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.message = String(localized: "Choose a folder for the exported files.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url

        let options = self.options
        progress = (0, count)
        exportTask = Task {
            let outcome = await model.export(options: options, to: url) { done, total in
                Task { @MainActor in progress = (done, total) }
            }
            progress = nil
            result = outcome ?? ExportResult()
        }
    }
}
