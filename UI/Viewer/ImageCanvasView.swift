import AppKit

/// sRGB color of one image pixel.
struct PixelColor: Equatable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var alpha: UInt8
    var x: Int
    var y: Int

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }
}

/// Keyboard intents the canvas forwards to its owner.
enum CanvasKey {
    case close, previous, next, togglePlayback, previousFrame, nextFrame
}

/// Zoomable, pannable, rotatable image canvas.
///
/// The image is a single `CALayer` transformed on the GPU, so panning and zooming never
/// redraw pixels. Coordinates: the view is flipped (y down); image pixel space has its
/// origin at the top-left. `transform` maps image space (centred) to view space.
final class ImageCanvasView: NSView {
    var onScaleChange: ((CGFloat) -> Void)?
    var onHoverColor: ((PixelColor?) -> Void)?
    var onPickColor: ((PixelColor) -> Void)?
    var onKey: ((CanvasKey) -> Void)?

    private let imageLayer = CALayer()
    /// Checkerboard behind transparent images; not transformed, so its squares keep their
    /// size at any zoom. Covers the image's on-screen rectangle (rotation is in quarter turns).
    private let backingLayer = CALayer()
    private(set) var image: CGImage?
    private var imageSize: CGSize = .zero

    private(set) var scale: CGFloat = 1
    private var offset: CGPoint = .zero
    private(set) var quarterTurns = 0
    private(set) var flippedHorizontally = false
    private(set) var flippedVertically = false
    /// True until the user zooms or pans; resizing the window then keeps the image fitted.
    private var tracksFit = true
    private var lastDragPoint: CGPoint?
    private var trackingArea: NSTrackingArea?

    var isEyedropperActive = false {
        didSet {
            window?.invalidateCursorRects(for: self)
            if !isEyedropperActive { onHoverColor?(nil) }
        }
    }

