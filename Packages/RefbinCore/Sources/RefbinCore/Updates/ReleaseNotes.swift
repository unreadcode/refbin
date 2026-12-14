import Foundation

/// Release notes split into blocks for display. Covers the Markdown that CHANGELOG.md and
/// GitHub Releases use: headings, bulleted and numbered lists (wrapped and nested), paragraphs,
/// fenced code and rules. Inline Markdown (bold, code, links) stays in the text.
public enum ReleaseNotesBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    /// `marker` is "•" for bullets or "1." for numbered items; `depth` counts nesting from 0.
    case listItem(marker: String, depth: Int, text: String)
    case paragraph(String)
    case code(String)
    case rule

    public static func parse(_ markdown: String) -> [ReleaseNotesBlock] {
        var blocks: [ReleaseNotesBlock] = []
        var paragraph: [String] = []
        var codeLines: [String]?

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.dropFirst().reduce(paragraph[0], joinWrapped)))
                paragraph = []
            }
        }

        for rawLine in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if let lines = codeLines {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    flushParagraph()
                    codeLines = []
                }
                continue
            }
            if codeLines != nil {
                codeLines?.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if let heading = heading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                continue
            }
            if trimmed.count >= 3, Set(trimmed.replacingOccurrences(of: " ", with: "")).count == 1,
               ["-", "*", "_"].contains(trimmed.first!) {
                flushParagraph()
                blocks.append(.rule)
                continue
            }
            if let item = listItem(rawLine) {
                flushParagraph()
                blocks.append(item)
                continue
            }
            // An indented line right after a list item continues it.
            if paragraph.isEmpty, rawLine.first == " " || rawLine.first == "\t",
               case let .listItem(marker, depth, text)? = blocks.last {
                blocks[blocks.count - 1] = .listItem(marker: marker, depth: depth, text: joinWrapped(text, trimmed))
                continue
            }
            paragraph.append(trimmed)
        }
        if let lines = codeLines { blocks.append(.code(lines.joined(separator: "\n"))) }
        flushParagraph()
        return blocks
    }

    /// Joins a line wrapped in the source: directly between two Chinese or Japanese characters
    /// (no spaces between words), otherwise with a space, which also keeps the usual space between
    /// Chinese text and a Latin word ("即使 Refbin").
    static func joinWrapped(_ first: String, _ second: String) -> String {
        guard let last = first.unicodeScalars.last, let next = second.unicodeScalars.first else { return first + second }
        return isCJK(last) && isCJK(next) ? first + second : first + " " + second
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, // CJK punctuation
             0x3040...0x30FF, // kana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, // ideographs
             0xFF00...0xFFEF: // full-width forms (，：（）)
            true
        default:
            false
        }
    }

    private static func heading(_ line: String) -> ReleaseNotesBlock? {
        let hashes = line.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " else { return nil }
        let text = line.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : .heading(level: hashes.count, text: text)
    }

    private static func listItem(_ line: String) -> ReleaseNotesBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.dropFirst(indent.count)
        let depth = min(width / 2, 4)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            return .listItem(marker: "•", depth: depth, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let after = rest.dropFirst(digits.count)
            if let delimiter = after.first, delimiter == "." || delimiter == ")", after.dropFirst().first == " " {
                return .listItem(marker: "\(digits).", depth: depth, text: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}
