import AppKit
import SwiftUI

/// Toolbar search field. Typing searches names, notes, tags, URLs and text in images;
/// dropping an image file (or image data from a browser) on it searches by image.
struct ImageSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let focusRequest: Int
    let onImageFile: (URL) -> Void
    let onImageData: (Data) -> Void

    static let minWidth: CGFloat = 130
    static let idealWidth: CGFloat = 200
    static let maxWidth: CGFloat = 220

    /// NSSearchField has no intrinsic width, so the toolbar could size it loosely and draw it
    /// over its neighbours. Report a definite size within the min…max range instead.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DropSearchField, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? Self.idealWidth, Self.minWidth), Self.maxWidth)
        // Measuring the cell is slow and the height never changes: measure once per field.
        if context.coordinator.fieldHeight == nil {
            context.coordinator.fieldHeight = nsView.intrinsicContentSize.height
        }
        return CGSize(width: width, height: context.coordinator.fieldHeight ?? 22)
    }

    func makeNSView(context: Context) -> DropSearchField {
        let field = DropSearchField()
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.stringValue = text
        field.toolTip = String(localized: "Type to search, or drop an image here to find similar images")
        field.setAccessibilityLabel(String(localized: "Search"))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: DropSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != prompt { field.placeholderString = prompt }
        field.onImage = { result in
            if let url = result.url { onImageFile(url) } else if let data = result.data { onImageData(data) }
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ImageSearchField
        var lastFocusRequest: Int
        var fieldHeight: CGFloat?

        init(parent: ImageSearchField) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Esc clears the search like the system search field.
            if selector == #selector(NSResponder.cancelOperation(_:)), !parent.text.isEmpty {
                parent.text = ""
                (control as? NSSearchField)?.stringValue = ""
                return true
            }
            return false
        }
    }
}

/// `NSSearchField` that also accepts image drags (files and raw image data).
final class DropSearchField: NSSearchField {
    var onImage: (((url: URL?, data: Data?)) -> Void)?
    /// Drop highlight as a layer border: overriding `draw(_:)` would move the field onto
    /// the slow drawRect path for every redraw (it redrew on each window-resize frame).
    private var isDropTargeted = false {
        didSet {
            guard isDropTargeted != oldValue else { return }
            wantsLayer = true
            layer?.cornerRadius = bounds.height / 2
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = isDropTargeted ? 2 : 0
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 260, height: super.intrinsicContentSize.height)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard DropImporter.searchImage(from: sender.draggingPasteboard) != nil else {
            return super.draggingEntered(sender)
        }
        isDropTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isDropTargeted ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDropTargeted = false
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isDropTargeted, let image = DropImporter.searchImage(from: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        isDropTargeted = false
        onImage?(image)
        return true
    }

}
