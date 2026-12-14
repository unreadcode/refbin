import Accelerate
import Foundation
import GRDB

/// "Find similar images": ranks assets by feature print distance.
enum SimilaritySearch {
    /// Default number of results.
    static let defaultLimit = 200
    /// Distances above this are unrelated images (normalised vectors; see `FeatureVector`).
    static let maximumDistance: Float = 1.0

    static func vector(for similarity: AssetQuery.Similarity, _ db: Database) throws -> FeatureVector? {
        switch similarity {
        case let .vector(vector):
            return vector
        case let .asset(id):
            guard let row = try Row.fetchOne(db, sql: "SELECT revision, data FROM assetFeaturePrint WHERE assetID = ?", arguments: [id])
            else { return nil }
            return FeatureVector(revision: row["revision"], data: row["data"])
        }
    }

    /// Streams candidate rows and keeps only (distance, asset) pairs, never all vectors at once.
    static func rank(_ db: Database, similarity: AssetQuery.Similarity, whereSQL: String, arguments: StatementArguments, limit: Int) throws -> [Asset] {
        guard let target = try vector(for: similarity, db) else { return [] }
        let sql = """
            SELECT asset.*, assetFeaturePrint.data AS _printData
            FROM asset JOIN assetFeaturePrint ON assetFeaturePrint.assetID = asset.id
            \(whereSQL.isEmpty ? " WHERE " : whereSQL + " AND ") assetFeaturePrint.revision = \(target.revision)
            """
        var ranked: [(distance: Float, asset: Asset)] = []
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        while let row = try rows.next() {
            guard let vector = FeatureVector(revision: target.revision, data: row["_printData"]) else { continue }
            let distance = vector.distance(to: target)
            guard distance <= maximumDistance else { continue }
            ranked.append((distance, try Asset(row: row)))
        }
        ranked.sort { $0.distance != $1.distance ? $0.distance < $1.distance : ($0.asset.id ?? 0) < ($1.asset.id ?? 0) }
        return ranked.prefix(max(0, limit)).map(\.asset)
    }
}

/// A set of assets that are the same file (identical SHA-256) or look alike (feature prints).
public struct DuplicateGroup: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case identical
        case similar

        public var localizedName: String {
            switch self {
            case .identical: String(localized: "Identical Files", bundle: .module)
            case .similar: String(localized: "Visually Similar", bundle: .module)
            }
        }
    }

    public var id: String
    public var kind: Kind
    /// Largest / highest resolution first: the natural one to keep.
    public var assets: [Asset]

    /// Bytes that removing all but the first asset would free.
    public var reclaimableBytes: Int64 {
        assets.dropFirst().reduce(0) { $0 + $1.fileSize }
    }
}

enum DuplicateFinder {
    /// Near-duplicate cut-off. Measured on real wallpapers (revision 2, 768-d):
    /// downscale + JPEG q0.5 ≤ 0.54, 90 % crop ≤ 0.28, +25 % brightness ≤ 0.23,
    /// while different images were ≥ 0.63 (median 0.99).
    static let similarDistance: Float = 0.55

    static func identicalGroups(_ db: Database) throws -> [DuplicateGroup] {
        let assets = try Asset.fetchAll(db, sql: """
            SELECT * FROM asset
            WHERE deletedAt IS NULL AND sha256 IN (
                SELECT sha256 FROM asset
                WHERE deletedAt IS NULL AND sha256 IS NOT NULL
                GROUP BY sha256 HAVING COUNT(*) > 1)
            ORDER BY sha256, importedAt ASC, id ASC
            """)
        let grouped = Dictionary(grouping: assets, by: { $0.sha256 ?? "" })
        return grouped
            .map { DuplicateGroup(id: "sha:" + $0.key, kind: .identical, assets: $0.value.sorted(by: keepFirst)) }
            .sorted { $0.reclaimableBytes != $1.reclaimableBytes ? $0.reclaimableBytes > $1.reclaimableBytes : $0.id < $1.id }
    }

