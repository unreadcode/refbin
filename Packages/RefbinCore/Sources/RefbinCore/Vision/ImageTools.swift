import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// On-demand Vision tools: background removal and QR / barcode reading. In the app they run
// in the RefbinAnalyzer XPC helper (see `ImageAnalyzing`), never in the main process.

// MARK: - Background removal

public enum CutoutOutcome: Sendable, Equatable {
    /// Transparent PNG of the foreground, at the image's size (orientation applied).
    case png(Data)
    /// Vision found no foreground subject.
    case noSubject
    /// The file could not be decoded.
    case unreadable
    /// The analyzer helper could not be reached.
    case unavailable
}

public enum ForegroundCutout {
    /// Longest edge processed; larger images are scaled down first (bounded memory).
    public static let maxPixelSize = 6000

    public static func cutout(fileAt url: URL) -> CutoutOutcome {
        guard let image = loadImage(url) else { return .unreadable }
        return cutout(image)
    }

    public static func cutout(_ image: CGImage) -> CutoutOutcome {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
        } catch {
            return .noSubject
        }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let mask = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        else { return .noSubject }

        // Keep the foreground, make everything else transparent.
        let input = CIImage(cgImage: image)
        let filter = CIFilter.blendWithMask()
        filter.inputImage = input
        filter.backgroundImage = CIImage.empty()
        filter.maskImage = CIImage(cvPixelBuffer: mask)
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let output = filter.outputImage,
              let rendered = context.createCGImage(output, from: input.extent, format: .RGBA8,
                                                   colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!)
        else { return .noSubject }
        guard let png = pngData(rendered) else { return .unreadable }
        return .png(png)
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: - QR codes and barcodes

public struct DetectedCode: Codable, Sendable, Hashable, Identifiable {
    public var payload: String
    /// Vision's symbology name, e.g. `VNBarcodeSymbologyQR`.
    public var symbology: String

    public var id: String { symbology + "\u{1}" + payload }

    public init(payload: String, symbology: String) {
        self.payload = payload
        self.symbology = symbology
    }

    /// An http(s) link that can be opened in the browser.
    public var webURL: URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// “QR code”, “EAN-13”, … for display.
    public var kindName: String {
        let name = symbology.replacingOccurrences(of: "VNBarcodeSymbology", with: "")
        switch name.lowercased() {
        case "qr", "microqr": return String(localized: "QR code", bundle: .module)
        case "ean13": return "EAN-13"
        case "ean8": return "EAN-8"
        case "upce": return "UPC-E"
        case "pdf417", "micropdf417": return "PDF417"
        case "aztec": return "Aztec"
        case "datamatrix": return "Data Matrix"
        case "code128": return "Code 128"
        case "code39", "code39checksum", "code39fullascii", "code39fullasciichecksum": return "Code 39"
        default: return name
        }
    }
}

public enum BarcodeDetector {
    /// Screenshots and photos are read at this size at most; codes stay legible.
    public static let maxPixelSize = 3000

    /// Codes found in the image, without duplicates, in reading order. `nil` when unreadable.
    public static func detect(fileAt url: URL) -> [DetectedCode]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return detect(in: image)
    }

    public static func detect(in image: CGImage) -> [DetectedCode] {
        let request = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        let observations = (request.results ?? []).sorted {
            // Top to bottom, then left to right (Vision's origin is bottom-left).
            abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.05 ? $0.boundingBox.midY > $1.boundingBox.midY
                : $0.boundingBox.midX < $1.boundingBox.midX
        }
        var seen = Set<String>()
        return observations.compactMap { observation in
            guard let payload = observation.payloadStringValue, !payload.isEmpty else { return nil }
            let code = DetectedCode(payload: payload, symbology: observation.symbology.rawValue)
            return seen.insert(code.id).inserted ? code : nil
        }
    }
}
