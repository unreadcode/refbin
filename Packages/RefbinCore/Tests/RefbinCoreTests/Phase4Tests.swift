import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RefbinCore

// MARK: - Fixtures

/// Builds a minimal but realistic Eagle `.library` package.
struct EagleFixture {
    let url: URL

    struct Item {
        var id: String
        var name: String
        var ext: String
        var tags: [String] = []
        var folders: [String] = []
        var star: Int?
        var annotation = ""
        var url = ""
        var btime: Double = 1_600_000_000_000
        var isDeleted = false
        var writeFile = true
        var fileName: String?
    }

    init(in directory: URL, name: String = "Design.library", folders: [[String: Any]], tagGroups: [[String: Any]] = [],
         starred: [String] = [], smartFolders: Int = 0, items: [Item]) throws {
        url = directory.appendingPathComponent(name, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: url.appendingPathComponent("images"), withIntermediateDirectories: true)
        let metadata: [String: Any] = [
            "folders": folders,
            "smartFolders": Array(repeating: ["id": "S", "name": "Smart", "conditions": []] as [String: Any], count: smartFolders),
            "quickAccess": [],
            "tagsGroups": tagGroups,
            "modificationTime": 1_700_000_000_000,
            "applicationVersion": "4.0.0",
        ]
        try JSONSerialization.data(withJSONObject: metadata).write(to: url.appendingPathComponent("metadata.json"))
        try JSONSerialization.data(withJSONObject: ["historyTags": [], "starredTags": starred])
            .write(to: url.appendingPathComponent("tags.json"))

        for item in items {
            let info = url.appendingPathComponent("images/\(item.id).info", isDirectory: true)
            try manager.createDirectory(at: info, withIntermediateDirectories: true)
            var json: [String: Any] = [
                "id": item.id, "name": item.name, "size": 100, "btime": item.btime, "mtime": item.btime,
                "ext": item.ext, "tags": item.tags, "folders": item.folders, "isDeleted": item.isDeleted,
                "url": item.url, "annotation": item.annotation, "modificationTime": item.btime,
                "width": 64, "height": 32, "palettes": [],
            ]
            if let star = item.star { json["star"] = star }
            try JSONSerialization.data(withJSONObject: json).write(to: info.appendingPathComponent("metadata.json"))
            if item.writeFile {
                let file = info.appendingPathComponent(item.fileName ?? "\(item.name).\(item.ext)")
                if item.ext == "png" {
                    try writeSolidPNG(to: file, seed: item.id)
                } else {
                    try Data("not really \(item.ext)".utf8).write(to: file)
                }
                try writeSolidPNG(to: info.appendingPathComponent("\(item.id)_thumbnail.png"), seed: "thumb")
            }
        }
    }
}

private func writeSolidPNG(to url: URL, seed: String, width: Int = 64, height: Int = 32) throws {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let hue = CGFloat(abs(seed.hashValue % 1000)) / 1000
    context.setFillColor(CGColor(srgbRed: hue, green: 1 - hue, blue: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: Int(hue * Double(width)) + 1, height: 4))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

/// Short H.264 clip with distinct frames.
func writeTestVideo(to url: URL, width: Int = 320, height: Int = 180, frames: Int = 30, fps: Int32 = 10) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for index in 0..<frames {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: index * 8, y: 40, width: 60, height: 60))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps))
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

/// 16-bit mono PCM WAV with a sine tone.
func writeTestWAV(to url: URL, seconds: Double = 1.5, sampleRate: Int = 22_050) throws {
    let count = Int(seconds * Double(sampleRate))
    var pcm = Data(capacity: count * 2)
    for index in 0..<count {
        let sample = Int16(sin(Double(index) * 2 * .pi * 440 / Double(sampleRate)) * 12_000)
        withUnsafeBytes(of: sample.littleEndian) { pcm.append(contentsOf: $0) }
    }
    func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var data = Data("RIFF".utf8) + le(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
    data += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(UInt32(sampleRate)) + le(UInt32(sampleRate * 2))
    data += le(UInt16(2)) + le(UInt16(16)) + Data("data".utf8) + le(UInt32(pcm.count)) + pcm
    try data.write(to: url)
}

/// Any TrueType/OpenType font shipped with macOS.
func systemFontFile() -> URL? {
    for directory in ["/System/Library/Fonts/Supplemental", "/System/Library/Fonts", "/Library/Fonts"] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        if let file = files.sorted().first(where: { $0.hasSuffix(".ttf") || $0.hasSuffix(".otf") }) {
            return URL(fileURLWithPath: directory).appendingPathComponent(file)
        }
    }
    return nil
}

