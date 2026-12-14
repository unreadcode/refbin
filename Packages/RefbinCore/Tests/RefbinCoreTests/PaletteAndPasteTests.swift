import Foundation
import Testing
@testable import RefbinCore

@Suite struct FuzzyMatcherTests {
    @Test func matchesInOrderAndRanksSensibly() {
        #expect(FuzzyMatcher.score("xyz", in: "Grid") == nil)
        #expect(FuzzyMatcher.score("", in: "Grid") == 0)
        #expect(FuzzyMatcher.score("grd", in: "Grid") != nil)
        #expect(FuzzyMatcher.score("dirg", in: "Grid") == nil) // order matters

        func rank(_ query: String, _ titles: [String]) -> [String] {
            titles.compactMap { title in FuzzyMatcher.score(query, in: title).map { (title, $0) } }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        #expect(rank("tr", ["Show Trash", "Trash", "Filter by Color: Red"]).first == "Trash")
        #expect(rank("vg", ["View as Grid", "Move to Trash", "Reveal in Finder"]).first == "View as Grid")
        #expect(rank("palette", ["Open Palette Board", "Plugin Console"]).first == "Open Palette Board")
        #expect(rank("ref", ["Moodboards › References", "Reveal in Finder", "Refresh"]).first == "Refresh")
    }

    @Test func ignoresCaseDiacriticsAndWidthAndHandlesCJK() {
        #expect(FuzzyMatcher.score("cafe", in: "Café Moodboard") != nil)
        #expect(FuzzyMatcher.score("ＧＲＩＤ", in: "grid") != nil)
        #expect(FuzzyMatcher.score("色板", in: "打开色板看板") != nil)
        #expect(FuzzyMatcher.score("废纸", in: "显示废纸篓") != nil)
        #expect(FuzzyMatcher.score("纸废", in: "显示废纸篓") == nil)
        // Pinyin, full or initials.
        #expect(FuzzyMatcher.pinyinKeys(for: "以网格显示") == ["yi wang ge xian shi", "ywgxs"])
        #expect(FuzzyMatcher.pinyinKeys(for: "Grid").isEmpty)
        #expect(FuzzyMatcher.score("wg", in: ["以网格显示"] + FuzzyMatcher.pinyinKeys(for: "以网格显示")) != nil)
        #expect(FuzzyMatcher.score("feizhi", in: ["废纸篓"] + FuzzyMatcher.pinyinKeys(for: "废纸篓")) != nil)
        // A syllable at the start beats one at the end ("lan": 蓝色 before 筛选栏).
        let blue = FuzzyMatcher.score("lan", in: ["蓝色"] + FuzzyMatcher.pinyinKeys(for: "蓝色"))!
        let bar = FuzzyMatcher.score("lan", in: ["隐藏筛选栏"] + FuzzyMatcher.pinyinKeys(for: "隐藏筛选栏"))!
        #expect(blue > bar)
        // Keywords count, slightly below the title.
        let title = FuzzyMatcher.score("grid", in: ["Grid"])!
        let keyword = FuzzyMatcher.score("grid", in: ["网格", "grid"])!
        #expect(title > keyword)
    }
}

@Suite struct PasteboardSourceTests {
    @Test func picksTheMostReliableSource() {
        let page = URL(string: "https://example.com/page")!
        #expect(PasteboardSource.sourceURL(urls: [URL(fileURLWithPath: "/tmp/a.png"), page]) == page)
        #expect(PasteboardSource.sourceURL(chromiumSourceURL: " https://cdn.example.com/x.jpg ")?.host == "cdn.example.com")
        #expect(PasteboardSource.sourceURL(text: "see https://example.com") == nil) // only a bare URL counts
        #expect(PasteboardSource.sourceURL(text: "https://example.com/a.png\n")?.path == "/a.png")
        #expect(PasteboardSource.sourceURL(text: "javascript:alert(1)") == nil)
        #expect(PasteboardSource.sourceURL() == nil)
    }

    @Test func readsImageURLsFromCopiedHTML() {
        let chrome = #"<meta charset='utf-8'><img src="https://images.example.com/photos/sun%20set.jpg?w=1200&amp;q=80" alt="Sunset"/>"#
        #expect(PasteboardSource.imageURL(inHTML: chrome)?.absoluteString == "https://images.example.com/photos/sun%20set.jpg?w=1200&q=80")
        let relative = #"<html><base href="https://example.com/gallery/"><IMG class=x SRC='img/one.png'></html>"#
        #expect(PasteboardSource.imageURL(inHTML: relative)?.absoluteString == "https://example.com/gallery/img/one.png")
        let srcset = #"<img data-x="1" srcset="https://example.com/2x.webp 2x, https://example.com/1x.webp 1x">"#
        #expect(PasteboardSource.imageURL(inHTML: srcset)?.lastPathComponent == "2x.webp")
        let link = #"<a href="https://example.com/post/42">post</a>"#
        #expect(PasteboardSource.imageURL(inHTML: link)?.path == "/post/42")
        #expect(PasteboardSource.imageURL(inHTML: #"<img src="data:image/png;base64,AAAA">"#) == nil)
        #expect(PasteboardSource.imageURL(inHTML: "<p>No images</p>") == nil)
    }

    @Test func suggestsFileNamesFromTheSource() {
        let named = URL(string: "https://example.com/photos/Sun%20Set.JPG?w=1")
        #expect(PasteboardSource.suggestedName(for: named, fileExtension: "png", fallback: "Pasted Image") == "Sun Set.png")
        let page = URL(string: "https://example.com/post/42")
        #expect(PasteboardSource.suggestedName(for: page, fileExtension: "png", fallback: "Pasted Image") == "Pasted Image.png")
        #expect(PasteboardSource.suggestedName(for: nil, fileExtension: "jpg", fallback: "Pasted Image") == "Pasted Image.jpg")
    }
}
