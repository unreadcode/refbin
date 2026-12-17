import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Renders a representative still image for any supported format: the source of grid
/// thumbnails and of the image Vision analyses. Never decodes more than `maxPixels`.
public enum MediaRenderer {
    public enum RenderError: Error {
        case unreadable
    }

    public static func image(at url: URL, format: SupportedFormat?, maxPixels: Int) async throws -> CGImage {
        switch format?.strategy ?? .quickLook {
        case .imageIO:
            // Fall back to QuickLook for odd files ImageIO refuses.
            @Sendable func render() async throws -> CGImage {
                if let image = ThumbnailService.imageIOThumbnail(at: url, maxPixels: maxPixels) { return image }
                return try await ThumbnailService.quickLookThumbnail(at: url, maxPixels: maxPixels)
            }
            guard let format, decodesWhole(format), isHuge(url) else { return try await render() }
            return try await hugeDecodes.run(render)
        case .quickLook:
            return try await ThumbnailService.quickLookThumbnail(at: url, maxPixels: maxPixels)
        case .video:
            if let frame = await videoFrame(at: url, maxPixels: maxPixels) { return frame }
            return try await ThumbnailService.quickLookThumbnail(at: url, maxPixels: maxPixels)
        case .audio:
            if let artwork = await audioArtwork(at: url, maxPixels: maxPixels) { return artwork }
            return try audioCard(for: url, edge: min(maxPixels, 512))
        case .font:
            guard let specimen = fontSpecimen(at: url, edge: min(maxPixels, 1024)) else { throw RenderError.unreadable }
            return specimen
        case .design:
            if let image = try? await ThumbnailService.quickLookThumbnail(at: url, maxPixels: maxPixels) { return image }
            if let preview = sketchPreview(at: url, maxPixels: maxPixels) { return preview }
            if let page = pdfPage(at: url, maxPixels: maxPixels) { return page }
            throw RenderError.unreadable
        }
    }

    // MARK: - Huge images

    /// Images above this many pixels decode one at a time when their format is read whole.
    /// For a 108-megapixel image, ImageIO makes a thumbnail of a JPEG, PNG, HEIC or AVIF in
    /// 20-33 MB, but takes 417 MB for a GIF, 432 MB for a TIFF and 829 MB for a BMP, so a
    /// handful at once ran to gigabytes. Serialising every big image instead made screens
    /// of large photos fill in one thumbnail at a time.
    static let hugePixelCount = 40_000_000
    private static let wholeDecodeExtensions: Set<String> =
        ["tif", "tiff", "bmp", "gif", "webp", "psd", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]

    static func decodesWhole(_ format: SupportedFormat) -> Bool {
        wholeDecodeExtensions.contains(format.fileExtension)
    }
    private static let hugeDecodes = AsyncLimiter(limit: 1)

