import Accelerate
import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import Vision

/// A Vision image feature print, L2-normalised so distances are comparable across images
/// (0 = identical, ~1.4 = unrelated). Stored as little-endian Float32.
public struct FeatureVector: Sendable, Hashable, Codable {
    /// `VNGenerateImageFeaturePrintRequest` revision; vectors of different revisions are not comparable.
    public var revision: Int
    public var values: [Float]

    public init(revision: Int, values: [Float]) {
        self.revision = revision
        var normalized = values
        var norm: Float = 0
        vDSP_svesq(values, 1, &norm, vDSP_Length(values.count))
        norm = norm.squareRoot()
        if norm > 0 {
            var scale = 1 / norm
            vDSP_vsmul(values, 1, &scale, &normalized, 1, vDSP_Length(values.count))
        }
        self.values = normalized
    }

    /// Restores a stored vector (already normalised).
    public init?(revision: Int, data: Data) {
        guard !data.isEmpty, data.count % MemoryLayout<Float>.size == 0 else { return nil }
        self.revision = revision
        self.values = data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self))
        }
    }

    public var data: Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // Compact coding (raw Float32 bytes) for crossing the XPC boundary.
    private enum CodingKeys: String, CodingKey { case revision, data }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let revision = try container.decode(Int.self, forKey: .revision)
        guard let vector = FeatureVector(revision: revision, data: try container.decode(Data.self, forKey: .data)) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: container, debugDescription: "Empty feature print")
        }
        self = vector
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(revision, forKey: .revision)
        try container.encode(data, forKey: .data)
    }

    /// Euclidean distance; `.infinity` when the vectors are not comparable.
    public func distance(to other: FeatureVector) -> Float {
        guard revision == other.revision, values.count == other.values.count else { return .infinity }
        var result: Float = 0
        vDSP_distancesq(values, 1, other.values, 1, &result, vDSP_Length(values.count))
        return result.squareRoot()
    }
}

/// What the background analysis pass records for one image.
public struct ImageAnalysis: Sendable, Codable {
    public var ocrText: String
    public var featurePrint: FeatureVector?
    public var colors: [DominantColor]

    public init(ocrText: String, featurePrint: FeatureVector?, colors: [DominantColor]) {
        self.ocrText = ocrText
        self.featurePrint = featurePrint
        self.colors = colors
    }
}

/// On-device analysis with Vision: OCR, image feature prints and dominant colours.
///
/// Every call works on a downsampled copy (longest edge ≤ `analysisPixels`), runs inside an
/// `autoreleasepool` and drops the bitmap before returning, so concurrent jobs (capped at 2
/// by the indexer) keep only a few tens of MB alive and release them immediately.
public enum VisionAnalyzer {
    /// Large enough for small print in screenshots; Vision downsamples further for feature prints.
    static let analysisPixels = 1600
    public static let ocrLanguages = ["zh-Hans", "en-US"]

    /// Full analysis of a file. `nil` when the file cannot be decoded.
    public static func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        await analyze(fileAt: url, format: format, options: AnalysisOptions())
    }

    /// The kinds of analysis `options` turns on; the others are left empty.
    public static func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis? {
        // Audio cover art and font specimens say nothing about the asset's look: skip them.
        if let format, !format.isAnalyzable {
            return ImageAnalysis(ocrText: "", featurePrint: nil, colors: [])
        }
        if format?.strategy == .imageIO {
            return await offMain {
                guard let image = ThumbnailService.imageIOThumbnail(at: url, maxPixels: analysisPixels) else { return nil }
                return analyze(image: image, options: options)
            }
        }
        // Video poster frames, QuickLook renders and design-file previews.
        guard let image = try? await MediaRenderer.image(at: url, format: format, maxPixels: analysisPixels) else { return nil }
        return await offMain { analyze(image: image, options: options) }
    }

    /// Feature print of a file outside the library (e.g. dropped onto the search field).
    public static func featurePrint(fileAt url: URL) async -> FeatureVector? {
        await offMain {
            guard let image = ThumbnailService.imageIOThumbnail(at: url, maxPixels: analysisPixels) else { return nil }
            return featurePrint(of: image)
        }
    }

    /// Feature print of in-memory image data (e.g. an image dragged out of a browser).
    public static func featurePrint(imageData: Data) async -> FeatureVector? {
        await offMain {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(imageData as CFData, options),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: analysisPixels,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary)
            else { return nil }
            return featurePrint(of: image)
        }
    }

    // MARK: - Synchronous work (call off the main thread)

    static func analyze(image: CGImage, options: AnalysisOptions = AnalysisOptions()) -> ImageAnalysis {
        autoreleasepool {
            let textRequest = options.ocr == .off ? nil : makeTextRequest(level: options.ocr == .fast ? .fast : .accurate)
            let printRequest = options.similarity ? VNGenerateImageFeaturePrintRequest() : nil
            let requests: [VNRequest] = [textRequest, printRequest].compactMap { $0 }
            if !requests.isEmpty {
                // One handler for both requests: the image is prepared once.
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform(requests)
            }
            return ImageAnalysis(
                ocrText: textRequest.map(text(from:)) ?? "",
                featurePrint: printRequest.flatMap(vector(from:)),
                colors: options.colors ? DominantColorExtractor.extract(from: image) : []
            )
        }
    }

    static func featurePrint(of image: CGImage) -> FeatureVector? {
        autoreleasepool {
            let request = VNGenerateImageFeaturePrintRequest()
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return vector(from: request)
        }
    }

    static func recognizeText(in image: CGImage) -> String {
        autoreleasepool {
            let request = makeTextRequest()
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return text(from: request)
        }
    }

    private static func makeTextRequest(level: VNRequestTextRecognitionLevel = .accurate) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = ocrLanguages
        request.usesLanguageCorrection = true
        return request
    }

    /// Lines in reading order (top to bottom, then left to right).
    private static func text(from request: VNRecognizeTextRequest) -> String {
        let observations = (request.results ?? []).sorted {
            let dy = $0.boundingBox.midY - $1.boundingBox.midY
            if abs(dy) > 0.01 { return dy > 0 } // Vision's origin is bottom-left
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
        return observations
            .compactMap { $0.topCandidates(1).first }
            .filter { $0.confidence >= 0.3 }
            .map(\.string)
            .joined(separator: "\n")
    }

    private static func vector(from request: VNGenerateImageFeaturePrintRequest) -> FeatureVector? {
        guard let observation = request.results?.first else { return nil }
        let data = observation.data
        let values: [Float]
        switch observation.elementType {
        case .float:
            values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        case .double:
            values = data.withUnsafeBytes { $0.bindMemory(to: Double.self).map(Float.init) }
        default:
            return nil
        }
        guard !values.isEmpty else { return nil }
        return FeatureVector(revision: request.revision, values: values)
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: work())
            }
        }
    }
}
