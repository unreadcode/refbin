import AVFoundation
import CryptoKit
import Foundation
import ImageIO

/// Cheap metadata extraction that never decodes full pixel data.
public enum MediaProbe {
    /// Pixel dimensions for any supported format (video track size, PDF/AI page size,
    /// image header). `nil` for formats without intrinsic dimensions (audio, fonts).
    public static func dimensions(of url: URL, format: SupportedFormat?) async -> (width: Int, height: Int)? {
        switch format?.strategy {
        case .video?:
            return await videoSize(url)
        case .audio?, .font?:
            return nil
        case .design? where format?.fileExtension == "ai":
            return pdfPageSize(url)
        case .design?:
            return nil
        default:
            return pixelSize(of: url, format: format)
        }
    }

    private static func videoSize(_ url: URL) async -> (width: Int, height: Int)? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let size = natural.applying(transform)
        let width = Int(abs(size.width).rounded())
        let height = Int(abs(size.height).rounded())
        return width > 0 && height > 0 ? (width, height) : nil
    }

    /// Duration in seconds of a video or audio file.
    public static func duration(of url: URL) async -> Double? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// Pixel dimensions, honoring EXIF orientation. Reads only the header.
    public static func pixelSize(of url: URL, format: SupportedFormat?) -> (width: Int, height: Int)? {
        if format?.fileExtension == "pdf" {
            return pdfPageSize(url)
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }

        // Orientations 5–8 rotate by 90°, swapping width and height.
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) {
            return (height, width)
        }
        return (width, height)
    }

    private static func pdfPageSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let width = Int(box.width.rounded())
        let height = Int(box.height.rounded())
        return rotated ? (height, width) : (width, height)
    }

    /// Streaming SHA-256 in 1 MiB chunks, so large files never sit in memory.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let done: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return true }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
