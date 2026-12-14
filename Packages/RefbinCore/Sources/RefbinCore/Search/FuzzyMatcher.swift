import Foundation

/// Scores how well a typed query matches a title, for the command palette.
///
/// Every query character must appear in order (case- and diacritic-insensitive). Matches
/// that start the title, start a word, or run consecutively score higher; a gap or a late
/// first match costs a little. CJK titles work the same way, character by character.
public enum FuzzyMatcher {
    /// `nil` = no match. Higher is better.
    public static func score(_ query: String, in title: String) -> Int? {
        let query = normalize(query).filter { !$0.isWhitespace }
        guard !query.isEmpty else { return 0 }
        let title = Array(normalize(title))
        let needle = Array(query)

        var score = 0
        var titleIndex = 0
        var previousMatch: Int?
        for character in needle {
            guard let found = title[titleIndex...].firstIndex(of: character) else { return nil }
            let isWordStart = found == 0 || !(title[found - 1].isLetter || title[found - 1].isNumber)
                || (title[found - 1].isLowercase && title[found].isUppercase)
            var points = 1
            if found == 0 { points += 8 }
            if isWordStart { points += 6 }
            if let previous = previousMatch {
                if found == previous + 1 { points += 5 } else { points -= min(found - previous - 1, 4) }
            } else {
                points -= min(found, 6)
            }
            score += points
            previousMatch = found
            titleIndex = found + 1
        }
        // Whole-substring and exact-prefix matches beat scattered ones.
        let joined = String(title)
        if joined.hasPrefix(query) { score += 20 } else if joined.contains(query) { score += 10 }
        // Shorter titles win ties.
        score -= title.count / 12
        return score
    }

    /// Best score over several strings (title, subtitle, keywords).
    public static func score(_ query: String, in candidates: [String]) -> Int? {
        candidates.enumerated().compactMap { index, text in
            // Later candidates (subtitles, keywords) count a little less than the title.
            score(query, in: text).map { $0 - index * 3 }
        }.max()
    }

    /// Extra search keys for Chinese text: full pinyin ("wang ge", so each syllable counts
    /// as a word start) and initials ("wg"), so
    /// titles can be found without switching input method. Empty for text without Han.
    public static func pinyinKeys(for text: String) -> [String] {
        guard text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) else { return [] }
        let latin = NSMutableString(string: text)
        CFStringTransform(latin, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(latin, nil, kCFStringTransformStripDiacritics, false)
        let syllables = (latin as String).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !syllables.isEmpty else { return [] }
        return [syllables.joined(separator: " "), String(syllables.compactMap(\.first))]
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
