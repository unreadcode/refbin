import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import RefbinCore

/// A throwaway directory that is removed when the value is deinitialized.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RefbinTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func makeDirectory(_ relative: String) throws -> URL {
        let directory = url.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Writes a real PNG of the given size.
    @discardableResult
    func writePNG(_ relative: String, width: Int = 64, height: Int = 32) throws -> URL {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return file
    }

    func write(_ relative: String, contents: String) throws {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
    }
}

func makeAsset(_ relativePath: String, note: String = "", sourceURL: String? = nil) -> Asset {
    let name = (relativePath as NSString).lastPathComponent
    let ext = (name as NSString).pathExtension.lowercased()
    return Asset(
        relativePath: relativePath,
        fileName: name,
        fileExtension: ext,
        kind: SupportedFormat.forExtension(ext)?.kind ?? .other,
        folderID: nil,
        fileSize: 100,
        fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        note: note,
        sourceURL: sourceURL
    )
}

/// Polls `condition` until it holds or the timeout elapses.
func eventually(timeout: Duration = .seconds(10), _ condition: () async throws -> Bool) async rethrows -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return try await condition()
}

/// Indexing analysis without Vision: dominant colours only. A fresh `swift test` process
/// spends about 13 s loading the OCR model on its first image, longer than tests wait, while
/// tests that only need colours (or inject their own analysis) finish in milliseconds.
struct ColorOnlyAnalyzer: ImageAnalyzing {
    func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return ImageAnalysis(ocrText: "", featurePrint: nil, colors: DominantColorExtractor.extract(from: image))
    }

    func featurePrint(fileAt url: URL) async -> FeatureVector? { nil }
    func featurePrint(imageData: Data) async -> FeatureVector? { nil }
    func removeBackground(fileAt url: URL) async -> CutoutOutcome { .unreadable }
    func detectCodes(fileAt url: URL) async -> [DetectedCode]? { nil }
}
