import Foundation
import GRDB

/// A combinable set of conditions on assets. Powers the quick filter bar and smart folders,
/// and is `Codable` so smart folder rules are stored as JSON.
public struct AssetFilter: Codable, Sendable, Hashable {
    public enum Match: String, Codable, Sendable, Hashable, CaseIterable {
        case all
        case any
    }

    public var match: Match
    public var conditions: [FilterCondition]

    public init(match: Match = .all, conditions: [FilterCondition] = []) {
        self.match = match
        self.conditions = conditions
    }

    public var isEmpty: Bool { conditions.isEmpty }
}

/// One condition. A flat value type (rather than an enum with payloads) so the smart folder
/// editor can switch a row's field and operator without losing what was typed.
public struct FilterCondition: Codable, Sendable, Hashable, Identifiable {
    public enum Field: String, Codable, Sendable, Hashable, CaseIterable {
        case anyText, name, note, sourceURL, ocrText
        case rating, tags, tagGroup, format, folder
        case fileSize, width, height, orientation, importedDate, color

        public var localizedName: String {
            switch self {
            case .anyText: String(localized: "Any Text", bundle: .module)
            case .name: String(localized: "Name", bundle: .module)
            case .note: String(localized: "Notes", bundle: .module)
            case .sourceURL: String(localized: "Source URL", bundle: .module)
            case .ocrText: String(localized: "Text in Image", bundle: .module)
            case .rating: String(localized: "Rating", bundle: .module)
            case .tags: String(localized: "Tags", bundle: .module)
            case .tagGroup: String(localized: "Tag Group", bundle: .module)
            case .format: String(localized: "Format", bundle: .module)
            case .folder: String(localized: "Folder", bundle: .module)
            case .fileSize: String(localized: "File Size (MB)", bundle: .module)
            case .width: String(localized: "Width (px)", bundle: .module)
            case .height: String(localized: "Height (px)", bundle: .module)
            case .orientation: String(localized: "Orientation", bundle: .module)
            case .importedDate: String(localized: "Date Added", bundle: .module)
            case .color: String(localized: "Color", bundle: .module)
            }
        }

        /// Operators that make sense for this field; the first is the default.
        public var operators: [Operator] {
            switch self {
            case .anyText: [.contains, .notContains]
            case .name, .note, .sourceURL, .ocrText: [.contains, .notContains, .isEmpty, .isNotEmpty]
            case .rating, .fileSize, .width, .height: [.atLeast, .atMost, .equals]
            case .tags: [.includesAny, .includesAll, .excludes, .isEmpty, .isNotEmpty]
            case .tagGroup, .folder: [.includesAny, .excludes]
            case .format: [.includesAny, .excludes]
            case .orientation: [.equals]
            case .importedDate: [.withinLastDays, .olderThanDays]
            case .color: [.near]
            }
        }
    }

    public enum Operator: String, Codable, Sendable, Hashable, CaseIterable {
        case contains, notContains, isEmpty, isNotEmpty
        case equals, atLeast, atMost
        case includesAny, includesAll, excludes
        case withinLastDays, olderThanDays
        case near

        public var localizedName: String {
            switch self {
            case .contains: String(localized: "contains", bundle: .module)
            case .notContains: String(localized: "does not contain", bundle: .module)
            case .isEmpty: String(localized: "is empty", bundle: .module)
            case .isNotEmpty: String(localized: "is not empty", bundle: .module)
            case .equals: String(localized: "is", bundle: .module)
            case .atLeast: String(localized: "is at least", bundle: .module)
            case .atMost: String(localized: "is at most", bundle: .module)
            case .includesAny: String(localized: "includes any of", bundle: .module)
            case .includesAll: String(localized: "includes all of", bundle: .module)
            case .excludes: String(localized: "excludes", bundle: .module)
            case .withinLastDays: String(localized: "within the last (days)", bundle: .module)
            case .olderThanDays: String(localized: "more than (days) ago", bundle: .module)
            case .near: String(localized: "is close to", bundle: .module)
            }
        }

        /// Whether the operator uses a value at all.
        public var takesValue: Bool { self != .isEmpty && self != .isNotEmpty }
    }

