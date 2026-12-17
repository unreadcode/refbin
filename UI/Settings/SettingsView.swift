import AppKit
import SwiftUI

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            AnalysisSettingsView()
                .tabItem { Label("Analysis", systemImage: "text.viewfinder") }
                .tag("analysis")
            StorageSettingsView()
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag("storage")
            LocalAPISettingsView()
                .tabItem { Label("Local API", systemImage: "network") }
                .tag("api")
            MCPSettingsView()
                .tabItem { Label("MCP", systemImage: "sparkles") }
                .tag("mcp")
            PluginsSettingsView()
                .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
                .tag("plugins")
        }
        .frame(minWidth: SettingsLayout.width, idealWidth: SettingsLayout.width, maxWidth: SettingsLayout.width)
    }
}

/// Every Settings tab has the same width, so switching tabs never resizes the window
/// horizontally (only the height follows the content).
enum SettingsLayout {
    static let width: CGFloat = 560
}

extension View {
    /// Root layout of a Settings tab whose height follows its content.
    func settingsPane() -> some View {
        frame(minWidth: SettingsLayout.width, idealWidth: SettingsLayout.width, maxWidth: SettingsLayout.width)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage(AppAppearance.defaultsKey) private var appearance = AppAppearance.system
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model

        Form {
            Section {
                Picker(selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(verbatim: option.localizedName).tag(option)
                    }
                } label: {
                    Text("Appearance")
                }
                .onChange(of: appearance) { _, new in new.apply() }
            }

            Section {
                LabeledContent("Floating Dropzone shortcut") {
                    ShortcutRecorder(spec: Binding(
                        get: { model.dropzoneHotKey },
                        set: { model.setDropzoneHotKey($0) }
                    ))
                    .frame(width: 150, height: 24)
                }
                if model.hotKeyRegistrationFailed {
                    Text("This shortcut is already used by another app. Choose a different one.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Toggle("Show Refbin in the menu bar", isOn: $showMenuBarIcon)
            } footer: {
                Text("The dropzone floats above all windows. Drop files, folders or images from a browser onto it to add them to the current folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                @Bindable var updates = model.updates
                Toggle("Automatically check for updates", isOn: $updates.automaticallyChecks)
                LabeledContent {
                    Button("Check for Updates") {
                        openWindow(id: UpdateView.windowID)
                        model.updates.checkForUpdates(userInitiated: true)
                    }
                    .disabled(model.updates.phase.isBusy || model.updates.phase == .checking)
                } label: {
                    Text("Refbin \(model.updates.currentVersion)")
                    if let lastCheck = model.updates.lastCheck {
                        Text("Last checked \(lastCheck.formatted(.relative(presentation: .named)))")
                    }
                }
            } footer: {
                Text("Refbin asks GitHub for new releases at most once a day. Nothing else is sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settingsPane()
    }
}

/// Click, then press a key combination. Esc cancels, Delete clears.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var spec: HotKeySpec?

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onChange = { spec = $0 }
        button.spec = spec
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onChange = { spec = $0 }
        button.spec = spec
    }

    final class RecorderButton: NSButton {
        var onChange: ((HotKeySpec?) -> Void)?
        var spec: HotKeySpec? {
            didSet { if !isRecording { updateTitle() } }
        }
        private var isRecording = false {
            didSet { updateTitle() }
        }

        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(startRecording)
            updateTitle()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override var acceptsFirstResponder: Bool { true }

        @objc private func startRecording() {
            isRecording = true
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            isRecording = false
            return super.resignFirstResponder()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard isRecording else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else { return super.keyDown(with: event) }
            switch event.keyCode {
            case 53: // Escape cancels
                isRecording = false
            case 51, 117: // Delete clears
                isRecording = false
                spec = nil
                onChange?(nil)
            default:
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let label = (event.charactersIgnoringModifiers ?? "").uppercased()
                let candidate = HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: modifiers.rawValue,
                                           keyLabel: label.isEmpty ? "#\(event.keyCode)" : label)
                guard candidate.isValidGlobalShortcut else {
                    NSSound.beep()
                    return
                }
                isRecording = false
                spec = candidate
                onChange?(candidate)
            }
        }

        private func updateTitle() {
            if isRecording {
                title = String(localized: "Type Shortcut…")
            } else {
                title = spec?.displayString ?? String(localized: "Record Shortcut")
            }
        }
    }
}
