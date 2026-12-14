import Foundation
import GRDB

/// FTS5 full-text index over file name, note, source URL, tags and OCR text.
///
/// Uses the `trigram` tokenizer so CJK text (which has no word separators) is searchable.
/// Trigram matching needs at least 3 characters per term; shorter terms fall back to `LIKE`.
/// The index is kept in sync by SQLite triggers, so no Swift code path can forget to update it.
enum SearchIndex {
    static let table = "assetSearch"

    /// Minimum term length (in Unicode scalars) the trigram index can match.
    static let minimumTrigramLength = 3

    private static let columns = ["fileName", "note", "sourceURL", "tags", "ocrText"]

    /// `INSERT` of the index row(s) for assets matching `whereClause` (aliased `a`).
    private static func refreshSQL(where whereClause: String) -> String {
        """
        DELETE FROM \(table) WHERE rowid IN (SELECT a.id FROM asset a WHERE \(whereClause));
        INSERT INTO \(table)(rowid, fileName, note, sourceURL, tags, ocrText)
        SELECT a.id,
               a.fileName,
               a.note,
               COALESCE(a.sourceURL, ''),
               COALESCE((SELECT group_concat(t.name, ' ')
                         FROM assetTag at JOIN tag t ON t.id = at.tagID
                         WHERE at.assetID = a.id), ''),
               COALESCE((SELECT o.text FROM assetOCR o WHERE o.assetID = a.id), '')
        FROM asset a WHERE \(whereClause);
        """
    }

    static func createSchema(_ db: Database) throws {
        try db.execute(sql: """
            CREATE VIRTUAL TABLE \(table) USING fts5(
                fileName, note, sourceURL, tags, ocrText,
                tokenize = 'trigram'
            )
            """)

        try db.execute(sql: """
            CREATE TRIGGER asset_search_ai AFTER INSERT ON asset BEGIN
            \(refreshSQL(where: "a.id = NEW.id"))
            END;

            CREATE TRIGGER asset_search_au AFTER UPDATE OF fileName, note, sourceURL ON asset BEGIN
            \(refreshSQL(where: "a.id = NEW.id"))
            END;

            CREATE TRIGGER asset_search_ad AFTER DELETE ON asset BEGIN
                DELETE FROM \(table) WHERE rowid = OLD.id;
            END;

            CREATE TRIGGER asset_search_tag_ai AFTER INSERT ON assetTag BEGIN
            \(refreshSQL(where: "a.id = NEW.assetID"))
            END;

            CREATE TRIGGER asset_search_tag_ad AFTER DELETE ON assetTag BEGIN
            \(refreshSQL(where: "a.id = OLD.assetID"))
            END;

            CREATE TRIGGER asset_search_tag_rename AFTER UPDATE OF name ON tag BEGIN
            \(refreshSQL(where: "a.id IN (SELECT assetID FROM assetTag WHERE tagID = NEW.id)"))
            END;

            CREATE TRIGGER asset_search_ocr_ai AFTER INSERT ON assetOCR BEGIN
            \(refreshSQL(where: "a.id = NEW.assetID"))
            END;

            CREATE TRIGGER asset_search_ocr_au AFTER UPDATE ON assetOCR BEGIN
            \(refreshSQL(where: "a.id = NEW.assetID"))
            END;

            CREATE TRIGGER asset_search_ocr_ad AFTER DELETE ON assetOCR BEGIN
            \(refreshSQL(where: "a.id = OLD.assetID"))
            END;
            """)
    }

    /// Builds a SQL predicate on `asset.id` matching every whitespace-separated term of `text`.
    /// Returns `nil` when `text` has no terms.
    static func predicate(for text: String) -> (sql: String, arguments: StatementArguments)? {
        let terms = text
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }

        var clauses: [String] = []
        var arguments = StatementArguments()

        let longTerms = terms.filter { $0.unicodeScalars.count >= minimumTrigramLength }
        let shortTerms = terms.filter { $0.unicodeScalars.count < minimumTrigramLength }

        if !longTerms.isEmpty {
            // Each term as a quoted FTS5 string: a substring match under trigram, AND-ed together.
            let match = longTerms
                .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: " AND ")
            clauses.append("asset.id IN (SELECT rowid FROM \(table) WHERE \(table) MATCH ?)")
            _ = arguments.append(contentsOf: [match])
        }

        for term in shortTerms {
            let pattern = "%" + escapeLike(term) + "%"
            let ors = columns.map { "\($0) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            clauses.append("asset.id IN (SELECT rowid FROM \(table) WHERE \(ors))")
            _ = arguments.append(contentsOf: StatementArguments(Array(repeating: pattern, count: columns.count)))
        }

        return (clauses.joined(separator: " AND "), arguments)
    }

    static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