    public enum Orientation: String, Codable, Sendable, Hashable, CaseIterable {
        case landscape, portrait, square

        public var localizedName: String {
            switch self {
            case .landscape: String(localized: "Landscape", bundle: .module)
            case .portrait: String(localized: "Portrait", bundle: .module)
            case .square: String(localized: "Square", bundle: .module)
            }
        }
    }

    public var id: UUID
    public var field: Field
    public var op: Operator
    /// Text fields, orientation raw value, or colour hex (`#RRGGBB`).
    public var text: String
    /// Rating, size in MB, pixels, days, or colour tolerance (ΔE₀₀).
    public var number: Double
    /// Tag, tag group or folder IDs.
    public var ids: [Int64]
    /// Lowercased file extensions.
    public var strings: [String]

    public init(
        id: UUID = UUID(),
        field: Field,
        op: Operator? = nil,
        text: String = "",
        number: Double = 0,
        ids: [Int64] = [],
        strings: [String] = []
    ) {
        self.id = id
        self.field = field
        self.op = op ?? field.operators[0]
        self.text = text
        self.number = number
        self.ids = ids
        self.strings = strings
    }

    /// Default ΔE₀₀ tolerance for "same colour" searches.
    public static let defaultColorTolerance = 15.0

    public static func color(_ color: LabColor, tolerance: Double = defaultColorTolerance) -> FilterCondition {
        FilterCondition(field: .color, op: .near, text: color.hex, number: tolerance)
    }
}

// MARK: - SQL compilation

/// Turns filters into SQL on `asset` (aliased as the table name).
enum FilterCompiler {
    /// Minimum share of the image a dominant colour must cover to count for colour search.
    static let colorMinimumRatio = 0.05

