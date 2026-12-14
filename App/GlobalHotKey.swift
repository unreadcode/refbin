import AppKit
import Carbon.HIToolbox

/// A key + modifiers combination, stored in UserDefaults.
struct HotKeySpec: Codable, Equatable, Sendable {
    var keyCode: UInt32
    /// `NSEvent.ModifierFlags` raw value (device-independent bits only).
    var modifiers: UInt
    /// Key label captured when the shortcut was recorded, e.g. "D".
    var keyLabel: String

    static let dropzoneDefault = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_D),
        modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue,
        keyLabel: "D"
    )

    var modifierFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var displayString: String {
        let flags = modifierFlags
        var result = ""
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }
        return result + keyLabel
    }

    var carbonModifiers: UInt32 {
        let flags = modifierFlags
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    /// Global shortcuts need ⌘, ⌥ or ⌃, or they would swallow normal typing system-wide.
    var isValidGlobalShortcut: Bool {
        !modifierFlags.intersection([.command, .option, .control]).isEmpty
    }

    private static let defaultsKey = "dropzoneHotKey"

    static func load() -> HotKeySpec? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return .dropzoneDefault }
        // An explicitly cleared shortcut is stored as empty data.
        if data.isEmpty { return nil }
        return try? JSONDecoder().decode(HotKeySpec.self, from: data)
    }

    static func save(_ spec: HotKeySpec?) {
        let data = spec.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

/// System-wide hotkey through Carbon `RegisterEventHotKey`. Unlike a global `NSEvent`
/// monitor it needs no Accessibility permission and swallows the key press.
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    var action: (() -> Void)?
    private(set) var current: HotKeySpec?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private init() {}

    /// Registers `spec`, replacing any previous shortcut. Returns false if the system refused it
    /// (typically because another app already owns the combination).
    @discardableResult
    func register(_ spec: HotKeySpec?) -> Bool {
        unregister()
        current = spec
        guard let spec else { return true }
        installHandlerIfNeeded()
        let id = EventHotKeyID(signature: OSType(0x5246_4244), id: 1) // 'RFBD'
        let status = RegisterEventHotKey(spec.keyCode, spec.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr {
            hotKeyRef = nil
            return false
        }
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { GlobalHotKey.shared.action?() }
            }
            return noErr
        }, 1, &eventType, nil, &handlerRef)
    }
}
