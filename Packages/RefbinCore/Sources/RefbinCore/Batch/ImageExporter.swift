import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Output formats for batch conversion. Only formats ImageIO can encode on this Mac are offered.
public enum ExportFormat: String, CaseIterable, Sendable, Hashable, Codable {
    case png
    case jpeg
    case heic
    case webp
    case tiff

    public var utType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .webp: .webP
        case .tiff: .tiff
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    public var displayName: String { rawValue.uppercased() }

    public var supportsQuality: Bool { self == .jpeg || self == .heic || self == .webp }
    public var supportsAlpha: Bool { self != .jpeg }

    /// Formats the system can actually write (WebP encoding depends on the macOS version).
    public static var available: [ExportFormat] {
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { writable.contains($0.utType.identifier) }
    }
}

public struct ExportOptions: Sendable, Hashable {
    public var format: ExportFormat
    /// 0…1, used by lossy formats.
    public var quality: Double
    /// Longest edge in pixels; `nil` keeps the original size. Never upscales.
    public var maxPixelSize: Int?
    /// Drops location (GPS), camera (EXIF, maker notes, TIFF make/model), IPTC and XMP
    /// metadata. When off, the original metadata is copied (orientation reset, since the
    /// pixels are already upright).
    public var removesPrivateMetadata: Bool

    public init(format: ExportFormat, quality: Double = 0.85, maxPixelSize: Int? = nil, removesPrivateMetadata: Bool = true) {
        self.format = format
        self.quality = quality
        self.maxPixelSize = maxPixelSize
        self.removesPrivateMetadata = removesPrivateMetadata
    }
}

public struct ExportResult: Sendable, Hashable {
    public var exported: [URL] = []
    public var failures: [URL] = []

    public init(exported: [URL] = [], failures: [URL] = []) {
        self.exported = exported
        self.failures = failures
    }
}

/// Original and predicted output size of an export.
public struct ExportEstimate: Sendable, Equatable {
    public var originalBytes: Int64
    public var estimatedBytes: Int64
    /// True when every item was encoded (not extrapolated from samples).
    public var isExact: Bool
}

/// Converts and resizes image files one at a time, so peak memory is one decoded image.
public enum ImageExporter {
    public static func export(_ source: URL, to directory: URL, options: ExportOptions) async throws -> URL {
        let image = try await decode(source, maxPixelSize: options.maxPixelSize)
        let baseName = source.deletingPathExtension().lastPathComponent
        let destination = LibrarySession.uniqueDestination(
            for: baseName + "." + options.format.fileExtension, in: directory)
        try write(image, to: destination, options: options, metadata: metadata(of: source, options: options))
        return destination
    }

    /// Encodes in memory and returns the byte count (for the size estimate).
    public static func encodedSize(of source: URL, options: ExportOptions) async throws -> Int {
        let image = try await decode(source, maxPixelSize: options.maxPixelSize)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, options.format.utType.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try encode(image, into: destination, options: options, metadata: metadata(of: source, options: options))
        return data.length
    }

    /// Metadata written with the exported image.
    static func metadata(of source: URL, options: ExportOptions) -> [CFString: Any] {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              var properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
        else { return [:] }
        // Facts about the original pixels no longer hold.
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth,
                    kCGImagePropertyHasAlpha, kCGImagePropertyColorModel, kCGImagePropertyProfileName,
                    kCGImagePropertyOrientation, kCGImagePropertyFileSize] {
            properties[key] = nil
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if options.removesPrivateMetadata {
            return privacySafe(properties)
        }
        properties[kCGImagePropertyOrientation] = 1
        return properties
    }

    /// Keeps only what says nothing about where, when or with what the picture was taken.
    static func privacySafe(_ properties: [CFString: Any]) -> [CFString: Any] {
        var safe: [CFString: Any] = [:]
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
            if let value = properties[key] { safe[key] = value }
        }
        safe[kCGImagePropertyOrientation] = 1
        return safe
    }

    /// Encodes up to `sampleLimit` evenly spaced items in memory and scales their
    /// compression ratio to the whole selection. `nil` when nothing could be encoded.
    public static func estimate(_ sources: [(url: URL, bytes: Int64)], options: ExportOptions,
                                sampleLimit: Int = 3) async -> ExportEstimate? {
        guard !sources.isEmpty else { return nil }
        let total = sources.reduce(Int64(0)) { $0 + $1.bytes }
        let step = max(Double(sources.count) / Double(min(sampleLimit, sources.count)), 1)
        let picks = Set((0..<min(sampleLimit, sources.count)).map { min(Int(Double($0) * step), sources.count - 1) })
        var sampledIn: Int64 = 0, sampledOut: Int64 = 0
        for index in picks.sorted() {
            if Task.isCancelled { return nil }
            guard let size = try? await encodedSize(of: sources[index].url, options: options) else { continue }
            sampledIn += max(sources[index].bytes, 1)
            sampledOut += Int64(size)
        }
        guard sampledIn > 0 else { return nil }
        let exact = picks.count == sources.count && sampledIn == sources.reduce(Int64(0)) { $0 + max($1.bytes, 1) }
        let estimated = exact ? sampledOut : Int64((Double(total) * Double(sampledOut) / Double(sampledIn)).rounded())
        return ExportEstimate(originalBytes: total, estimatedBytes: estimated, isExact: exact)
    }

    static func decode(_ url: URL, maxPixelSize: Int?) async throws -> CGImage {
        let format = SupportedFormat.forURL(url)
        if format?.strategy == .imageIO,
           let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            let longest = MediaProbe.pixelSize(of: url, format: format).map { max($0.width, $0.height) } ?? 8192
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize ?? longest, longest),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        // Vector, document, video, design files: rasterize a representative image.
        return try await MediaRenderer.image(at: url, format: format, maxPixels: maxPixelSize ?? 2048)
    }

    static func write(_ image: CGImage, to url: URL, options: ExportOptions, metadata: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, options.format.utType.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnsupportedScheme) }
        do {
            try encode(image, into: destination, options: options, metadata: metadata)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func encode(_ image: CGImage, into destination: CGImageDestination, options: ExportOptions,
                       metadata: [CFString: Any]) throws {
        let output = options.format.supportsAlpha ? image : flattened(image)
        var properties = metadata
        if options.format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(options.quality, 0), 1)
        }
        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Composites over white; JPEG has no alpha channel and would otherwise turn transparency black.
    static func flattened(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }
}
