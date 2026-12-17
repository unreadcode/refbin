import RefbinCore
import SwiftUI

/// Disk space used by the current library: what gets analysed and the thumbnail cache.
struct StorageSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppModel.thumbnailCacheLimitKey) private var limitMB = AppModel.defaultThumbnailCacheLimitMB
    @State private var isClearing = false

    var body: some View {
        Form {
            if let library = model.currentDescriptor {
                Section {
                    Picker(selection: Binding(
                        get: { model.analysisSettings.policy },
                        set: { model.setAnalysisPolicy($0) }
                    )) {
                        ForEach(AnalysisPolicy.allCases, id: \.self) { policy in
                            Text(verbatim: policy.localizedName).tag(policy)
                        }
                    } label: {
                        Text("Analyze")
                    }
                } header: {
                    Text(verbatim: library.name)
                } footer: {
                    Text("Text recognition, colors and similar-image search take time and about 3 KB per image. For big libraries and external drives, analyze only the folders you search in: right-click a folder in the sidebar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent {
                        if let usage = model.thumbnailCacheUsage {
                            Text(verbatim: Self.bytes(usage))
                                .monospacedDigit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } label: {
                        Text("Thumbnail cache")
                    }
                    Picker(selection: Binding(
                        get: { limitMB },
                        set: { model.setThumbnailCacheLimit(megabytes: $0) }
                    )) {
                        ForEach(AppModel.thumbnailCacheLimitChoices, id: \.self) { megabytes in
                            Text(verbatim: Self.limitName(megabytes)).tag(megabytes)
                        }
                    } label: {
                        Text("Limit")
                    }
                    HStack {
                        Spacer()
                        Button {
                            isClearing = true
                            Task {
                                await model.clearThumbnailCache()
                                isClearing = false
                            }
                        } label: {
                            Text("Clear Thumbnail Cache")
                        }
                        .disabled(isClearing || model.thumbnailCacheUsage == 0)
                    }
                } footer: {
                    Text("Thumbnails are made again when they are shown. When the cache is full, the ones not shown for the longest time are removed first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Text("Open a library to see the space it uses.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .settingsPane()
        .task(id: model.currentDescriptor?.id) {
            await model.refreshThumbnailCacheUsage()
        }
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private static func limitName(_ megabytes: Int) -> String {
        guard megabytes > 0 else { return String(localized: "No Limit") }
        return ByteCountFormatter.string(fromByteCount: Int64(megabytes) << 20, countStyle: .memory)
    }
}

extension AnalysisPolicy {
    var localizedName: String {
        switch self {
        case .everything: String(localized: "Every image")
        case .selectedFolders: String(localized: "Only folders I choose")
        }
    }
}
