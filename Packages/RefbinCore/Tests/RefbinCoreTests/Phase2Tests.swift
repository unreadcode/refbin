import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import RefbinCore

@Suite("Gallery layout engine")
struct GalleryLayoutEngineTests {
    let metrics = GalleryLayoutEngine.Metrics(targetSize: 200, spacing: 10, insets: 20, captionHeight: 30, listRowHeight: 40)

    @Test func masonryFillsShortestColumnAndKeepsAspect() {
        let engine = GalleryLayoutEngine(mode: .masonry, metrics: metrics)
        // width 680 → available 640 → 3 columns of (640 - 20) / 3 = 206
        let result = engine.layout(aspectRatios: [1, 2, 0.5, 1], width: 680)
        #expect(result.frames.count == 4)
        let column = result.frames[0].width
        #expect(column == 206)
        #expect(result.frames[0].height == CGFloat(236))
        #expect(result.frames[1].height == CGFloat(133))
        #expect(result.frames[2].height == CGFloat(442))
        // 4th goes under the shortest (2nd) column.
        #expect(result.frames[3].minX == result.frames[1].minX)
        #expect(result.frames[3].minY == result.frames[1].maxY + 10)
        #expect(result.contentHeight == result.frames[2].maxY + 20)
    }

    @Test func justifiedRowsAreFlushWithBothEdges() {
        let engine = GalleryLayoutEngine(mode: .justified, metrics: metrics)
        let ratios: [CGFloat] = [1.5, 1, 0.75, 2, 1.33, 1, 1, 1.78, 0.66]
        let width: CGFloat = 900
        let result = engine.layout(aspectRatios: ratios, width: width)
        #expect(result.frames.count == ratios.count)

        let rows = Dictionary(grouping: result.frames, by: \.minY).sorted { $0.key < $1.key }
        #expect(rows.count >= 2)
        for (index, row) in rows.enumerated() {
            let sorted = row.value.sorted { $0.minX < $1.minX }
            #expect(sorted.first?.minX == 20)
            #expect(Set(sorted.map(\.height)).count == 1)
            if index < rows.count - 1 {
                #expect(sorted.last!.maxX == width - 20)
            } else {
                #expect(sorted.last!.maxX <= width - 20)
            }
        }
    }

    @Test func extremeAndUnknownRatiosAreClamped() {
        #expect(GalleryLayoutEngine.clamp(100) == 4)
        #expect(GalleryLayoutEngine.clamp(0.01) == 0.25)
        #expect(GalleryLayoutEngine.clamp(.nan) == 1)
        #expect(GalleryLayoutEngine.clamp(0) == 1)
    }

    @Test func gridAndListAreRegular() {
        let grid = GalleryLayoutEngine(mode: .grid, metrics: metrics).layout(aspectRatios: Array(repeating: 3, count: 7), width: 680)
        #expect(Set(grid.frames.map { "\($0.width)x\($0.height)" }).count == 1)
        #expect(grid.frames[3].minX == grid.frames[0].minX)
        #expect(grid.frames[3].minY > grid.frames[0].maxY)

        let list = GalleryLayoutEngine(mode: .list, metrics: metrics).layout(aspectRatios: [1, 1, 1], width: 500)
        #expect(list.frames.map(\.height) == [40, 40, 40])
        #expect(list.frames[1].minY == list.frames[0].maxY)
        #expect(list.frames[0].width == 460)
    }

    @Test func emptyInputHasNoHeight() {
        for mode in GalleryViewMode.allCases {
            #expect(GalleryLayoutEngine(mode: mode, metrics: metrics).layout(aspectRatios: [], width: 500).contentHeight == 0)
        }
    }

    @Test func narrowWindowStillHasOneColumn() {
        let result = GalleryLayoutEngine(mode: .masonry, metrics: metrics).layout(aspectRatios: [1, 1], width: 100)
        #expect(result.frames[0].minX == result.frames[1].minX)
    }
}

@Suite("Rename templates")
struct RenameTemplateTests {
    var asset: Asset {
        var asset = makeAsset("x/Hero Shot.PNG")
        asset.width = 1920
        asset.height = 1080
        return asset
    }

