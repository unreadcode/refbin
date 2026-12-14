import AppKit
import ImageIO
import Observation
import RefbinCore

/// A decoded image plus, for animations, the open source to pull further frames from.
struct ViewerImage: @unchecked Sendable {
    var image: CGImage
    /// Size in pixels of the full-resolution picture (the displayed image may be smaller).
    var pixelSize: CGSize
    var isFullResolution: Bool
    var animation: AnimationInfo?

    struct AnimationInfo: @unchecked Sendable {
        var source: CGImageSource
        var delays: [Double]
        var frameCount: Int { delays.count }
    }
}

enum ViewerDecoder {
    /// Above this many pixels the viewer shows a downscaled image (memory guard).
    static let maxPixelEdge = 12_000

    static func load(_ url: URL, format: SupportedFormat?) async -> ViewerImage? {
        if let format, format.strategy != .imageIO {
            // Vector, document and design files: rasterize at viewer resolution.
            guard let image = try? await MediaRenderer.image(at: url, format: format, maxPixels: 2400) else { return nil }
            return ViewerImage(image: image, pixelSize: CGSize(width: image.width, height: image.height), isFullResolution: true)
        }
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }

            let count = CGImageSourceGetCount(source)
            if count > 1, let first = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                let delays = (0..<count).map { frameDelay(source, index: $0) }
                return ViewerImage(
                    image: first,
                    pixelSize: CGSize(width: first.width, height: first.height),
                    isFullResolution: true,
                    animation: .init(source: source, delays: delays)
                )
            }

            let longest = MediaProbe.pixelSize(of: url, format: format).map { max($0.width, $0.height) } ?? maxPixelEdge
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(longest, maxPixelEdge),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return ViewerImage(image: image, pixelSize: CGSize(width: image.width, height: image.height), isFullResolution: true)
        }.value
    }

    static func frame(_ animation: ViewerImage.AnimationInfo, index: Int) -> CGImage? {
        CGImageSourceCreateImageAtIndex(animation.source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Frame delay in seconds from GIF / PNG (APNG) / WebP / HEICS metadata; browsers clamp tiny delays to 0.1 s.
    private static func frameDelay(_ source: CGImageSource, index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        let containers: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (container, unclamped, clamped) in containers {
            guard let dictionary = properties[container] as? [CFString: Any] else { continue }
            let delay = (dictionary[unclamped] as? Double) ?? (dictionary[clamped] as? Double) ?? 0
            return delay < 0.011 ? 0.1 : delay
        }
        return 0.1
    }
}

/// State of the in-app viewer for one library. Navigation follows the gallery order.
@MainActor
@Observable
final class ViewerModel {
    private(set) var asset: Asset
    private(set) var index: Int
    private(set) var total: Int
    private(set) var isLoading = false
    private(set) var loadFailed = false

    var scale: CGFloat = 1
    var isEyedropperActive = false {
        didSet { canvas?.isEyedropperActive = isEyedropperActive }
    }
    var hoverColor: PixelColor?
    var pickedColor: PixelColor?

    // Animation
    private(set) var frameCount = 1
    private(set) var currentFrame = 0
    private(set) var isPlaying = false

    @ObservationIgnored weak var canvas: ImageCanvasView?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var animation: ViewerImage.AnimationInfo?
    @ObservationIgnored private let session: LibrarySession

    init(asset: Asset, index: Int, total: Int, session: LibrarySession) {
        self.asset = asset
        self.index = index
        self.total = total
        self.session = session
    }

    var isAnimated: Bool { frameCount > 1 }

    /// Video and audio play in an AVKit player, fonts show a specimen; everything else
    /// is drawn on the zoomable canvas.
    var usesCanvas: Bool { !Self.hasOwnPreview(asset.kind) }

    static func hasOwnPreview(_ kind: AssetKind) -> Bool {
        kind == .video || kind == .audio || kind == .font
    }

    /// Duration of video / audio, loaded alongside the asset.
    private(set) var mediaDuration: Double?

    var fileURL: URL { session.fileURL(for: asset) }

    func attach(_ canvas: ImageCanvasView) {
        self.canvas = canvas
        canvas.isEyedropperActive = isEyedropperActive
        load()
    }

    func show(_ asset: Asset, index: Int, total: Int) {
        guard asset.id != self.asset.id || asset.contentVersion != self.asset.contentVersion else {
            self.index = index
            self.total = total
            return
        }
        self.asset = asset
        self.index = index
        self.total = total
        load()
    }

    func updatePosition(index: Int, total: Int) {
        self.index = index
        self.total = total
    }

    private func load() {
        loadTask?.cancel()
        stopPlayback()
        animation = nil
        frameCount = 1
        currentFrame = 0
        hoverColor = nil
        loadFailed = false
        mediaDuration = nil
        let asset = self.asset
        let session = self.session
        let url = session.fileURL(for: asset)

        guard usesCanvas else {
            isLoading = false
            if asset.format?.isTimeBased == true {
                loadTask = Task { [weak self] in
                    let duration = await MediaProbe.duration(of: url)
                    guard !Task.isCancelled, let self, self.asset.id == asset.id else { return }
                    self.mediaDuration = duration
                }
            }
            return
        }
        isLoading = true

        // Instant preview from the thumbnail cache, then swap in the full image.
        let preview = session.thumbnails.cachedThumbnail(for: asset, size: .large)
            ?? session.thumbnails.cachedThumbnail(for: asset, size: .medium)
        let fullSize = CGSize(width: asset.width ?? preview?.width ?? 0, height: asset.height ?? preview?.height ?? 0)
        if let preview {
            canvas?.setImage(preview, pixelSize: fullSize.width > 0 ? fullSize : CGSize(width: preview.width, height: preview.height), resetView: true)
        } else {
            canvas?.setImage(nil, pixelSize: .zero, resetView: true)
        }

        loadTask = Task { [weak self] in
            let loaded = await ViewerDecoder.load(url, format: asset.format)
            guard !Task.isCancelled, let self else { return }
            self.isLoading = false
            guard let loaded else {
                self.loadFailed = preview == nil
                return
            }
            self.canvas?.setImage(loaded.image, pixelSize: loaded.pixelSize, resetView: preview == nil)
            if let animation = loaded.animation {
                self.animation = animation
                self.frameCount = animation.frameCount
                self.play()
            }
        }
    }

    // MARK: Animation

    func togglePlayback() {
        isPlaying ? stopPlayback() : play()
    }

    func play() {
        guard let animation, animation.frameCount > 1, !isPlaying else { return }
        isPlaying = true
        playTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = animation.delays[self.currentFrame]
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self.showFrame((self.currentFrame + 1) % animation.frameCount)
            }
        }
    }

    func stopPlayback() {
        playTask?.cancel()
        playTask = nil
        isPlaying = false
    }

    func step(by delta: Int) {
        guard frameCount > 1 else { return }
        stopPlayback()
        showFrame((currentFrame + delta + frameCount) % frameCount)
    }

    func seek(to frame: Int) {
        guard frameCount > 1 else { return }
        stopPlayback()
        showFrame(min(max(frame, 0), frameCount - 1))
    }

    private func showFrame(_ frame: Int) {
        guard let animation, let image = ViewerDecoder.frame(animation, index: frame) else { return }
        currentFrame = frame
        canvas?.setImage(image, pixelSize: CGSize(width: image.width, height: image.height), resetView: false)
    }

    // MARK: Colors

    func pick(_ color: PixelColor) {
        pickedColor = color
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(color.hex, forType: .string)
    }

    func tearDown() {
        loadTask?.cancel()
        stopPlayback()
        animation = nil
        canvas?.setImage(nil, pixelSize: .zero, resetView: true)
    }
}