/// A one-page vector PDF (Illustrator files saved with PDF compatibility look the same).
func writeTestPDF(to url: URL, width: CGFloat = 400, height: CGFloat = 300) throws {
    var box = CGRect(x: 0, y: 0, width: width, height: height)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1))
    context.fillEllipse(in: box.insetBy(dx: 50, dy: 50))
    context.endPDFPage()
    context.closePDF()
}

private func makeSession(root: URL, store: URL) throws -> LibrarySession {
    LibrarySession(
        descriptor: try LibraryRegistry.mountFolder(root),
        rootURL: root,
        database: try LibraryDatabase.inMemory(),
        thumbnailDirectory: store.appendingPathComponent("thumbs"))
}

// MARK: - Formats

@Suite struct MediaFormatTests {
    @Test func formatTableCoversPhase4Formats() {
        for ext in ["mp4", "mov", "mp3", "wav", "m4a", "ttf", "otf", "psd", "ai", "sketch", "dng", "cr2", "nef", "arw"] {
            #expect(SupportedFormat.forExtension(ext) != nil, "\(ext)")
        }
        #expect(SupportedFormat.forExtension("MP4")?.kind == .video)
        #expect(SupportedFormat.forExtension("m4a")?.kind == .audio)
        #expect(SupportedFormat.forExtension("otf")?.kind == .font)
        #expect(SupportedFormat.forExtension("psd")?.kind == .design)
        #expect(SupportedFormat.forExtension("wav")?.isAnalyzable == false)
        #expect(SupportedFormat.forExtension("mov")?.isAnalyzable == true)
        #expect(SupportedFormat.forExtension("xyz") == nil)
        #expect(Set(SupportedFormat.all.map(\.fileExtension)).count == SupportedFormat.all.count)
    }

