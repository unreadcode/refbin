import Foundation
import Testing
@testable import RefbinCore

@Suite struct ColorAndOrientationTests {
    @Test func namesColorsByTheNearestReference() {
        #expect(ColorName.nearest(to: LabColor(hex: "#E53935")!) == .red)
        #expect(ColorName.nearest(to: LabColor(hex: "#1E88E5")!) == .blue)
        #expect(ColorName.nearest(to: LabColor(hex: "#FDD835")!) == .yellow)
        #expect(ColorName.nearest(to: LabColor(hex: "#43A047")!) == .green)
        #expect(ColorName.nearest(to: LabColor(hex: "#212121")!) == .black)
        #expect(ColorName.nearest(to: LabColor(hex: "#FAFAFA")!) == .white)
        #expect(ColorName.nearest(to: LabColor(hex: "#9E9E9E")!) == .gray)
        #expect(ColorName.nearest(to: LabColor(hex: "#6D4C41")!) == .brown)
        // Every reference names itself.
        for name in ColorName.allCases { #expect(ColorName.nearest(to: name.reference) == name) }
        #expect(Set(ColorName.allCases.map(\.tagName)).count == ColorName.allCases.count)
    }

    @Test func classifiesOrientation() {
        #expect(Orientation(width: 1920, height: 1080) == .landscape)
        #expect(Orientation(width: 1080, height: 1920) == .portrait)
        #expect(Orientation(width: 1000, height: 1030) == .square)
        #expect(Orientation(width: nil, height: 10) == nil)
        #expect(Orientation(width: 0, height: 10) == nil)
    }

    @Test func parsesTagLists() {
        #expect(BatchTagEdit.parseTags(" moodboard, blue，蓝色、 Blue ;; ") == ["moodboard", "blue", "蓝色"])
        #expect(BatchTagEdit.parseTags("").isEmpty)
        #expect(BatchTagEdit().isEmpty && !BatchTagEdit(replacesTags: true).isEmpty)
    }
}

@Suite(.serialized) struct BatchTaggingTests {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let session: LibrarySession

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"),
            analyzer: ColorOnlyAnalyzer())
    }

    private func indexed() async throws -> [Asset] {
        _ = try root.writePNG("wide.png", width: 200, height: 100)
        _ = try root.writePNG("tall.png", width: 100, height: 200)
        _ = try root.writePNG("square.png", width: 100, height: 100)
        await session.start()
        await session.rescan()
        #expect(await eventually {
            let assets = (try? await session.assets(matching: AssetQuery())) ?? []
            return assets.count == 3 && assets.allSatisfy { $0.width != nil }
        })
        return try await session.assets(matching: AssetQuery(sort: .nameAscending))
    }

    @Test func tagsByOrientationAndEditsInBatch() async throws {
        let assets = try await indexed()
        defer { Task { [session] in await session.stop() } }
        let ids = assets.compactMap(\.id)
        let byName = Dictionary(uniqueKeysWithValues: assets.map { ($0.fileName, $0.id!) })

        #expect(try await session.tagByOrientation(assets) == 3)
        var tags = try await session.tagNames(for: ids)
        #expect(tags[byName["wide.png"]!] == [Orientation.landscape.tagName])
        #expect(tags[byName["tall.png"]!] == [Orientation.portrait.tagName])
        #expect(tags[byName["square.png"]!] == [Orientation.square.tagName])

        // Add (keeps the others), then remove, then replace; rating together with tags.
        try await session.apply(BatchTagEdit(tags: ["ref", "blue"], rating: 4), to: ids)
        tags = try await session.tagNames(for: ids)
        #expect(ids.allSatisfy { Set(tags[$0] ?? []).isSuperset(of: ["ref", "blue"]) && tags[$0]?.count == 3 })
        try await session.apply(BatchTagEdit(removedTags: ["BLUE"]), to: [byName["wide.png"]!])
        #expect(try await session.tagNames(for: [byName["wide.png"]!])[byName["wide.png"]!]?.contains("blue") == false)
        try await session.apply(BatchTagEdit(tags: ["only"], replacesTags: true), to: [byName["tall.png"]!])
        #expect(try await session.tagNames(for: [byName["tall.png"]!])[byName["tall.png"]!] == ["only"])
        let rated = try await session.assets(matching: AssetQuery())
        #expect(rated.allSatisfy { $0.rating == 4 })
        try await session.apply(BatchTagEdit(rating: 9), to: ids)
        #expect(try await session.assets(matching: AssetQuery()).allSatisfy { $0.rating == 5 })
    }

    @Test func readsColorsOfManyItems() async throws {
        let assets = try await indexed()
        defer { Task { [session] in await session.stop() } }
        let ids = assets.compactMap(\.id)
        #expect(await eventually {
            let colors = (try? await session.dominantColors(for: ids)) ?? [:]
            return ids.allSatisfy { !(colors[$0] ?? []).isEmpty }
        })
        let colors = try await session.dominantColors(for: ids)
        for id in ids {
            let ratios = try #require(colors[id]).map(\.ratio)
            #expect(abs(ratios.reduce(0, +) - 1) < 0.05)
        }
        #expect(try await session.dominantColors(for: []).isEmpty)
    }
}

@Suite struct PluginUninstallSettingsTests {
    /// Uninstalling forgets a plugin's switch and grants; others are untouched.
    @Test func forgetDropsOnlyThatPlugin() throws {
        let dir = try TemporaryDirectory()
        let url = dir.url.appendingPathComponent("Plugins.json")
        let store = PluginSettingsStore(url: url)
        store.setEnabled(false, for: "com.example.a")
        store.grant([.selection, .network], to: "com.example.a")
        store.grant([.files], to: "com.example.b")
        store.forget("com.example.a")
        let reloaded = PluginSettingsStore(url: url)
        #expect(reloaded.isEnabled("com.example.a") && reloaded.granted("com.example.a").isEmpty)
        #expect(reloaded.granted("com.example.b") == [.files])
    }
}
