import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RefbinCore

private func writeImage(_ image: CGImage, to url: URL, type: UTType = .png, properties: [CFString: Any] = [:]) throws {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

private func canvas(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context)
    return context.makeImage()!
}

@Suite struct BarcodeTests {
    @Test func readsQRCodesFromScreenshots() throws {
        let dir = try TemporaryDirectory()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://example.com/refbin?q=1".utf8)
        filter.correctionLevel = "M"
        let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let qr = CIContext().createCGImage(code, from: code.extent)!
        // A "screenshot": white page with the code somewhere in it.
        let page = canvas(width: 900, height: 700) { context in
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 700))
            context.draw(qr, in: CGRect(x: 120, y: 150, width: qr.width, height: qr.height))
        }
        let url = dir.url.appendingPathComponent("shot.png")
        try writeImage(page, to: url)

        let codes = try #require(BarcodeDetector.detect(fileAt: url))
        #expect(codes.count == 1)
        #expect(codes.first?.payload == "https://example.com/refbin?q=1")
        #expect(codes.first?.webURL?.host == "example.com")
        #expect(codes.first?.kindName == String(localized: "QR code", bundle: .module))

        let blank = dir.url.appendingPathComponent("blank.png")
        try writeImage(canvas(width: 200, height: 200) { $0.setFillColor(.white); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 200)) }, to: blank)
        #expect(BarcodeDetector.detect(fileAt: blank)?.isEmpty == true)
        #expect(BarcodeDetector.detect(fileAt: dir.url.appendingPathComponent("missing.png")) == nil)
    }

    @Test func onlyHTTPLinksOpenInTheBrowser() {
        #expect(DetectedCode(payload: " https://a.example/x ", symbology: "QR").webURL != nil)
        #expect(DetectedCode(payload: "http://a.example", symbology: "QR").webURL != nil)
        #expect(DetectedCode(payload: "javascript:alert(1)", symbology: "QR").webURL == nil)
        #expect(DetectedCode(payload: "file:///etc/passwd", symbology: "QR").webURL == nil)
        #expect(DetectedCode(payload: "WIFI:S:home;T:WPA;P:secret;;", symbology: "QR").webURL == nil)
        #expect(DetectedCode(payload: "4006381333931", symbology: "VNBarcodeSymbologyEAN13").kindName == "EAN-13")
    }
}

@Suite struct ForegroundCutoutTests {
    @Test func reportsWhenThereIsNoSubject() throws {
        let dir = try TemporaryDirectory()
        let url = dir.url.appendingPathComponent("flat.png")
        try writeImage(canvas(width: 300, height: 200) { $0.setFillColor(CGColor(gray: 0.5, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 200)) }, to: url)
        #expect(ForegroundCutout.cutout(fileAt: url) == .noSubject)
        #expect(ForegroundCutout.cutout(fileAt: dir.url.appendingPathComponent("missing.png")) == .unreadable)
    }

    /// When Vision finds a subject, the PNG has the image's size and transparent corners.
    @Test func cutsOutASubjectWithTransparency() throws {
        let dir = try TemporaryDirectory()
        let url = dir.url.appendingPathComponent("subject.png")
        let image = canvas(width: 480, height: 360) { context in
            context.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.93, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 360))
            context.setFillColor(CGColor(red: 0.85, green: 0.15, blue: 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 150, y: 90, width: 180, height: 180))
        }
        try writeImage(image, to: url)
        switch ForegroundCutout.cutout(fileAt: url) {
        case let .png(data):
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let output = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(output.width == 480 && output.height == 360)
            #expect(output.alphaInfo != .none && output.alphaInfo != .noneSkipLast)
            #expect(alpha(of: output, x: 2, y: 2) < 30)
        case .noSubject:
            // The segmentation model may see no subject in a synthetic picture; that is a
            // valid answer, and the app shows it as such.
            break
        case .unreadable, .unavailable:
            Issue.record("A readable image must not fail")
        }
    }

    private func alpha(of image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel[3]
    }
}

@Suite struct PaletteExportTests {
    let palette = ExportPalette(images: [
        [DominantColor(color: LabColor(hex: "#1E88E5")!, ratio: 0.7), DominantColor(color: LabColor(hex: "#FAFAFA")!, ratio: 0.3)],
        [DominantColor(color: LabColor(hex: "#1F86E3")!, ratio: 0.5), DominantColor(color: LabColor(hex: "#3949AB")!, ratio: 0.5)],
    ])

