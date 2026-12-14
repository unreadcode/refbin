import Foundation

/// Batch rename templates. Tokens (not localized, so templates are portable):
///
/// - `{name}` original file name without extension
/// - `{n}` sequence number; `{n:3}` zero-padded to 3 digits
/// - `{date}` today as `yyyy-MM-dd`; `{mdate}` file modification date
/// - `{w}` / `{h}` pixel width / height (empty if unknown)
///
/// The original extension is always kept.
public struct RenameTemplate: Sendable, Hashable {
    public var pattern: String
    public var startNumber: Int

    public init(pattern: String, startNumber: Int = 1) {
        self.pattern = pattern
        self.startNumber = startNumber
    }

    public static let tokens = ["{name}", "{n}", "{n:3}", "{date}", "{mdate}", "{w}", "{h}"]

    /// New full file name (with extension) for the asset at `index` in the batch.
    public func fileName(for asset: Asset, index: Int, now: Date = Date()) -> String {
        let base = renderBase(for: asset, index: index, now: now)
        return asset.fileExtension.isEmpty ? base : base + "." + originalExtension(of: asset)
    }

    func renderBase(for asset: Asset, index: Int, now: Date) -> String {
        let originalBase = (asset.fileName as NSString).deletingPathExtension
        var output = ""
        var remaining = Substring(pattern)

        while let open = remaining.firstIndex(of: "{") {
            output += remaining[..<open]
            guard let close = remaining[open...].firstIndex(of: "}") else {
                output += remaining[open...]
                remaining = ""
                break
            }
            let token = remaining[remaining.index(after: open)..<close]
            output += replacement(for: token, asset: asset, base: originalBase, index: index, now: now)
                ?? String(remaining[open...close])
            remaining = remaining[remaining.index(after: close)...]
        }
        output += remaining
        return Self.sanitize(output)
    }

    private func replacement(for token: Substring, asset: Asset, base: String, index: Int, now: Date) -> String? {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first?.lowercased() {
        case "name":
            return base
        case "n":
            let number = startNumber + index
            if parts.count == 2, let width = Int(parts[1]), width > 0, width <= 12 {
                let digits = String(abs(number))
                let padded = String(repeating: "0", count: max(0, width - digits.count)) + digits
                return number < 0 ? "-" + padded : padded
            }
            return String(number)
        case "date":
            return Self.dateFormatter.string(from: now)
        case "mdate":
            return Self.dateFormatter.string(from: asset.fileModifiedAt)
        case "w":
            return asset.width.map(String.init) ?? ""
        case "h":
            return asset.height.map(String.init) ?? ""
        default:
            return nil
        }
    }

    private func originalExtension(of asset: Asset) -> String {
        let ext = (asset.fileName as NSString).pathExtension
        return ext.isEmpty ? asset.fileExtension : ext
    }

    /// Replaces path separators and trims characters Finder rejects.
    static func sanitize(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}
