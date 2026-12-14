import AppKit
import RefbinCore
import SwiftUI

/// Full-window image viewer shown over the gallery (which stays alive underneath, so
/// its scroll position survives). ←/→ switch images, Esc closes.
struct ImageViewer: View {
    @Environment(AppModel.self) private var model
    @State private var viewer: ViewerModel
    @State private var codes: [DetectedCode] = []
    @State private var codesDismissed = false

    init(viewer: ViewerModel) {
        _viewer = State(initialValue: viewer)
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.background)

            switch viewer.asset.kind {
            case .video, .audio:
                MediaPreview(url: viewer.fileURL, asset: viewer.asset)
                    .id(viewer.asset.id)
                    .padding(.top, 64)
                    .padding(.bottom, 64)
            case .font:
                FontPreview(url: viewer.fileURL)
                    .id(viewer.asset.id)
                    .padding(.top, 64)
                    .padding(.bottom, 64)
            default:
                CanvasRepresentable(viewer: viewer) { key in
                    switch key {
                    case .close: model.closeViewer()
                    case .previous: model.stepViewer(by: -1)
                    case .next: model.stepViewer(by: 1)
                    case .togglePlayback: viewer.togglePlayback()
                    case .previousFrame: viewer.step(by: -1)
                    case .nextFrame: viewer.step(by: 1)
                    }
                }
            }

            if viewer.loadFailed {
                ContentUnavailableView("Cannot Display This File", systemImage: "exclamationmark.triangle")
            }

