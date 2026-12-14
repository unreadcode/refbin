import AppKit
import SwiftUI

/// End of the responder chain: ⌘V in the main window imports the clipboard when nothing
/// focused (a text field, the gallery) handled the paste itself.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    weak var model: AppModel?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the first window appears, so it never flashes in the other appearance.
        AppAppearance.stored.apply()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        PerfProbe.startIfRequested()
        // Check a look in the other appearance without changing the saved setting.
        switch ProcessInfo.processInfo.environment["REFBIN_DEBUG_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
    }

    @objc func paste(_ sender: Any?) {
        guard isMainWindowKey else { return }
        model?.pasteIntoLibrary()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)) {
            return isMainWindowKey && (model?.canPasteIntoLibrary ?? false)
        }
        return true
    }

    /// The library window (not Settings, the plugin console or a plugin canvas).
    private var isMainWindowKey: Bool {
        guard let window = NSApp.keyWindow, let identifier = window.identifier?.rawValue else { return false }
        return identifier == "main" || identifier.hasPrefix("main-")
    }
}
