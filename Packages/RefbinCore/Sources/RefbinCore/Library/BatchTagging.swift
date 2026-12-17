import Foundation
import GRDB

// Native batch tagging: the Palette Board and Smart Tagging features.

// MARK: - Colour names

/// Twelve everyday colour names, used to tag items by their dominant colours.
public enum ColorName: String, CaseIterable, Sendable {
    case red, orange, yellow, green, cyan, blue, purple, pink, brown, black, white, gray

    /// A typical shade of the colour, the one others are compared with.
    public var reference: LabColor {
        switch self {
        case .red: LabColor(hex: "#DC2828")!
        case .orange: LabColor(hex: "#F08C1E")!
        case .yellow: LabColor(hex: "#F0DC32")!
        case .green: LabColor(hex: "#3CAA46")!
        case .cyan: LabColor(hex: "#28BEC8")!
        case .blue: LabColor(hex: "#285AD2")!
        case .purple: LabColor(hex: "#823CBE")!
        case .pink: LabColor(hex: "#F082B4")!
        case .brown: LabColor(hex: "#82553C")!
        case .black: LabColor(hex: "#141414")!
        case .white: LabColor(hex: "#F5F5F5")!
        case .gray: LabColor(hex: "#808080")!
        }
    }

    /// The name of the closest reference colour (CIEDE2000).
    public static func nearest(to color: LabColor) -> ColorName {
        allCases.min { color.deltaE2000(to: $0.reference) < color.deltaE2000(to: $1.reference) }!
    }

    /// The tag added for this colour, in the app's language.
    public var tagName: String {
        switch self {
        case .red: String(localized: "red", bundle: .module, comment: "Colour tag")
        case .orange: String(localized: "orange", bundle: .module, comment: "Colour tag")
        case .yellow: String(localized: "yellow", bundle: .module, comment: "Colour tag")
        case .green: String(localized: "green", bundle: .module, comment: "Colour tag")
        case .cyan: String(localized: "cyan", bundle: .module, comment: "Colour tag")
        case .blue: String(localized: "blue", bundle: .module, comment: "Colour tag")
        case .purple: String(localized: "purple", bundle: .module, comment: "Colour tag")
        case .pink: String(localized: "pink", bundle: .module, comment: "Colour tag")
        case .brown: String(localized: "brown", bundle: .module, comment: "Colour tag")
        case .black: String(localized: "black", bundle: .module, comment: "Colour tag")
        case .white: String(localized: "white", bundle: .module, comment: "Colour tag")
        case .gray: String(localized: "gray", bundle: .module, comment: "Colour tag")
        }
    }
}

// MARK: - Orientation

public enum Orientation: String, CaseIterable, Sendable {
    case landscape, portrait, square

    /// `nil` when the size is unknown. Within 5 % of 1:1 counts as square.
    public init?(width: Int?, height: Int?) {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        self = ratio > 1.05 ? .landscape : ratio < 0.95 ? .portrait : .square
    }

    public var tagName: String {
        switch self {
        case .landscape: String(localized: "landscape", bundle: .module, comment: "Orientation tag")
        case .portrait: String(localized: "portrait", bundle: .module, comment: "Orientation tag")
        case .square: String(localized: "square", bundle: .module, comment: "Orientation tag")
        }
    }
}

// MARK: - Batch edit

/// One edit applied to many items at once.
public struct BatchTagEdit: Sendable, Equatable {
    /// Tags to add, or the complete new set when `replacesTags` is on.
    public var tags: [String]
    public var replacesTags: Bool
    public var removedTags: [String]
    /// `nil` keeps each item's rating.
    public var rating: Int?

    public init(tags: [String] = [], replacesTags: Bool = false, removedTags: [String] = [], rating: Int? = nil) {
        self.tags = tags
        self.replacesTags = replacesTags
        self.removedTags = removedTags
        self.rating = rating
    }

    /// Splits “a, b，c、d” into tag names.
    public static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { ",，、;；\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public var isEmpty: Bool { !replacesTags && tags.isEmpty && removedTags.isEmpty && rating == nil }
}

extension LibrarySession {
    /// Dominant colours of many items in one read (largest share first).
    public func dominantColors(for ids: [AssetID]) async throws -> [AssetID: [DominantColor]] {
        guard !ids.isEmpty else { return [:] }
        return try await writer.read { db in
            var result: [AssetID: [DominantColor]] = [:]
            let rows = try Row.fetchCursor(db, sql: """
                SELECT assetID, l, a, b, ratio FROM assetColor WHERE assetID IN (\(Self.placeholders(ids.count)))
                ORDER BY assetID, rank
                """, arguments: StatementArguments(ids))
            while let row = try rows.next() {
                let id: AssetID = row["assetID"]
                result[id, default: []].append(
                    DominantColor(color: LabColor(l: row["l"], a: row["a"], b: row["b"]), ratio: row["ratio"]))
            }
            return result
        }
    }

    /// Tag names of many items in one read.
    public func tagNames(for ids: [AssetID]) async throws -> [AssetID: [String]] {
        guard !ids.isEmpty else { return [:] }
        return try await writer.read { db in
            var result: [AssetID: [String]] = [:]
            let rows = try Row.fetchCursor(db, sql: """
                SELECT assetTag.assetID AS assetID, tag.name AS name FROM assetTag JOIN tag ON tag.id = assetTag.tagID
                WHERE assetTag.assetID IN (\(Self.placeholders(ids.count))) ORDER BY tag.name COLLATE NOCASE
                """, arguments: StatementArguments(ids))
            while let row = try rows.next() {
                result[row["assetID"], default: []].append(row["name"])
            }
            return result
        }
    }

    /// Adds “landscape”, “portrait” or “square” to each item; returns how many were tagged
    /// (items of unknown size are skipped).
    @discardableResult
    public func tagByOrientation(_ assets: [Asset]) async throws -> Int {
        var groups: [Orientation: [AssetID]] = [:]
        for asset in assets {
            guard let id = asset.id, let orientation = Orientation(width: asset.width, height: asset.height) else { continue }
            groups[orientation, default: []].append(id)
        }
        try await recordingChanges(.edit) {
            for (orientation, ids) in groups {
                try await modifyTags(adding: [orientation.tagName], removing: [], for: ids)
            }
        }
        return groups.values.reduce(0) { $0 + $1.count }
    }

    /// Applies tags and rating to every item in `ids`.
    public func apply(_ edit: BatchTagEdit, to ids: [AssetID]) async throws {
        guard !ids.isEmpty, !edit.isEmpty else { return }
        try await recordingChanges(.edit) {
            if edit.replacesTags {
                try await setTags(edit.tags, for: ids)
            } else if !edit.tags.isEmpty || !edit.removedTags.isEmpty {
                try await modifyTags(adding: edit.tags, removing: edit.removedTags, for: ids)
            }
            if let rating = edit.rating {
                try await update(ids, with: AssetChange(rating: min(max(rating, 0), 5)))
            }
        }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }
}