            VStack {
                header
                Spacer()
                if !codes.isEmpty && !codesDismissed {
                    HStack {
                        DetectedCodesCard(codes: codes)
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    codesDismissed = true
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .padding(8)
                                .help(Text("Hide"))
                            }
                        Spacer()
                    }
                    .padding(.bottom, 8)
                }
                if viewer.isEyedropperActive, let color = viewer.hoverColor ?? viewer.pickedColor {
                    ColorReadout(color: color, isPicked: viewer.hoverColor == nil)
                        .padding(.bottom, 6)
                }
                toolbar
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 16)
        }
        .onExitCommand { model.closeViewer() }
        .task(id: viewer.asset.id) {
            codes = []
            codesDismissed = false
            codes = await model.detectedCodes(for: viewer.asset)
        }
        .onDisappear { viewer.tearDown() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                model.closeViewer()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderless)
            .help(Text("Close (Esc)"))

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: viewer.asset.fileName)
                    .font(.headline)
                    .lineLimit(1)
                Text(verbatim: headerDetail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if viewer.isLoading {
                ProgressView().controlSize(.small)
            }
            Text(verbatim: "\(viewer.index + 1) / \(viewer.total)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 12)
    }

    private var headerDetail: String {
        var parts: [String] = []
        if let dimensions = GalleryFormatting.dimensions(for: viewer.asset) { parts.append(dimensions) }
        if let duration = viewer.mediaDuration { parts.append(GalleryFormatting.duration(duration)) }
        parts.append(viewer.asset.fileExtension.uppercased())
        parts.append(ByteCountFormatter.string(fromByteCount: viewer.asset.fileSize, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 4) {
            toolButton("chevron.left", help: "Previous (←)") { model.stepViewer(by: -1) }
                .disabled(viewer.index == 0)
            toolButton("chevron.right", help: "Next (→)") { model.stepViewer(by: 1) }
                .disabled(viewer.index + 1 >= viewer.total)

            if viewer.usesCanvas {
                canvasTools
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
    }

    @ViewBuilder
    private var canvasTools: some View {
            divider

            toolButton("minus.magnifyingglass", help: "Zoom Out (−)") { viewer.canvas?.zoom(by: 1 / 1.25) }
            Menu {
                Button("Fit to Window") { viewer.canvas?.fit() }
                Button("Actual Size") { viewer.canvas?.actualSize() }
                Divider()
                ForEach([25, 50, 200, 400, 800], id: \.self) { percent in
                    Button {
                        viewer.canvas?.zoom(to: CGFloat(percent) / 100, around: viewer.canvas.map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) } ?? .zero)
                    } label: {
                        Text(verbatim: "\(percent)%")
                    }
                }
            } label: {
                Text(verbatim: "\(Int((viewer.scale * 100).rounded()))%")
                    .monospacedDigit()
                    .frame(minWidth: 48)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Zoom level (0 fits, 1 shows actual size)"))
            toolButton("plus.magnifyingglass", help: "Zoom In (+)") { viewer.canvas?.zoom(by: 1.25) }

            divider

            toolButton("rotate.left", help: "Rotate Left (⇧R)") { viewer.canvas?.rotate(clockwise: false) }
            toolButton("rotate.right", help: "Rotate Right (R)") { viewer.canvas?.rotate(clockwise: true) }
            toolButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Flip Horizontal (H)") {
                viewer.canvas?.flip(horizontal: true)
            }
            toolButton("arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip Vertical (V)") {
                viewer.canvas?.flip(horizontal: false)
            }

            divider

            Toggle(isOn: $viewer.isEyedropperActive) {
                Image(systemName: "eyedropper")
                    .frame(width: 26, height: 22)
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help(Text("Eyedropper (I): click a pixel to copy its hex color"))

            if viewer.asset.kind == .image {
                Menu {
                    Button("Remove Background and Copy") { model.copySubject(of: viewer.asset) }
                    Button("Remove Background and Save as PNG") { model.saveSubjects(of: [viewer.asset]) }
                } label: {
                    Image(systemName: "person.and.background.dotted")
                        .frame(width: 26, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(Text("Remove the background (on this Mac)"))
                .accessibilityLabel(Text("Remove Background"))
            }

            if viewer.isAnimated {
                divider
                toolButton("backward.frame", help: "Previous Frame (,)") { viewer.step(by: -1) }
                toolButton(viewer.isPlaying ? "pause.fill" : "play.fill", help: "Play / Pause (Space)") { viewer.togglePlayback() }
                toolButton("forward.frame", help: "Next Frame (.)") { viewer.step(by: 1) }
                Slider(
                    value: Binding(
                        get: { Double(viewer.currentFrame) },
                        set: { viewer.seek(to: Int($0.rounded())) }
                    ),
                    in: 0...Double(max(viewer.frameCount - 1, 1))
                )
                .frame(width: 140)
                Text(verbatim: "\(viewer.currentFrame + 1)/\(viewer.frameCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44)
            }
    }

    private var divider: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
    }

    private func toolButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 26, height: 22)
        }
        .buttonStyle(.borderless)
        .help(Text(help))
    }
}

/// Swatch, hex and RGB of the hovered (or last picked) pixel.
private struct ColorReadout: View {
    let color: PixelColor
    let isPicked: Bool

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: color.nsColor))
                .frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.28), lineWidth: 1))
            Text(verbatim: color.hex)
                .font(.callout.monospaced().weight(.semibold))
                .textSelection(.enabled)
            Text(verbatim: "RGB \(color.red), \(color.green), \(color.blue)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(verbatim: "(\(color.x), \(color.y))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            if isPicked {
                Text("Copied")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct CanvasRepresentable: NSViewRepresentable {
    let viewer: ViewerModel
    let onKey: (CanvasKey) -> Void

    func makeNSView(context: Context) -> ImageCanvasView {
        let canvas = ImageCanvasView()
        canvas.onScaleChange = { [weak viewer] scale in viewer?.scale = scale }
        canvas.onHoverColor = { [weak viewer] color in viewer?.hoverColor = color }
        canvas.onPickColor = { [weak viewer] color in viewer?.pick(color) }
        canvas.onKey = onKey
        viewer.attach(canvas)
        return canvas
    }

    func updateNSView(_ canvas: ImageCanvasView, context: Context) {
        canvas.onKey = onKey
    }
}