    static func clause(for filter: AssetFilter, _ db: Database, now: Date = Date()) throws -> (sql: String, arguments: StatementArguments)? {
        var parts: [String] = []
        var arguments = StatementArguments()
        for condition in filter.conditions {
            guard let compiled = try clause(for: condition, db, now: now) else { continue }
            parts.append("(" + compiled.sql + ")")
            _ = arguments.append(contentsOf: compiled.arguments)
        }
        guard !parts.isEmpty else { return nil }
        return (parts.joined(separator: filter.match == .all ? " AND " : " OR "), arguments)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func clause(for c: FilterCondition, _ db: Database, now: Date) throws -> (sql: String, arguments: StatementArguments)? {
        func json<T: Encodable>(_ values: T) -> String {
            (try? String(decoding: JSONEncoder().encode(values), as: UTF8.self)) ?? "[]"
        }

        switch c.field {
        case .anyText:
            guard let search = SearchIndex.predicate(for: c.text) else { return nil }
            return c.op == .notContains ? ("NOT (" + search.sql + ")", search.arguments) : search

        case .name, .note, .sourceURL, .ocrText:
            let column: String = switch c.field {
            case .name: "asset.fileName"
            case .note: "asset.note"
            case .sourceURL: "COALESCE(asset.sourceURL, '')"
            default: "COALESCE((SELECT text FROM assetOCR WHERE assetOCR.assetID = asset.id), '')"
            }
            switch c.op {
            case .isEmpty: return ("TRIM(\(column)) = ''", [])
            case .isNotEmpty: return ("TRIM(\(column)) <> ''", [])
            case .contains, .notContains:
                let term = c.text.trimmingCharacters(in: .whitespaces)
                guard !term.isEmpty else { return nil }
                let pattern = "%" + SearchIndex.escapeLike(term) + "%"
                let not = c.op == .notContains ? "NOT " : ""
                return ("\(column) \(not)LIKE ? ESCAPE '\\'", [pattern])
            default: return nil
            }

        case .rating, .width, .height, .fileSize:
            let column: String = switch c.field {
            case .rating: "asset.rating"
            case .width: "COALESCE(asset.width, 0)"
            case .height: "COALESCE(asset.height, 0)"
            default: "asset.fileSize"
            }
            let value: DatabaseValueConvertible = c.field == .fileSize
                ? Int64((c.number * 1_048_576).rounded()) : Int64(c.number.rounded())
            let comparator: String = switch c.op {
            case .atLeast: ">="
            case .atMost: "<="
            default: "="
            }
            return ("\(column) \(comparator) ?", [value])

        case .tags:
            switch c.op {
            case .isEmpty: return ("NOT EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id)", [])
            case .isNotEmpty: return ("EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id)", [])
            default: break
            }
            guard !c.ids.isEmpty else { return nil }
            let set = "(SELECT value FROM json_each(?))"
            switch c.op {
            case .includesAll:
                return ("""
                    (SELECT COUNT(DISTINCT tagID) FROM assetTag
                     WHERE assetTag.assetID = asset.id AND tagID IN \(set)) = ?
                    """, [json(c.ids), Set(c.ids).count])
            case .excludes:
                return ("NOT EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id AND tagID IN \(set))", [json(c.ids)])
            default:
                return ("EXISTS (SELECT 1 FROM assetTag WHERE assetTag.assetID = asset.id AND tagID IN \(set))", [json(c.ids)])
            }

        case .tagGroup:
            guard !c.ids.isEmpty else { return nil }
            let exists = """
                EXISTS (SELECT 1 FROM assetTag JOIN tag ON tag.id = assetTag.tagID
                        WHERE assetTag.assetID = asset.id AND tag.groupID IN (SELECT value FROM json_each(?)))
                """
            return (c.op == .excludes ? "NOT " + exists : exists, [json(c.ids)])

        case .format:
            let formats = c.strings.map { $0.lowercased() }.filter { !$0.isEmpty }
            guard !formats.isEmpty else { return nil }
            let not = c.op == .excludes ? "NOT " : ""
            return ("asset.fileExtension \(not)IN (SELECT value FROM json_each(?))", [json(formats)])

        case .folder:
            guard !c.ids.isEmpty else { return nil }
            let inTree = """
                asset.folderID IN (
                    WITH RECURSIVE sub(id) AS (
                        SELECT value FROM json_each(?) UNION
                        SELECT folder.id FROM folder JOIN sub ON folder.parentID = sub.id
                    ) SELECT id FROM sub)
                """
            return (c.op == .excludes ? "asset.folderID IS NULL OR NOT " + inTree : inTree, [json(c.ids)])

        case .orientation:
            let orientation = FilterCondition.Orientation(rawValue: c.text) ?? .landscape
            let sql: String = switch orientation {
            case .landscape: "asset.width > asset.height"
            case .portrait: "asset.width < asset.height"
            case .square: "asset.width = asset.height AND asset.width > 0"
            }
            return (sql, [])

        case .importedDate:
            let cutoff = now.addingTimeInterval(-max(c.number, 0) * 86_400)
            return (c.op == .olderThanDays ? "asset.importedAt < ?" : "asset.importedAt >= ?", [cutoff])

        case .color:
            guard let color = LabColor(hex: c.text) else { return nil }
            let tolerance = c.number > 0 ? c.number : FilterCondition.defaultColorTolerance
            let ids = try ColorSearch.matchingAssetIDs(db, near: color, tolerance: tolerance, minimumRatio: colorMinimumRatio)
            return ("asset.id IN (SELECT value FROM json_each(?))", [json(ids.sorted())])
        }
    }
}

/// Two-stage colour search: bucket pre-filter in SQL, exact ΔE₀₀ in memory.
enum ColorSearch {
    static func matchingAssetIDs(_ db: Database, near color: LabColor, tolerance: Double, minimumRatio: Double) throws -> Set<AssetID> {
        let buckets = ColorBucket.candidates(near: color, radius: ColorBucket.prefilterRadius(forTolerance: tolerance))
        guard !buckets.isEmpty else { return [] }
        // Bucket ids are integers we generated, so inlining them is safe.
        let rows = try Row.fetchCursor(db, sql: """
            SELECT assetID, l, a, b FROM assetColor
            WHERE ratio >= ? AND bucket IN (\(buckets.map(String.init).joined(separator: ",")))
            """, arguments: [minimumRatio])
        var result = Set<AssetID>()
        while let row = try rows.next() {
            let id: AssetID = row["assetID"]
            if result.contains(id) { continue }
            let candidate = LabColor(l: row["l"], a: row["a"], b: row["b"])
            if candidate.deltaE2000(to: color) <= tolerance { result.insert(id) }
        }
        return result
    }
}