    @Test func videoDimensionsDurationAndPosterFrame() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("clip.mp4")
        try await writeTestVideo(to: url)
        let format = SupportedFormat.forURL(url)
        let size = try #require(await MediaProbe.dimensions(of: url, format: format))
        #expect(size.width == 320 && size.height == 180)
        let duration = try #require(await MediaProbe.duration(of: url))
        #expect(abs(duration - 3) < 0.2)
        let frame = try await MediaRenderer.image(at: url, format: format, maxPixels: 256)
        #expect(frame.width == 256 && frame.height == 144)
    }

    @Test func audioDurationAndCard() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("tone.wav")
        try writeTestWAV(to: url)
        let format = SupportedFormat.forURL(url)
        #expect(await MediaProbe.dimensions(of: url, format: format) == nil)
        let duration = try #require(await MediaProbe.duration(of: url))
        #expect(abs(duration - 1.5) < 0.05)
        let card = try await MediaRenderer.image(at: url, format: format, maxPixels: 256)
        #expect(card.width == 256 && card.height == 256)
    }

    @Test func fontSpecimenAndInfo() async throws {
        let font = try #require(systemFontFile())
        let info = try #require(MediaRenderer.fontInfo(at: font))
        #expect(!info.name.isEmpty && info.faces >= 1)
        let specimen = try await MediaRenderer.image(at: font, format: SupportedFormat.forURL(font), maxPixels: 512)
        #expect(specimen.width == 512)
    }

    @Test func designFallbacks() async throws {
        let directory = try TemporaryDirectory()
        // Illustrator (PDF-compatible): page size + render.
        let ai = directory.url.appendingPathComponent("logo.ai")
        try writeTestPDF(to: ai)
        let aiSize = try #require(await MediaProbe.dimensions(of: ai, format: SupportedFormat.forURL(ai)))
        #expect(aiSize.width == 400 && aiSize.height == 300)
        let page = try #require(MediaRenderer.pdfPage(at: ai, maxPixels: 200))
        #expect(page.width == 200 && page.height == 150)

        // Sketch: ZIP with previews/preview.png.
        let staging = try directory.makeDirectory("sketch/previews")
        try writeSolidPNG(to: staging.appendingPathComponent("preview.png"), seed: "sketch", width: 300, height: 200)
        let sketch = directory.url.appendingPathComponent("screen.sketch")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory.url.appendingPathComponent("sketch")
        zip.arguments = ["-q", "-r", sketch.path, "previews"]
        try zip.run()
        zip.waitUntilExit()
        let preview = try #require(MediaRenderer.sketchPreview(at: sketch, maxPixels: 150))
        #expect(preview.width == 150 && preview.height == 100)
    }

    @Test func mixedLibraryIndexesEveryFormat() async throws {
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        try root.writePNG("photo.png", width: 80, height: 40)
        try await writeTestVideo(to: root.url.appendingPathComponent("clip.mov"), frames: 12)
        try writeTestWAV(to: root.url.appendingPathComponent("tone.wav"))
        let font = try #require(systemFontFile())
        try FileManager.default.copyItem(at: font, to: root.url.appendingPathComponent("type." + font.pathExtension))
        try writeTestPDF(to: root.url.appendingPathComponent("logo.ai"))

        let session = try makeSession(root: root.url, store: store.url)
        await session.start()
        defer { Task { [session] in await session.stop() } }
        let done = try await eventually(timeout: .seconds(60)) {
            let summary = try await session.writer.read { db in try AssetRepository.summary(db) }
            return summary.totalCount == 5 && summary.pendingIndexCount == 0 && summary.pendingAnalysisCount == 0
        }
        #expect(done)
        let assets = try await session.assets(matching: AssetQuery())
        let byExt = Dictionary(uniqueKeysWithValues: assets.map { ($0.fileExtension, $0) })
        #expect(byExt["mov"]?.kind == .video && byExt["mov"]?.width == 320)
        #expect(byExt["wav"]?.kind == .audio && byExt["wav"]?.metadataState == .ready)
        #expect(byExt[font.pathExtension]?.kind == .font)
        #expect(byExt["ai"]?.width == 400)
        #expect(assets.allSatisfy { $0.metadataState == .ready && $0.analysisState == .ready })
        // Every asset gets a grid thumbnail.
        for asset in assets {
            let thumbnail = try await session.thumbnails.thumbnail(for: asset, size: .small)
            #expect(thumbnail.width > 0, "\(asset.fileName)")
        }
        // Audio and fonts are not run through Vision; the video poster frame is.
        let videoInfo = try await session.writer.read { db in try LibrarySession.analysisInfo(db, asset: byExt["mov"]!.id!) }
        #expect(videoInfo.hasFeaturePrint && !videoInfo.colors.isEmpty)
        let audioInfo = try await session.writer.read { db in try LibrarySession.analysisInfo(db, asset: byExt["wav"]!.id!) }
        #expect(!audioInfo.hasFeaturePrint && audioInfo.colors.isEmpty)
    }
}

// MARK: - Eagle migration

@Suite(.serialized) struct EagleImportTests {
    nonisolated(unsafe) static let folders: [[String: Any]] = [
        ["id": "F1", "name": "UI / Mobile", "children": [
            ["id": "F1a", "name": "Icons", "children": []],
            ["id": "F1b", "name": "icons", "children": []],
        ]],
        ["id": "F2", "name": ".Hidden Refs", "children": []],
        ["id": "F3", "name": "Photos", "children": []],
    ]

    static let items: [EagleFixture.Item] = [
        .init(id: "A1", name: "button", ext: "png", tags: ["ui", "Blue"], folders: ["F1a"], star: 4,
              annotation: "Primary button", url: "https://example.com/button", btime: 1_500_000_000_000),
        .init(id: "A2", name: "shared", ext: "png", tags: ["ui"], folders: ["F1b", "F3"], star: 2),
        .init(id: "A3", name: "beach.jpg", ext: "png", folders: ["F3"], fileName: "beach.jpg.png"),
        .init(id: "A4", name: "trashed", ext: "png", folders: ["F2"], isDeleted: true),
        .init(id: "A5", name: "loose", ext: "png"),
        .init(id: "A6", name: "orphan", ext: "png", folders: ["GONE"]),
        .init(id: "A7", name: "model", ext: "blend", folders: ["F3"]),
        .init(id: "A8", name: "missing", ext: "png", folders: ["F3"], writeFile: false),
        .init(id: "A9", name: "a/b:c", ext: "png", tags: ["  "], folders: ["F3"], fileName: "a-b-c.png"),
    ]

