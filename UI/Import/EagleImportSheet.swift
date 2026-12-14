import RefbinCore
import SwiftUI

/// Eagle migration: choose where the items go, follow progress, read the report.
struct EagleImportSheet: View {
    @Environment(AppModel.self) private var model
    let plan: EagleImportPlan

    @State private var destination: EagleImportPlan.Destination = .newManagedLibrary
    @State private var progress: EagleImportProgress?
    @State private var result: EagleImportResult?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            if let result {
                ResultReport(result: result)
            } else if let progress {
                ProgressSection(progress: progress)
            } else {
                destinationPicker
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(20)
        .frame(width: 500, height: 400)
        .onAppear {
            if model.canImportIntoCurrentLibrary { destination = .currentLibrary }
        }
        .interactiveDismissDisabled(task != nil && result == nil)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Migrate “\(plan.library.name)” from Eagle")
                    .font(.headline)
                Text("Items: \(plan.itemCount) · Folders: \(plan.library.folders.count) · Tag groups: \(plan.library.tagGroups.count)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(selection: $destination) {
                Text("Into a new managed library…").tag(EagleImportPlan.Destination.newManagedLibrary)
                Text("Into a new folder “\(plan.library.name)” in the current library")
                    .tag(EagleImportPlan.Destination.currentLibrary)
                    .disabled(!model.canImportIntoCurrentLibrary)
            } label: {
                Text("Destination")
            }
            .pickerStyle(.radioGroup)

            if !model.canImportIntoCurrentLibrary {
                Text("Only managed libraries can receive migrated files; mounted folders are left untouched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Folders, tags and tag groups, ratings, notes, source URLs, import dates and trashed items are carried over. Files are copied; the Eagle library is only read.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            if result != nil {
                Button("Done") { model.eagleImport = nil }
                    .keyboardShortcut(.defaultAction)
            } else if task != nil {
                Button("Stop") { task?.cancel() }
            } else {
                Button("Cancel", role: .cancel) { model.eagleImport = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Migrate") { start() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func start() {
        // Progress appears with the first update, i.e. after a location was chosen.
        task = Task {
            do {
                let outcome = try await model.runEagleImport(plan, to: destination) { update in
                    progress = update
                }
                if let outcome {
                    result = outcome
                } else {
                    progress = nil   // the location panel was cancelled
                }
            } catch is CancellationError {
                progress = nil
            } catch {
                progress = nil
                model.present(error)
            }
            task = nil
        }
    }
}

private struct ProgressSection: View {
    let progress: EagleImportProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            if progress.total > 0, progress.phase != .indexing {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                Text("\(progress.completed) of \(progress.total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
    }

    private var title: LocalizedStringKey {
        switch progress.phase {
        case .copying: "Copying files…"
        case .indexing: "Indexing copied files…"
        case .applyingMetadata: "Restoring tags, ratings and notes…"
        }
    }
}

private struct ResultReport: View {
    let result: EagleImportResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("\(result.importedCount) items migrated")
                    .font(.headline)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Group {
                if result.alreadyPresentCount > 0 {
                    Text("\(result.alreadyPresentCount) items were already here from an earlier migration; their tags and notes were refreshed.")
                }
                Text("Folders: \(result.folderCount) · Tags: \(result.tagCount) · New tag groups: \(result.tagGroupCount)")
                if result.trashedCount > 0 {
                    Text("\(result.trashedCount) items were in Eagle’s trash and are in Refbin’s Trash.")
                }
                if result.multiFolderCount > 0 {
                    Text("\(result.multiFolderCount) items were in several Eagle folders and were placed in the first one.")
                }
                if result.unsupportedCount > 0 {
                    Text("\(result.unsupportedCount) files were skipped because Refbin does not support their format: \(unsupportedList)")
                }
                if result.missingCount > 0 {
                    Text("\(result.missingCount) Eagle entries had no readable file and were skipped.")
                }
                if result.smartFolderCount > 0 {
                    Text("\(result.smartFolderCount) Eagle smart folders were not migrated; recreate them as Refbin smart folders.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unsupportedList: String {
        result.unsupported.sorted { $0.value > $1.value }
            .map { "\($0.key.uppercased()) (\($0.value))" }
            .joined(separator: ", ")
    }
}