    /// Visual near-duplicates via feature print distances.
    ///
    /// Vectors are unit length, so ‖x−y‖² = 2 − 2·x·y and all pairwise distances come from one
    /// matrix product, computed in row blocks with Accelerate to bound memory.
    static func similarGroups(_ db: Database, threshold: Float = similarDistance) throws -> [DuplicateGroup] {
        guard let revision = try Int.fetchOne(db, sql: """
            SELECT revision FROM assetFeaturePrint GROUP BY revision ORDER BY COUNT(*) DESC LIMIT 1
            """) else { return [] }

        var ids: [AssetID] = []
        var matrix: [Float] = []
        var dimension = 0
        let rows = try Row.fetchCursor(db, sql: """
            SELECT assetFeaturePrint.assetID, assetFeaturePrint.data FROM assetFeaturePrint
            JOIN asset ON asset.id = assetFeaturePrint.assetID
            WHERE asset.deletedAt IS NULL AND assetFeaturePrint.revision = ?
            ORDER BY assetFeaturePrint.assetID
            """, arguments: [revision])
        while let row = try rows.next() {
            guard let vector = FeatureVector(revision: revision, data: row["data"]) else { continue }
            if dimension == 0 { dimension = vector.values.count }
            guard vector.values.count == dimension else { continue }
            ids.append(row["assetID"])
            matrix.append(contentsOf: vector.values)
        }
        let pairs = closePairs(matrix: matrix, count: ids.count, dimension: dimension, threshold: threshold)
        guard !pairs.isEmpty else { return [] }

        var unionFind = UnionFind(count: ids.count)
        for (i, j) in pairs { unionFind.union(i, j) }
        var members: [Int: [AssetID]] = [:]
        for index in ids.indices where unionFind.hasPartner(index) {
            members[unionFind.find(index), default: []].append(ids[index])
        }

        let assetsByID = Dictionary(
            uniqueKeysWithValues: try Asset.fetchAll(db, keys: members.values.flatMap { $0 }).compactMap { a in a.id.map { ($0, a) } })
        return members.values
            .compactMap { group -> DuplicateGroup? in
                let assets = group.compactMap { assetsByID[$0] }.sorted(by: keepFirst)
                guard assets.count > 1, let first = assets.first?.id else { return nil }
                return DuplicateGroup(id: "vis:\(first)", kind: .similar, assets: assets)
            }
            .sorted { $0.assets.count != $1.assets.count ? $0.assets.count > $1.assets.count : $0.id < $1.id }
    }

    /// Highest resolution, then largest file, then oldest import first.
    static func keepFirst(_ a: Asset, _ b: Asset) -> Bool {
        let pa = (a.width ?? 0) * (a.height ?? 0), pb = (b.width ?? 0) * (b.height ?? 0)
        if pa != pb { return pa > pb }
        if a.fileSize != b.fileSize { return a.fileSize > b.fileSize }
        return a.importedAt < b.importedAt
    }

    /// Index pairs (i < j) with distance ≤ threshold.
    static func closePairs(matrix: [Float], count n: Int, dimension d: Int, threshold: Float) -> [(Int, Int)] {
        guard n > 1, d > 0 else { return [] }
        // dot ≥ 1 − t²/2  ⇔  distance ≤ t
        let minimumDot = 1 - threshold * threshold / 2
        var transposed = [Float](repeating: 0, count: n * d)
        vDSP_mtrans(matrix, 1, &transposed, 1, vDSP_Length(d), vDSP_Length(n))

        let blockRows = 256
        var pairs: [(Int, Int)] = []
        var products = [Float](repeating: 0, count: min(blockRows, n) * n)
        var start = 0
        while start < n {
            let rowsInBlock = min(blockRows, n - start)
            matrix.withUnsafeBufferPointer { m in
                vDSP_mmul(m.baseAddress! + start * d, 1, transposed, 1, &products, 1,
                          vDSP_Length(rowsInBlock), vDSP_Length(n), vDSP_Length(d))
            }
            products.withUnsafeBufferPointer { p in
                for r in 0..<rowsInBlock {
                    let i = start + r
                    guard i + 1 < n else { continue }
                    let base = r * n
                    // Almost every row has no near-duplicate: a vectorised max skips the scan.
                    var rowMax: Float = 0
                    vDSP_maxv(p.baseAddress! + base + i + 1, 1, &rowMax, vDSP_Length(n - i - 1))
                    guard rowMax >= minimumDot else { continue }
                    for j in (i + 1)..<n where p[base + j] >= minimumDot {
                        pairs.append((i, j))
                    }
                }
            }
            start += rowsInBlock
        }
        return pairs
    }

    struct UnionFind {
        private var parent: [Int]
        private var linked: [Bool]

        init(count: Int) {
            parent = Array(0..<count)
            linked = Array(repeating: false, count: count)
        }

        mutating func find(_ x: Int) -> Int {
            var root = x
            while parent[root] != root { root = parent[root] }
            var node = x
            while parent[node] != root { let next = parent[node]; parent[node] = root; node = next }
            return root
        }

        mutating func union(_ a: Int, _ b: Int) {
            linked[a] = true
            linked[b] = true
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }

        func hasPartner(_ x: Int) -> Bool { linked[x] }
    }
}