    @Test func tokens() {
        let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01
        #expect(RenameTemplate(pattern: "{name}-{n}").fileName(for: asset, index: 0) == "Hero Shot-1.PNG")
        #expect(RenameTemplate(pattern: "ref_{n:3}", startNumber: 7).fileName(for: asset, index: 2) == "ref_009.PNG")
        #expect(RenameTemplate(pattern: "{w}x{h}").fileName(for: asset, index: 0) == "1920x1080.PNG")
        #expect(RenameTemplate(pattern: "{date}").fileName(for: asset, index: 0, now: now).hasPrefix("2026-01-01"))
    }

    @Test func unknownTokensAndBracesAreLiteral() {
        #expect(RenameTemplate(pattern: "{nope}_{n").fileName(for: asset, index: 0) == "{nope}_{n.PNG")
    }

    @Test func separatorsAndLeadingDotsAreSanitized() {
        #expect(RenameTemplate(pattern: "a/b:c").fileName(for: asset, index: 0) == "a-b-c.PNG")
        #expect(RenameTemplate(pattern: "..hidden").fileName(for: asset, index: 0) == "hidden.PNG")
    }
}

@Suite("Batch operations and imports", .serialized)
struct BatchOperationTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url),
            rootURL: root.url,
            database: try LibraryDatabase.inMemory(),
            thumbnailDirectory: store.url.appendingPathComponent("thumbs")
        )
    }

    @Test func batchRenameKeepsRecordsAndResolvesClashes() async throws {
        try root.writePNG("a.png")
        try root.writePNG("b.png")
        try root.writePNG("shot.png") // will clash with the template output for the first file
        await session.rescan()
        let all = try await session.assets(matching: AssetQuery(sort: .nameAscending))
        let ids = all.filter { $0.fileName != "shot.png" }.compactMap(\.id)

        let result = try await session.batchRename(ids, template: RenameTemplate(pattern: "shot"))
        #expect(result.renamed == 2)
        await session.rescan()

        let names = try await session.assets(matching: AssetQuery(sort: .nameAscending)).map(\.fileName)
        #expect(names == ["shot 2.png", "shot 3.png", "shot.png"])
        #expect(try await session.assets(matching: AssetQuery()).compactMap(\.id).sorted() == all.compactMap(\.id).sorted())
    }

    @Test func exportConvertsAndResizes() async throws {
        try root.writePNG("big.png", width: 800, height: 400)
        await session.rescan()
        let id = try #require(try await session.assets(matching: AssetQuery()).first?.id)
        let output = try TemporaryDirectory()

        let result = try await session.export([id], options: ExportOptions(format: .jpeg, quality: 0.7, maxPixelSize: 200), to: output.url)
        #expect(result.failures.isEmpty)
        let file = try #require(result.exported.first)
        #expect(file.lastPathComponent == "big.jpg")
        let size = MediaProbe.pixelSize(of: file, format: nil)
        #expect(size?.width == 200)
        #expect(size?.height == 100)

        // Exporting again never overwrites.
        let again = try await session.export([id], options: ExportOptions(format: .jpeg), to: output.url)
        #expect(again.exported.first?.lastPathComponent == "big 2.jpg")
    }

    @Test func availableFormatsIncludeTheBasics() {
        let available = ExportFormat.available
        #expect(available.contains(.png))
        #expect(available.contains(.jpeg))
    }

    @Test func importRecordsSourceURL() async throws {
        let outside = try TemporaryDirectory()
        let file = try outside.writePNG("from-web.png")
        let source = URL(string: "https://example.com/page")!
        let result = try await session.importItems([ImportItem(url: file, sourceURL: source)], into: nil)
        #expect(result.importedCount == 1)
        let asset = try #require(try await session.assets(matching: AssetQuery()).first)
        #expect(asset.sourceURL == source.absoluteString)
    }

    @Test func importImageDataWritesAFile() async throws {
        let outside = try TemporaryDirectory()
        let data = try Data(contentsOf: try outside.writePNG("x.png"))
        let result = try await session.importImageData(data, suggestedName: "Pasted.png", sourceURL: nil, into: nil)
        #expect(result.importedCount == 1)
        #expect(try await session.assets(matching: AssetQuery()).map(\.fileName) == ["Pasted.png"])
    }

    @Test func downloadNameGetsExtensionFromMIME() {
        let url = URL(string: "https://cdn.example.com/img/12345")!
        let response = URLResponse(url: url, mimeType: "image/webp", expectedContentLength: 0, textEncodingName: nil)
        #expect(LibrarySession.fileName(for: url, response: response) == "12345.webp")
    }
}