    @Test func parsesLibraryPackage() throws {
        let directory = try TemporaryDirectory()
        let fixture = try EagleFixture(in: directory.url, folders: Self.folders,
                                       tagGroups: [["id": "G", "name": "Style", "tags": ["Blue", "Flat"], "color": "blue"]],
                                       starred: ["ui"], smartFolders: 2, items: Self.items)
        let library = try EagleLibrary(url: fixture.url)
        #expect(library.name == "Design")
        #expect(library.folders.map(\.id) == ["F1", "F1a", "F1b", "F2", "F3"])
        #expect(library.folders.first { $0.id == "F1b" }?.parentID == "F1")
        #expect(library.tagGroups == [.init(name: "Style", tags: ["Blue", "Flat"], color: "blue")])
        #expect(library.smartFolderCount == 2)
        #expect(try library.itemDirectories().count == Self.items.count)

        let item = try #require(EagleLibrary.item(at: fixture.url.appendingPathComponent("images/A1.info")))
        #expect(item.rating == 4 && item.annotation == "Primary button" && item.sourceURL == "https://example.com/button")
        #expect(item.addedAt == Date(timeIntervalSince1970: 1_500_000_000))
        #expect(item.fileURL?.lastPathComponent == "button.png")
        // Falls back to scanning the .info directory when the name was sanitised on disk.
        #expect(EagleLibrary.item(at: fixture.url.appendingPathComponent("images/A9.info"))?.fileURL?.lastPathComponent == "a-b-c.png")

        #expect(!EagleLibrary.isEagleLibrary(directory.url))
        #expect(throws: EagleLibrary.LoadError.self) { try EagleLibrary(url: directory.url) }
    }

    @Test func folderPathsAreSafeAndUnique() {
        let library = [
            EagleLibrary.Folder(id: "1", name: "UI / Mobile", parentID: nil, order: 0),
            EagleLibrary.Folder(id: "2", name: "Icons", parentID: "1", order: 0),
            EagleLibrary.Folder(id: "3", name: "icons", parentID: "1", order: 1),
            EagleLibrary.Folder(id: "4", name: "..dots", parentID: nil, order: 1),
            EagleLibrary.Folder(id: "5", name: "   ", parentID: nil, order: 2),
        ]
        let paths = LibrarySession.eagleFolderPaths(library, base: "Eagle")
        #expect(paths["1"] == "Eagle/UI - Mobile")
        #expect(paths["2"] == "Eagle/UI - Mobile/Icons")
        #expect(paths["3"] == "Eagle/UI - Mobile/icons 2")
        #expect(paths["4"] == "Eagle/dots")
        #expect(paths["5"]?.hasPrefix("Eagle/") == true && paths["5"] != "Eagle/")
        #expect(LibrarySession.eagleFileName("beach.jpg", ext: "jpg") == "beach.jpg")
        #expect(LibrarySession.eagleFileName("beach", ext: "jpg") == "beach.jpg")
    }

