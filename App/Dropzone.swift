import AppKit
import Observation
import RefbinCore
import SwiftUI

/// UI state of the floating dropzone.
@MainActor
@Observable
final class DropzoneState {
    var isTargeted = false
    var isImporting = false
    var status: String?
}

/// Always-on-top collection window: drop files, browser images or folders onto it from any
/// app or Space to import them into the current library / folder without switching to Refbin.
@MainActor
final class DropzoneController {
    private var panel: NSPanel?
    private let state = DropzoneState()
    private weak var model: AppModel?

    var isVisible: Bool { panel?.isVisible == true }

    func attach(_ model: AppModel) {
        self.model = model
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        state.status = nil
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 230, height: 170)
        let panel = DropzonePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true

        let dropView = DropzoneDropView(state: state) { [weak self] payload in
            self?.handle(payload)
        }
        let host = NSHostingView(rootView: DropzoneContent(state: state, close: { [weak self] in self?.hide() }, model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        dropView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            host.topAnchor.constraint(equalTo: dropView.topAnchor),
            host.bottomAnchor.constraint(equalTo: dropView.bottomAnchor),
        ])
        panel.contentView = dropView

        if !panel.setFrameUsingName("RefbinDropzone"), let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 24, y: visible.maxY - size.height - 24))
        }
        panel.setFrameAutosaveName("RefbinDropzone")
        return panel
    }

    private func handle(_ payload: DropPayload) {
        guard let model, let session = model.session else {
            state.status = String(localized: "Open a library in Refbin first.")
            return
        }
        state.isImporting = true
        state.status = nil
        let folder = model.targetFolderID
        Task {
            defer { state.isImporting = false }
            do {
                let result = try await DropImporter.perform(payload, session: session, folder: folder)
                state.status = result.failures.isEmpty
                    ? String(localized: "Added \(result.importedCount) items")
                    : String(localized: "Added \(result.importedCount), failed \(result.failures.count)")
            } catch {
                state.status = error.localizedDescription
            }
        }
    }
}

private final class DropzonePanel: NSPanel {
    // Never steal focus from the app the user is dragging from.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// AppKit drop target hosting the SwiftUI content (file promises need `NSDraggingInfo`).
private final class DropzoneDropView: NSView {
    private let state: DropzoneState
    private let onDrop: (DropPayload) -> Void

    init(state: DropzoneState, onDrop: @escaping (DropPayload) -> Void) {
        self.state = state
        self.onDrop = onDrop
        super.init(frame: .zero)
        registerForDraggedTypes(DropImporter.acceptedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        state.isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        state.isTargeted = false
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        state.isTargeted = false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        state.isTargeted = false
        guard let payload = DropImporter.payload(from: sender.draggingPasteboard) else { return false }
        onDrop(payload)
        return true
    }
}

private struct DropzoneContent: View {
    let state: DropzoneState
    let close: () -> Void
    weak var model: AppModel?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Refbin")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Hide Dropzone"))
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(state.isTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(state.isTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                VStack(spacing: 6) {
                    if state.isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.title2)
                            .foregroundStyle(state.isTargeted ? Color.accentColor : Color.secondary)
                    }
                    Text(verbatim: state.status ?? String(localized: "Drop to Collect"))
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(verbatim: destination)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(8)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var destination: String {
        guard let model, let library = model.currentDescriptor else { return String(localized: "No Library") }
        if let folder = model.targetFolderName {
            return "\(library.name) › \(folder)"
        }
        return library.name
    }
}
