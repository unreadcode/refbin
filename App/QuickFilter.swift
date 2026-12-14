import Foundation
import RefbinCore

/// State of the filter bar. Turned into `FilterCondition`s for the query and for
/// "Save as Smart Folder", so both always mean exactly the same thing.
struct QuickFilter: Equatable {
    enum Presence: String, CaseIterable {
        case any, present, missing
    }

    enum RatingFilter: Equatable {
        case any
        case unrated
        case atLeast(Int)
    }

    var color: LabColor?
    var colorTolerance = FilterCondition.defaultColorTolerance
    var rating: RatingFilter = .any
    var tagIDs: Set<TagID> = []
    var matchAllTags = false
    var tagGroupIDs: Set<Int64> = []
    var formats: Set<String> = []
    var note: Presence = .any
    var source: Presence = .any
    var sourceContains = ""

    var isActive: Bool { !conditions.isEmpty }

    var conditions: [FilterCondition] {
        var result: [FilterCondition] = []
        if let color {
            result.append(.color(color, tolerance: colorTolerance))
        }
        switch rating {
        case .any: break
        case .unrated: result.append(FilterCondition(field: .rating, op: .equals, number: 0))
        case let .atLeast(stars): result.append(FilterCondition(field: .rating, op: .atLeast, number: Double(stars)))
        }
        if !tagIDs.isEmpty {
            result.append(FilterCondition(field: .tags, op: matchAllTags ? .includesAll : .includesAny, ids: tagIDs.sorted()))
        }
        if !tagGroupIDs.isEmpty {
            result.append(FilterCondition(field: .tagGroup, op: .includesAny, ids: tagGroupIDs.sorted()))
        }
        if !formats.isEmpty {
            result.append(FilterCondition(field: .format, op: .includesAny, strings: formats.sorted()))
        }
        if let presence = Self.presenceOperator(note) {
            result.append(FilterCondition(field: .note, op: presence))
        }
        if let presence = Self.presenceOperator(source) {
            result.append(FilterCondition(field: .sourceURL, op: presence))
        }
        let trimmed = sourceContains.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            result.append(FilterCondition(field: .sourceURL, op: .contains, text: trimmed))
        }
        return result
    }

    var assetFilter: AssetFilter { AssetFilter(match: .all, conditions: conditions) }

    private static func presenceOperator(_ presence: Presence) -> FilterCondition.Operator? {
        switch presence {
        case .any: nil
        case .present: .isNotEmpty
        case .missing: .isEmpty
        }
    }
}

/// What the gallery is ranked against when "find similar" is active.
struct SimilarityTarget: Equatable {
    /// File name of the reference image, shown in the filter bar.
    var label: String
    var similarity: AssetQuery.Similarity
}