    @Test func migratesFoldersTagsRatingsNotesAndTrash() async throws {
        let eagleDirectory = try TemporaryDirectory()
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        let fixture = try EagleFixture(in: eagleDirectory.url, folders: Self.folders,
                                       tagGroups: [["id": "G", "name": "Style", "tags": ["Blue", "Flat"], "color": "blue"]],
                                       starred: ["ui"], smartFolders: 1, items: Self.items)
        let before = try snapshot(fixture.url)

        let session = try makeSession(root: root.url, store: store.url)
        await session.start()
        defer { Task { [session] in await session.stop() } }

        let result = try await session.importEagleLibrary(at: fixture.url, into: nil)
        #expect(result.importedCount == 7)
        #expect(result.unsupported == ["blend": 1])
        #expect(result.missingCount == 1)
        #expect(result.multiFolderCount == 1)
        #expect(result.trashedCount == 1)
        #expect(result.smartFolderCount == 1)
        #expect(result.folderCount == 5)
        #expect(result.tagGroupCount == 1)

        // Eagle's package is never modified.
        #expect(try snapshot(fixture.url) == before)

        let all = try await session.writer.read { db in try Asset.order(Asset.Columns.relativePath).fetchAll(db) }
        let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.relativePath, $0) })
        #expect(Set(byPath.keys) == [
            "UI - Mobile/Icons/button.png", "UI - Mobile/icons 2/shared.png", "Photos/beach.jpg.png",
            "Hidden Refs/trashed.png", "loose.png", "orphan.png", "Photos/a-b-c.png",
        ])

        let button = try #require(byPath["UI - Mobile/Icons/button.png"])
        #expect(button.rating == 4 && button.note == "Primary button" && button.sourceURL == "https://example.com/button")
        #expect(button.importedAt == Date(timeIntervalSince1970: 1_500_000_000))
        #expect(byPath["Hidden Refs/trashed.png"]?.isTrashed == true)
        #expect(byPath["loose.png"]?.isTrashed == false)

        let buttonTags = try await session.tags(for: button.id!).map(\.name).sorted()
        #expect(buttonTags == ["Blue", "ui"])
        let catalog = try await session.writer.read { db in try LibrarySession.tagCatalog(db) }
        let style = try #require(catalog.groups.first { $0.name == "Style" })
        #expect(style.color == "#1E88E5")
        #expect(Set(catalog.tags(in: style.id).map(\.tag.name)) == ["Blue", "Flat"])
        #expect(catalog.tags.first { $0.tag.name == "ui" }?.tag.isPinned == true)
        #expect(!catalog.tags.contains { $0.tag.name.trimmingCharacters(in: .whitespaces).isEmpty })

        // Folder tree mirrors Eagle (order preserved: UI before Hidden before Photos).
        let tree = try await session.folderTree()
        #expect(tree.map(\.folder.name) == ["UI - Mobile", "Hidden Refs", "Photos"])
        #expect(tree.first?.children?.map(\.folder.name) == ["Icons", "icons 2"])

        // Searching works on migrated notes right away.
        #expect(try await session.assets(matching: AssetQuery(text: "Primary")).map(\.fileName) == ["button.png"])

        // Running the same migration again adds nothing.
        let again = try await session.importEagleLibrary(at: fixture.url, into: nil)
        #expect(again.importedCount == 0 && again.alreadyPresentCount == 7)
        let count = try await session.writer.read { db in try Asset.fetchCount(db) }
        #expect(count == 7)
    }

    @Test func refusesDestinationsInsideOrAroundTheEagleLibrary() async throws {
        let outer = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        let fixture = try EagleFixture(in: outer.url, folders: Self.folders, items: Array(Self.items.prefix(1)))
        let before = try snapshot(fixture.url)
        // Library root inside the .library package, and a library root containing it.
        let inside = fixture.url.appendingPathComponent("Refbin", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        for root in [inside, outer.url] {
            let session = try makeSession(root: root, store: store.url)
            await #expect(throws: EagleLibrary.LoadError.self) {
                try await session.importEagleLibrary(at: fixture.url, into: nil)
            }
        }
        try FileManager.default.removeItem(at: inside)
        #expect(try snapshot(fixture.url) == before)
    }

    @Test func importsIntoASubfolder() async throws {
        let eagleDirectory = try TemporaryDirectory()
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        let fixture = try EagleFixture(in: eagleDirectory.url, folders: Self.folders, items: Array(Self.items.prefix(2)))
        let session = try makeSession(root: root.url, store: store.url)
        await session.start()
        defer { Task { [session] in await session.stop() } }
        let target = try await session.createFolder(named: "From Eagle", parent: nil)
        let result = try await session.importEagleLibrary(at: fixture.url, into: target.id)
        #expect(result.importedCount == 2)
        let paths = try await session.writer.read { db in try String.fetchAll(db, sql: "SELECT relativePath FROM asset ORDER BY 1") }
        #expect(paths == ["From Eagle/UI - Mobile/Icons/button.png", "From Eagle/UI - Mobile/icons 2/shared.png"])
    }

    private func snapshot(_ url: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let file as URL in enumerator where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result[file.path] = try Data(contentsOf: file)
        }
        return result
    }
}

// MARK: - Indexer regression

@Suite struct ScanQueueTests {
    /// `scanNow` used to return immediately when another scan was already running, so an
    /// import could apply metadata before its files had rows (seen as ~1 % loss at 3 000 items).
    @Test func scanNowWaitsForAScanAlreadyInProgress() async throws {
        let root = try TemporaryDirectory()
        let store = try TemporaryDirectory()
        for index in 0..<2_000 { try root.write("bulk/\(index).png", contents: "x") }
        let session = try makeSession(root: root.url, store: store.url)

        let first = Task { await session.indexer.scanNow(scope: "") }
        // Let the first scan get going, then add a file and ask again.
        try await Task.sleep(for: .milliseconds(5))
        try root.writePNG("late/late.png")
        await session.indexer.scanNow(scope: "late")
        let found = try await session.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM asset WHERE relativePath = 'late/late.png'")
        }
        #expect(found == 1)
        await first.value
        await session.stop()
    }
}
