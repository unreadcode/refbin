import Foundation
import UniformTypeIdentifiers

/// Broad media category of an asset. Drives thumbnail strategy and UI affordances.
public enum AssetKind: String, Codable, Sendable, CaseIterable {
    case image
    case vector
    case document
    case video
    case audio
    case font
    case design
    case other

    public var localizedName: String {
        switch self {
        case .image: String(localized: "Image", bundle: .module)
        case .vector: String(localized: "Vector", bundle: .module)
        case .document: String(localized: "Document", bundle: .module)
        case .video: String(localized: "Video", bundle: .module)
        case .audio: String(localized: "Audio", bundle: .module)
        case .font: String(localized: "Font", bundle: .module)
        case .design: String(localized: "Design File", bundle: .module)
        case .other: String(localized: "Other", bundle: .module)
        }
    }
}

/// How a thumbnail (and the analysis image) for a given format is produced.
public enum ThumbnailStrategy: Sendable {
    /// `CGImageSourceCreateThumbnailAtIndex` — raster images, PSD, camera RAW.
    case imageIO
    /// `QLThumbnailGenerator` — SVG, PDF.
    case quickLook
    /// Poster frame via `AVAssetImageGenerator`.
    case video
    /// Embedded cover art, else a generated waveform card.
    case audio
    /// Rendered type specimen.
    case font
    /// `QLThumbnailGenerator`, falling back to the file's embedded preview (Sketch) or
    /// its PDF-compatible page (Illustrator) when no QuickLook generator is installed.
    case design
}

/// The set of file formats Refbin indexes, keyed by lowercase extension.
public struct SupportedFormat: Sendable, Hashable {
    public let fileExtension: String
    public let kind: AssetKind
    public let strategy: ThumbnailStrategy

    public static let all: [SupportedFormat] = {
        func make(_ extensions: [String], _ kind: AssetKind, _ strategy: ThumbnailStrategy) -> [SupportedFormat] {
            extensions.map { SupportedFormat(fileExtension: $0, kind: kind, strategy: strategy) }
        }
        return make(["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "avif", "tif", "tiff", "bmp"], .image, .imageIO)
            // Camera RAW: ImageIO decodes these natively (with the embedded preview for thumbnails).
            + make(["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"], .image, .imageIO)
            // ImageIO does not rasterize SVG.
            + make(["svg"], .vector, .quickLook)
            + make(["pdf"], .document, .quickLook)
            + make(["mp4", "mov", "m4v"], .video, .video)
            + make(["mp3", "wav", "m4a", "aac", "aif", "aiff", "flac"], .audio, .audio)
            + make(["ttf", "otf", "ttc"], .font, .font)
            // PSD: ImageIO reads the flattened composite, which is faster than QuickLook.
            + make(["psd"], .design, .imageIO)
            + make(["ai", "sketch"], .design, .design)
    }()

    /// Formats whose pixels Vision can meaningfully analyse (OCR, feature print, colours).
    public var isAnalyzable: Bool {
        kind != .audio && kind != .font
    }

    /// Formats that can be played (video, audio).
    public var isTimeBased: Bool {
        kind == .video || kind == .audio
    }

    private static let byExtension: [String: SupportedFormat] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.fileExtension, $0) })

    public static func forExtension(_ ext: String) -> SupportedFormat? {
        byExtension[ext.lowercased()]
    }

    public static func forURL(_ url: URL) -> SupportedFormat? {
        forExtension(url.pathExtension)
    }

    public var utType: UTType? { UTType(filenameExtension: fileExtension) }
}
