import RefbinCore
import SwiftUI

@main
struct RefbinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true

    var body: some Scene {
        Window("Refbin", id: "main") {
            ContentView()
                .environment(model)
                // The 1100 × 560 minimum window size is a constraint on the window's content
                // view (see `WindowChromeTuner`), not a SwiftUI frame: a minimum on the root
                // view also pins the gallery column while the inspector animates open.
                .task {
                    appDelegate.model = model
                    await model.bootstrap()
                }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            AppCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        Window("Palette Board", id: PaletteBoardView.windowID) {
            PaletteBoardView()
                .environment(model)
        }
        .defaultSize(width: 760, height: 560)

        Window("History", id: HistoryView.windowID) {
            HistoryView()
                .environment(model)
        }
        .defaultSize(width: 960, height: 620)

        Window("Plugin Console", id: PluginConsoleView.windowID) {
            PluginConsoleView()
                .environment(model)
        }
        .defaultSize(width: 760, height: 420)

        Window("Software Update", id: UpdateView.windowID) {
            UpdateView()
                .environment(model.updates)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent(model: model)
        } label: {
            Image(systemName: "tray.and.arrow.down.fill")
                .accessibilityLabel(Text("Refbin"))
        }
    }
}

/// Menu bar entry: quick collection without bringing up the main window.
private struct MenuBarContent: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.dropzone.isVisible ? LocalizedStringKey("Hide Dropzone") : LocalizedStringKey("Show Dropzone")) {
            model.dropzone.toggle()
        }
        if let shortcut = model.dropzoneHotKey {
            Text("Shortcut: \(shortcut.displayString)")
        }
        Button("Import from Clipboard") { model.importFromClipboard() }
            .disabled(model.session == nil)
        Divider()
        Button("Open Refbin") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Divider()
        Button("Quit Refbin") { NSApp.terminate(nil) }
    }
}
