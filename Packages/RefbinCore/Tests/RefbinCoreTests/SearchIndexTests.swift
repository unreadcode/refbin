import Foundation
import GRDB
import Testing
@testable import RefbinCore

@Suite("Full-text search (FTS5 trigram + LIKE fallback)")
struct SearchIndexTests {
    let database: LibraryDatabase

    init() throws {
        database = try LibraryDatabase.inMemory()
        try database.writer.write { db in
            var a = makeAsset("设计稿/首页设计稿终版.png", note: "landing hero")
            var b = makeAsset("ui/Button States.png", note: "primary 按钮")
            var c = makeAsset("photos/IMG_0001.jpg", sourceURL: "https://example.com/gallery")
            try a.insert(db)
            try b.insert(db)
            try c.insert(db)
        }
    }

    private func search(_ text: String) throws -> [String] {
        try database.writer.read { db in
            try AssetRepository.fetchAssets(db, query: AssetQuery(text: text, sort: .nameAscending)).map(\.fileName)
        }
    }

    @Test func chineseSubstringOfThreeCharactersUsesTrigramIndex() throws {
        #expect(try search("设计稿") == ["首页设计稿终版.png"])
    }

    @Test func shortChineseTermFallsBackToLike() throws {
        #expect(try search("按钮") == ["Button States.png"])
        #expect(try search("首页") == ["首页设计稿终版.png"])
    }

    @Test func shortLatinTermFallsBackToLikeCaseInsensitively() throws {
        #expect(try search("st") == ["Button States.png"])
    }

    @Test func matchesNoteAndSourceURL() throws {
        #expect(try search("hero") == ["首页设计稿终版.png"])
        #expect(try search("example.com") == ["IMG_0001.jpg"])
    }

    @Test func multipleTermsAreAnded() throws {
        #expect(try search("button primary") == ["Button States.png"])
        #expect(try search("button hero").isEmpty)
    }

    @Test func likeWildcardsInQueryAreLiteral() throws {
        #expect(try search("%").isEmpty)
        #expect(try search("_0").count == 1)
    }

    @Test func quotesInQueryDoNotBreakFTSSyntax() throws {
        #expect(try search("\"Button").isEmpty)
        #expect(try search("a\"b\"c OR NOT").isEmpty)
    }

    @Test func tagsAndOCRAreIndexedThroughTriggers() throws {
        try database.writer.write { db in
            var tag = Tag(name: "Dashboard")
            try tag.insert(db)
            try AssetTag(assetID: 3, tagID: tag.id!).insert(db)
            try db.execute(sql: "INSERT INTO assetOCR(assetID, text, recognizedAt) VALUES (1, '立即购买', ?)", arguments: [Date()])
        }
        #expect(try search("dashboard") == ["IMG_0001.jpg"])
        #expect(try search("立即购买") == ["首页设计稿终版.png"])

        try database.writer.write { db in
            try db.execute(sql: "UPDATE tag SET name = 'Analytics'")
        }
        #expect(try search("dashboard").isEmpty)
        #expect(try search("analytics") == ["IMG_0001.jpg"])

        try database.writer.write { db in
            try db.execute(sql: "DELETE FROM assetTag")
        }
        #expect(try search("analytics").isEmpty)
    }

    @Test func deletingAssetRemovesIndexRow() throws {
        try database.writer.write { db in
            _ = try Asset.deleteOne(db, key: 1)
        }
        #expect(try search("设计稿").isEmpty)
        let rows = try database.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assetSearch") }
        #expect(rows == 2)
    }

    @Test func trashedAssetsAreHiddenFromAllButShownInTrash() async throws {
        try await database.writer.write { db in
            try db.execute(sql: "UPDATE asset SET deletedAt = ? WHERE id = 2", arguments: [Date()])
        }
        #expect(try search("button").isEmpty)
        let trash = try await database.writer.read { db in
            try AssetRepository.fetchAssets(db, query: AssetQuery(scope: .trash, text: "button"))
        }
        #expect(trash.map(\.fileName) == ["Button States.png"])
    }
}