    @Test func mergesAndRanksColorsAcrossImages() {
        // The two near-identical blues merge into the heaviest entry.
        #expect(palette.entries.map(\.name) == ["blue", "blue-2", "white"])
        #expect(palette.entries.first?.hex == "#1E88E5")
        #expect(abs(palette.entries.first!.weight - 0.6) < 0.001)
        #expect(abs(palette.entries.map(\.weight).reduce(0, +) - 1) < 0.001)
    }

    @Test func generatesCode() {
        let css = palette.code(.cssVariables)
        #expect(css.hasPrefix(":root {") && css.contains("--color-blue: #1E88E5;") && css.contains("--color-blue-2: #3949AB;"))
        let tailwind = palette.code(.tailwind)
        #expect(tailwind.contains("module.exports") && tailwind.contains("'blue-2': '#3949AB',"))
        let swift = palette.code(.swiftUI)
        #expect(swift.contains("static let paletteBlue2 = Color(red: 0.224, green: 0.286, blue: 0.671)"))
        let svg = palette.code(.svg)
        #expect(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"360\""))
        #expect(svg.components(separatedBy: "<rect").count == 4)
        #expect(svg.contains("fill=\"#1D1D1F\"")) // dark text on the white swatch
        // The SVG is well-formed XML.
        #expect((try? XMLDocument(xmlString: svg)) != nil)
    }
}

@Suite struct ExportPrivacyTests {
    private func photo(in dir: TemporaryDirectory) throws -> URL {
        let url = dir.url.appendingPathComponent("photo.jpg")
        let image = canvas(width: 400, height: 300) { context in
            context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        try writeImage(image, to: url, type: .jpeg, properties: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.23, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 121.47, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test Lens 50mm", kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam", kCGImagePropertyTIFFModel: "X1"],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ])
        return url
    }

    private func properties(_ url: URL) -> [CFString: Any] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    @Test func removesLocationAndCameraByDefault() async throws {
        let dir = try TemporaryDirectory()
        let source = try photo(in: dir)
        #expect(properties(source)[kCGImagePropertyGPSDictionary] != nil)
        let out = try TemporaryDirectory()

        let clean = try await ImageExporter.export(source, to: out.url, options: ExportOptions(format: .jpeg))
        let cleaned = properties(clean)
        #expect(cleaned[kCGImagePropertyGPSDictionary] == nil)
        #expect((cleaned[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] == nil)
        #expect((cleaned[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil)

        let kept = try await ImageExporter.export(source, to: out.url, options: ExportOptions(format: .png, removesPrivateMetadata: false))
        let keptProperties = properties(kept)
        #expect(keptProperties[kCGImagePropertyGPSDictionary] != nil)
        #expect((keptProperties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "TestCam")
    }

    @Test func estimatesOutputSize() async throws {
        let dir = try TemporaryDirectory()
        var sources: [(url: URL, bytes: Int64)] = []
        for index in 0..<5 {
            let url = try dir.writePNG("p\(index).png", width: 300, height: 200)
            let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            sources.append((url, bytes))
        }
        // One item: encoded for real.
        let single = try #require(await ImageExporter.estimate(Array(sources.prefix(1)), options: ExportOptions(format: .jpeg, quality: 0.8)))
        let actual = try await ImageExporter.encodedSize(of: sources[0].url, options: ExportOptions(format: .jpeg, quality: 0.8))
        #expect(single.isExact && single.estimatedBytes == Int64(actual))
        // Many items: extrapolated from three samples.
        let many = try #require(await ImageExporter.estimate(sources, options: ExportOptions(format: .jpeg, quality: 0.8)))
        #expect(!many.isExact && many.originalBytes == sources.reduce(0) { $0 + $1.bytes })
        #expect(abs(Double(many.estimatedBytes) - Double(actual) * 5) < Double(actual) * 0.5)
        // Lower quality → smaller.
        let small = try #require(await ImageExporter.estimate(Array(sources.prefix(1)), options: ExportOptions(format: .jpeg, quality: 0.1)))
        #expect(small.estimatedBytes <= single.estimatedBytes)
        #expect(await ImageExporter.estimate([], options: ExportOptions(format: .png)) == nil)
    }
}