    static let scaleRange: ClosedRange<CGFloat> = 0.02...32

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Zoomed-in images must not paint over the window chrome around the canvas.
        layer?.masksToBounds = true
        imageLayer.magnificationFilter = .nearest // crisp pixels when zoomed in, for picking
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        backingLayer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        backingLayer.isHidden = true
        layer?.addSublayer(backingLayer)
        layer?.addSublayer(imageLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    // MARK: Image

    /// Shows `image`. `resetView` re-fits and clears rotation (new asset);
    /// otherwise the current view is kept (higher-resolution swap, next animation frame).
    func setImage(_ image: CGImage?, pixelSize: CGSize, resetView: Bool) {
        let previousSize = imageSize
        self.image = image
        imageLayer.contents = image
        backingLayer.isHidden = !(image?.hasAlphaChannel ?? false)
        updateBackingColor()
        imageSize = pixelSize
        if resetView {
            quarterTurns = 0
            flippedHorizontally = false
            flippedVertically = false
            offset = .zero
            tracksFit = true
            fit()
        } else if previousSize != pixelSize, previousSize.width > 0, pixelSize.width > 0 {
            // Same picture at a different resolution: keep the on-screen size.
            setScale(scale * previousSize.width / pixelSize.width, notify: true)
        } else {
            applyTransform()
        }
    }

    // MARK: View operations

    func fit() {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0 else { return }
        let rotated = quarterTurns % 2 == 0 ? imageSize : CGSize(width: imageSize.height, height: imageSize.width)
        let padding: CGFloat = 24
        let fitScale = min((bounds.width - padding * 2) / rotated.width, (bounds.height - padding * 2) / rotated.height, 1)
        offset = .zero
        tracksFit = true
        setScale(max(fitScale, Self.scaleRange.lowerBound), notify: true)
    }

    func actualSize(around point: CGPoint? = nil) {
        zoom(to: 1, around: point ?? CGPoint(x: bounds.midX, y: bounds.midY))
    }

    func zoom(by factor: CGFloat, around point: CGPoint? = nil) {
        zoom(to: scale * factor, around: point ?? CGPoint(x: bounds.midX, y: bounds.midY))
    }

    func zoom(to newScale: CGFloat, around point: CGPoint) {
        let clamped = min(max(newScale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        guard clamped != scale else { return }
        // Keep the image point under `point` fixed.
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let ratio = clamped / scale
        offset = CGPoint(
            x: point.x - center.x - (point.x - center.x - offset.x) * ratio,
            y: point.y - center.y - (point.y - center.y - offset.y) * ratio
        )
        tracksFit = false
        setScale(clamped, notify: true)
    }

    func rotate(clockwise: Bool) {
        quarterTurns = (quarterTurns + (clockwise ? 1 : 3)) % 4
        if tracksFit { fit() } else { applyTransform() }
    }

    func flip(horizontal: Bool) {
        if horizontal { flippedHorizontally.toggle() } else { flippedVertically.toggle() }
        applyTransform()
    }

    private func setScale(_ value: CGFloat, notify: Bool) {
        scale = value
        applyTransform()
        if notify { onScaleChange?(scale) }
    }

    /// Image space (centred on the image) → view space, without the translation.
    private var linearTransform: CGAffineTransform {
        CGAffineTransform(scaleX: flippedHorizontally ? -1 : 1, y: flippedVertically ? -1 : 1)
            .concatenating(CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
    }

    private var imageCenterInView: CGPoint {
        CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
    }

    private func applyTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.bounds = CGRect(origin: .zero, size: imageSize)
        imageLayer.position = imageCenterInView
        imageLayer.setAffineTransform(linearTransform)
        backingLayer.frame = imageLayer.frame
        CATransaction.commit()
    }

    private func updateBackingColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backingLayer.backgroundColor = Checkerboard.patternColor(for: effectiveAppearance)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackingColor()
    }

    override func layout() {
        super.layout()
        if tracksFit { fit() } else { applyTransform() }
    }

    // MARK: Pixel picking

    /// Image pixel under a view point, or `nil` outside the image.
    func pixel(at viewPoint: CGPoint) -> (x: Int, y: Int)? {
        guard imageSize.width > 0 else { return nil }
        let center = imageCenterInView
        let local = CGPoint(x: viewPoint.x - center.x, y: viewPoint.y - center.y)
            .applying(linearTransform.inverted())
        let x = Int((local.x + imageSize.width / 2).rounded(.down))
        let y = Int((local.y + imageSize.height / 2).rounded(.down))
        guard x >= 0, y >= 0, x < Int(imageSize.width), y < Int(imageSize.height) else { return nil }
        return (x, y)
    }

    func color(at viewPoint: CGPoint) -> PixelColor? {
        guard let image, let (x, y) = pixel(at: viewPoint) else { return nil }
        // The displayed image may be a downscaled preview; map to its own pixel grid.
        let sx = Int(CGFloat(x) * CGFloat(image.width) / imageSize.width)
        let sy = Int(CGFloat(y) * CGFloat(image.height) / imageSize.height)
        guard let pixel = image.cropping(to: CGRect(x: sx, y: sy, width: 1, height: 1)) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        // Un-premultiply so semi-transparent pixels report their true color.
        let alpha = bytes[3]
        func unpremultiply(_ value: UInt8) -> UInt8 {
            alpha == 0 ? 0 : UInt8(min(255, (Int(value) * 255 + Int(alpha) / 2) / Int(alpha)))
        }
        return PixelColor(red: unpremultiply(bytes[0]), green: unpremultiply(bytes[1]), blue: unpremultiply(bytes[2]),
                          alpha: alpha, x: x, y: y)
    }

    // MARK: Mouse & trackpad

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isEyedropperActive ? .crosshair : .openHand)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isEyedropperActive else { return }
        onHoverColor?(color(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if isEyedropperActive {
            if let color = color(at: point) { onPickColor?(color) }
            return
        }
        if event.clickCount == 2 {
            if abs(scale - 1) < 0.001 { fit() } else { actualSize(around: point) }
            return
        }
        lastDragPoint = point
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDragPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        offset.x += point.x - last.x
        offset.y += point.y - last.y
        lastDragPoint = point
        tracksFit = false
        applyTransform()
    }

    override func mouseUp(with event: NSEvent) {
        if lastDragPoint != nil { NSCursor.pop() }
        lastDragPoint = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            // Two-finger trackpad scroll pans.
            offset.x += event.scrollingDeltaX
            offset.y += event.scrollingDeltaY
            tracksFit = false
            applyTransform()
        } else {
            // Mouse wheel (or ⌘ + scroll) zooms around the cursor.
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 6
            zoom(by: pow(1.25, delta), around: point)
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        if abs(scale - 1) < 0.001 { fit() } else { actualSize(around: convert(event.locationInWindow, from: nil)) }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let characters = event.charactersIgnoringModifiers ?? ""
        let hasCommand = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: onKey?(.close) // Escape
        case 123: onKey?(event.modifierFlags.contains(.option) ? .previousFrame : .previous)
        case 124: onKey?(event.modifierFlags.contains(.option) ? .nextFrame : .next)
        case 49: onKey?(.togglePlayback) // Space
        default:
            switch characters {
            case "0" where !hasCommand: fit()
            case "1" where !hasCommand: actualSize()
            case "=", "+": zoom(by: 1.25)
            case "-": zoom(by: 1 / 1.25)
            case "r": rotate(clockwise: true)
            case "R": rotate(clockwise: false)
            case "h": flip(horizontal: true)
            case "v": flip(horizontal: false)
            case "i":
                isEyedropperActive.toggle()
            case ",": onKey?(.previousFrame)
            case ".": onKey?(.nextFrame)
            default: super.keyDown(with: event)
            }
        }
    }
}
