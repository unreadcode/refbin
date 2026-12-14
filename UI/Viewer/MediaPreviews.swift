import AVKit
import CoreText
import RefbinCore
import SwiftUI

/// Video or audio in the viewer: AVKit's native player (scrubbing, volume, PiP, AirPlay).
/// Audio shows its cover art (or Refbin's generated card) above an inline control bar.
struct MediaPreview: View {
    let url: URL
    let asset: Asset
    @Environment(AppModel.self) private var model
    @State private var artwork: CGImage?

    var body: some View {
        if asset.kind == .audio {
            VStack(spacing: 24) {
                Group {
                    if let artwork {
                        Image(decorative: artwork, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 12).fill(.quaternary)
                            .overlay(Image(systemName: "waveform").font(.system(size: 48)).foregroundStyle(.secondary))
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                .frame(maxWidth: 360, maxHeight: 360)

                PlayerView(url: url, style: .inline, autoplay: true)
                    .frame(maxWidth: 520)
                    .frame(height: 44)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: asset.id) {
                guard let session = model.session else { return }
                artwork = try? await session.thumbnails.thumbnail(for: asset, size: .large)
            }
        } else {
            PlayerView(url: url, style: .floating, autoplay: false)
        }
    }
}

/// `AVPlayerView` wrapper. The player is paused and released when the view goes away.
struct PlayerView: NSViewRepresentable {
    let url: URL
    let style: AVPlayerViewControlsStyle
    let autoplay: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = style
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = .resizeAspect
        load(into: view)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if (view.player?.currentItem?.asset as? AVURLAsset)?.url != url {
            load(into: view)
        }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }

    private func load(into view: AVPlayerView) {
        view.player?.pause()
        let player = AVPlayer(url: url)
        view.player = player
        if autoplay { player.play() }
        // Space toggles playback once the player has keyboard focus.
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

/// Type specimen for a font file: every face in the file, an editable sample line at
/// several sizes, and the character set. The font is not installed system-wide.
struct FontPreview: View {
    let url: URL
    @State private var faces: [CTFontDescriptor] = []
    @State private var selectedFace = 0
    @State private var sample = String(localized: "The quick brown fox jumps over the lazy dog. 敏捷的棕色狐狸")
    @State private var size: Double = 48

    private static let sizes: [CGFloat] = [12, 18, 24, 36, 48, 72]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if faces.isEmpty {
                    ContentUnavailableView("Cannot Display This File", systemImage: "exclamationmark.triangle")
                } else {
                    controls
                    Divider()
                    Text(verbatim: sample)
                        .font(font(size: size))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    ForEach(Self.sizes, id: \.self) { points in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: "\(Int(points))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .trailing)
                            Text(verbatim: sample)
                                .font(font(size: points))
                                .lineLimit(1)
                        }
                    }
                    Divider()
                    Text(verbatim: "ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789 !@#$%&*()[]{}?\n永和九年，岁在癸丑，暮春之初")
                        .font(font(size: 28))
                        .lineSpacing(6)
                        .textSelection(.enabled)
                }
            }
            .padding(32)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: url) {
            faces = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]) ?? []
            selectedFace = 0
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if faces.count > 1 {
                Picker(selection: $selectedFace) {
                    ForEach(faces.indices, id: \.self) { index in
                        Text(verbatim: name(of: faces[index])).tag(index)
                    }
                } label: {
                    Text("Face")
                }
                .fixedSize()
            } else {
                Text(verbatim: name(of: faces[0]))
                    .font(.headline)
            }
            TextField(text: $sample, prompt: Text("Sample text")) { EmptyView() }
                .textFieldStyle(.roundedBorder)
            Slider(value: $size, in: 12...160) { Text("Size") }
                .frame(width: 160)
            Text(verbatim: "\(Int(size)) pt")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
        }
    }

    private func font(size: CGFloat) -> Font {
        let descriptor = faces[min(selectedFace, faces.count - 1)]
        return Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
    }

    private func name(of descriptor: CTFontDescriptor) -> String {
        CTFontCopyFullName(CTFontCreateWithFontDescriptor(descriptor, 12, nil)) as String
    }
}
