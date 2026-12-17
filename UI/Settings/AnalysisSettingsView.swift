import RefbinCore
import SwiftUI

/// What the current library analyses: which images, and which kinds of analysis. Saved in
/// the library itself, so each library keeps its own.
struct AnalysisSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if let library = model.currentDescriptor {
                Section {
                    Picker(selection: model.analysisPolicyBinding) {
                        ForEach(AnalysisPolicy.allCases, id: \.self) { policy in
                            Text(verbatim: policy.localizedName).tag(policy)
                        }
                    } label: {
                        Text("Analyze")
                    }
                } header: {
                    Text(verbatim: library.name)
                } footer: {
                    Text("Big libraries and external drives start with a basic index: names, sizes and exact duplicates. Analyze only the folders you search in by right-clicking them in the sidebar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker(selection: model.ocrModeBinding) {
                        ForEach(OCRMode.allCases, id: \.self) { mode in
                            Text(verbatim: mode.localizedName).tag(mode)
                        }
                    } label: {
                        Text("Text in images")
                    }
                    Toggle(isOn: model.similarityBinding) {
                        Text("Similar images and visual duplicates")
                    }
                    Toggle(isOn: model.colorsBinding) {
                        Text("Dominant colors")
                    }
                } footer: {
                    Text("Turning a kind off stops it at once and keeps what was already found. Turned back on, it picks up the images that do not have it yet. Similar-image search stores about 3 KB per image.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Toggle(isOn: model.pausedBinding) {
                        Text("Pause indexing and analysis")
                    }
                } footer: {
                    Text("Until you resume or close the library. Analyze Now still runs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Text("Open a library to choose what it analyzes.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .settingsPane()
    }
}

/// The analysis choices as a menu, in the sidebar's library switcher.
struct AnalysisMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Picker(selection: model.ocrModeBinding) {
                ForEach(OCRMode.allCases, id: \.self) { mode in
                    Text(verbatim: mode.localizedName).tag(mode)
                }
            } label: {
                Text("Text in images")
            }
            Toggle(isOn: model.similarityBinding) { Text("Similar images and visual duplicates") }
            Toggle(isOn: model.colorsBinding) { Text("Dominant colors") }
            Divider()
            Picker(selection: model.analysisPolicyBinding) {
                ForEach(AnalysisPolicy.allCases, id: \.self) { policy in
                    Text(verbatim: policy.localizedName).tag(policy)
                }
            } label: {
                Text("Analyze")
            }
            Divider()
            Toggle(isOn: model.pausedBinding) { Text("Pause indexing and analysis") }
        } label: {
            Text("Analysis")
        }
    }
}

extension AppModel {
    var analysisPolicyBinding: Binding<AnalysisPolicy> {
        Binding(get: { self.analysisSettings.policy }, set: { self.setAnalysisPolicy($0) })
    }

    var ocrModeBinding: Binding<OCRMode> {
        Binding(get: { self.analysisSettings.options.ocr }, set: { mode in
            var options = self.analysisSettings.options
            options.ocr = mode
            self.setAnalysisOptions(options)
        })
    }

    var similarityBinding: Binding<Bool> {
        Binding(get: { self.analysisSettings.options.similarity }, set: { on in
            var options = self.analysisSettings.options
            options.similarity = on
            self.setAnalysisOptions(options)
        })
    }

    var colorsBinding: Binding<Bool> {
        Binding(get: { self.analysisSettings.options.colors }, set: { on in
            var options = self.analysisSettings.options
            options.colors = on
            self.setAnalysisOptions(options)
        })
    }

    var pausedBinding: Binding<Bool> {
        Binding(get: { self.isBackgroundWorkPaused }, set: { self.setBackgroundWorkPaused($0) })
    }
}

extension OCRMode {
    var localizedName: String {
        switch self {
        case .off: String(localized: "Off")
        case .fast: String(localized: "Fast")
        case .accurate: String(localized: "Accurate")
        }
    }
}
