import Foundation

/// Finds where pasted content came from, from what browsers put on the pasteboard next to
/// a copied image: a URL, Chromium's source-URL type, or HTML with an `<img>`.
public enum PasteboardSource {
    /// The first http(s) URL among the candidates, in order of reliability.
    public static func sourceURL(urls: [URL] = [], chromiumSourceURL: String? = nil, html: String? = nil, text: String? = nil) -> URL? {
        if let url = urls.first(where: isWeb) { return url }
        if let string = chromiumSourceURL, let url = webURL(string) { return url }
        if let html, let url = imageURL(inHTML: html) { return url }
        if let text, let url = webURL(text) { return url }
        return nil
    }

    /// `src` of the first `<img>` (resolved against `<base href>` when relative), else the first link.
    public static func imageURL(inHTML html: String) -> URL? {
        let base = firstAttribute("href", ofTag: "base", in: html).flatMap(webURL)
        for (tag, attribute) in [("img", "src"), ("img", "srcset"), ("a", "href")] {
            guard var value = firstAttribute(attribute, ofTag: tag, in: html) else { continue }
            if attribute == "srcset" { value = String(value.split(separator: " ").first ?? "") }
            let decoded = value.replacingOccurrences(of: "&amp;", with: "&")
            if let url = webURL(decoded) { return url }
            if let base, let url = URL(string: decoded, relativeTo: base)?.absoluteURL, isWeb(url) { return url }
        }
        return nil
    }

    /// A single http(s) URL, possibly with surrounding whitespace.
    public static func webURL(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed), isWeb(url), url.host?.isEmpty == false
        else { return nil }
        return url
    }

    /// A name for a pasted image: the URL's file name when it looks like one, else `fallback`.
    public static func suggestedName(for source: URL?, fileExtension: String, fallback: String) -> String {
        let stem = source.map { ($0.lastPathComponent as NSString).deletingPathExtension } ?? ""
        let pathExtension = source?.pathExtension.lowercased() ?? ""
        let looksLikeFile = !stem.isEmpty && stem != "/" && SupportedFormat.forExtension(pathExtension) != nil
        let base = looksLikeFile ? (stem.removingPercentEncoding ?? stem) : fallback
        let safe = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return String(safe.prefix(120)) + "." + fileExtension
    }

    static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private static func firstAttribute(_ attribute: String, ofTag tag: String, in html: String) -> String? {
        let pattern = "<\(tag)\\b[^>]*?\\s\(attribute)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html))
        else { return nil }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: html) { return String(html[range]) }
        }
        return nil
    }
}
