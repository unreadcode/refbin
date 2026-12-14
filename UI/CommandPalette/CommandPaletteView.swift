import AppKit
import RefbinCore
import SwiftUI

/// ⌘K: type to find a folder, smart folder, library, view mode, colour or plugin command.
/// ↑↓ move, Return runs, Esc (or a click outside) closes.
struct CommandPaletteView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var items: [PaletteItem] = []

    var body: some View {
        let results = CommandPalette.ranked(items, query: query)
        let showsSections = query.trimmingCharacters(in: .whitespaces).isEmpty

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                PaletteSearchField(
                    text: $query,
                    placeholder: String(localized: "Search folders, views, colors, plugins and actions"),
                    onMove: { delta in move(delta, count: results.count) },
                    onSubmit: { run(results) },
                    onCancel: close)
                    .frame(height: 24)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            if results.isEmpty {
                Text("No matching commands")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                if showsSections, let header = header(at: index, in: results) {
                                    Text(verbatim: header)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 16)
                                        .padding(.top, index == 0 ? 8 : 12)
                                        .padding(.bottom, 4)
                                }
                                PaletteRow(item: item, isSelected: index == selectedIndex, showsCategory: !showsSections)
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { perform(item) }
                                    .onHover { if $0 { selectedIndex = index } }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: selectedIndex) { _, index in
                        guard results.indices.contains(index) else { return }
                        proxy.scrollTo(results[index].id)
                    }
                }
            }
            Divider()
            HStack(spacing: 14) {
                KeyHint(keys: "↑↓", label: Text("Move"))
                KeyHint(keys: "↩", label: Text("Run"))
                KeyHint(keys: "esc", label: Text("Close"))
                Spacer()
                Text("\(results.count) commands")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
        }
        .frame(width: 580)
        .background(.thickMaterial, in: .rect(cornerRadius: 14))
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        .onAppear {
            items = CommandPalette.items(model, actions: CommandPalette.Actions(
                openSettingsTab: { tab in
                    UserDefaults.standard.set(tab, forKey: "settingsTab")
                    openSettings()
                },
                openWindow: { id in openWindow(id: id) }))
        }
        .onChange(of: query) { selectedIndex = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Command Palette"))
    }

    private func header(at index: Int, in results: [PaletteItem]) -> String? {
        let recents = Set(UserDefaults.standard.stringArray(forKey: CommandPalette.recentsKey) ?? [])
        let item = results[index]
        let isRecent = recents.contains(item.id)
        if index == 0 { return isRecent ? String(localized: "Recent") : item.category.title }
        let previous = results[index - 1]
        if isRecent { return nil }
        if recents.contains(previous.id) || previous.category != item.category { return item.category.title }
        return nil
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func run(_ results: [PaletteItem]) {
        guard results.indices.contains(selectedIndex) else { return }
        perform(results[selectedIndex])
    }

    private func perform(_ item: PaletteItem) {
        CommandPalette.noteUsed(item)
        close()
        // Let the palette disappear first, so sheets and panels it opens get the focus.
        DispatchQueue.main.async { item.perform() }
    }

    private func close() {
        model.isCommandPalettePresented = false
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool
    let showsCategory: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let swatch = item.swatch {
                    Circle()
                        .fill(Color(cgColor: swatch.cgColor))
                        .overlay(Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1))
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: item.symbol)
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title)
                    .lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if item.isCurrent {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            }
            if showsCategory {
                Text(verbatim: item.category.title)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
            }
        }
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 7))
        .padding(.horizontal, 6)
    }
}

private struct KeyHint: View {
    let keys: String
    let label: Text

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: keys)
                .font(.caption2.monospaced())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.quaternary, in: .rect(cornerRadius: 3))
            label
        }
    }
}

/// Takes the keyboard focus as soon as it is in a window.
private final class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }
}

/// An `NSTextField` that reports ↑/↓, Return and Esc instead of handling them itself.
private struct PaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.delegate = context.coordinator
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaletteSearchField

        init(parent: PaletteSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