    /// Reads only the header.
    static func isHuge(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return false }
        return width * height > hugePixelCount
    }

    // MARK: - Video

    static func videoFrame(at url: URL, maxPixels: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        // Skip a likely black first frame: 10 % in, at most 2 s.
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let seconds = duration.isFinite && duration > 0 ? min(duration * 0.1, 2) : 0
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    // MARK: - Audio

    static func audioArtwork(at url: URL, maxPixels: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        let items = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork)
        guard let item = items.first, let data = try? await item.load(.dataValue) else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// Square card with a stylised waveform, tinted per file so a grid of audio stays readable.
    static func audioCard(for url: URL, edge: Int) throws -> CGImage {
        let size = CGFloat(edge)
        guard let context = makeContext(width: edge, height: edge) else { throw RenderError.unreadable }
        var seed = url.lastPathComponent.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        func random() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
        }
        let hue = random()
        let top = hsb(hue, 0.55, 0.62)
        let bottom = hsb(hue + 0.08, 0.7, 0.38)
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: .zero, options: [])
        }
        // Waveform bars.
        let bars = 28
        let barWidth = size * 0.6 / CGFloat(bars)
        let originX = size * 0.2
        context.setFillColor(CGColor(gray: 1, alpha: 0.85))
        for index in 0..<bars {
            let envelope = sin(CGFloat(index) / CGFloat(bars - 1) * .pi)
            let height = size * (0.06 + 0.32 * envelope * (0.35 + 0.65 * random()))
            let rect = CGRect(x: originX + CGFloat(index) * barWidth + barWidth * 0.18,
                              y: size * 0.55 - height / 2, width: barWidth * 0.64, height: height)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth * 0.3, cornerHeight: barWidth * 0.3, transform: nil))
        }
        context.fillPath()
        drawText(url.pathExtension.uppercased(), in: context, font: CTFontCreateUIFontForLanguage(.emphasizedSystem, size * 0.075, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size * 0.075, nil),
                 color: CGColor(gray: 1, alpha: 0.9), center: CGPoint(x: size / 2, y: size * 0.2))
        guard let image = context.makeImage() else { throw RenderError.unreadable }
        return image
    }

    // MARK: - Fonts

    /// Font descriptor of the first face in a font file, without registering it system-wide.
    public static func fontDescriptor(at url: URL) -> CTFontDescriptor? {
        (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
    }

    /// Display name, family and face count of a font file.
    public static func fontInfo(at url: URL) -> (name: String, family: String, faces: Int)? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first
        else { return nil }
        let font = CTFontCreateWithFontDescriptor(first, 12, nil)
        return (CTFontCopyFullName(font) as String, CTFontCopyFamilyName(font) as String, descriptors.count)
    }

    static func fontSpecimen(at url: URL, edge: Int) -> CGImage? {
        guard let descriptor = fontDescriptor(at: url), let context = makeContext(width: edge, height: edge) else { return nil }
        let size = CGFloat(edge)
        context.setFillColor(CGColor(gray: 0.98, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let display = CTFontCreateWithFontDescriptor(descriptor, size * 0.36, nil)
        let ink = CGColor(gray: 0.1, alpha: 1)
        drawText("Aa", in: context, font: display, color: ink, center: CGPoint(x: size / 2, y: size * 0.58))
        let caption = CTFontCreateWithFontDescriptor(descriptor, size * 0.065, nil)
        drawText("Refbin 字体 0123", in: context, font: caption, color: CGColor(gray: 0.35, alpha: 1), center: CGPoint(x: size / 2, y: size * 0.26))
        let label = CTFontCreateUIFontForLanguage(.system, size * 0.05, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size * 0.05, nil)
        let name = CTFontCopyFullName(display) as String
        drawText(name, in: context, font: label, color: CGColor(gray: 0.5, alpha: 1), center: CGPoint(x: size / 2, y: size * 0.1), maxWidth: size * 0.9)
        return context.makeImage()
    }

    // MARK: - Design files

    /// Sketch documents are ZIP archives carrying `previews/preview.png`.
    static func sketchPreview(at url: URL, maxPixels: Int) -> CGImage? {
        guard url.pathExtension.lowercased() == "sketch" else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, "previews/preview.png"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// Illustrator files saved with PDF compatibility (the default) contain a PDF page.
    static func pdfPage(at url: URL, maxPixels: Int) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(maxPixels) / max(box.width, box.height)
        let width = max(Int(box.width * scale), 1)
        let height = max(Int(box.height * scale), 1)
        guard let context = makeContext(width: width, height: height) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    // MARK: - Drawing helpers

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func hsb(_ hue: CGFloat, _ saturation: CGFloat, _ brightness: CGFloat) -> CGColor {
        let h = (hue.truncatingRemainder(dividingBy: 1)) * 6
        let c = brightness * saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = brightness - c
        let (r, g, b): (CGFloat, CGFloat, CGFloat) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return CGColor(srgbRed: r + m, green: g + m, blue: b + m, alpha: 1)
    }

    private static func drawText(_ text: String, in context: CGContext, font: CTFont, color: CGColor, center: CGPoint, maxWidth: CGFloat? = nil) {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
        var line = CTLineCreateWithAttributedString(string)
        if let maxWidth, CTLineGetTypographicBounds(line, nil, nil, nil) > maxWidth,
           let ellipsis = CFAttributedStringCreate(nil, "…" as CFString, attributes),
           let truncated = CTLineCreateTruncatedLine(line, maxWidth, .middle, CTLineCreateWithAttributedString(ellipsis)) {
            line = truncated
        }
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
        CTLineDraw(line, context)
    }
}
