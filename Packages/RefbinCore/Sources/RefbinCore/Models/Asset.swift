import Foundation
import GRDB

public typealias AssetID = Int64
public typealias FolderID = Int64
public typealias TagID = Int64

/// Progress of background indexing for an asset.
public enum MetadataState: Int, Codable, Sendable {
    /// Discovered by the scanner; size/mtime known, dimensions/hash pending.
    case pending = 0
    /// Dimensions, SHA-256 and grid thumbnail ready.
    case ready = 1
    /// File could not be read or decoded.
    case failed = 2
}

/// A single file in a library. Paths are stored relative to the library root so that
/// a mounted folder can move (bookmark re-resolution) without rewriting every row.
public struct Asset: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "asset"

    public var id: AssetID?
    /// Path relative to the library root, using `/` separators, no leading slash.
    public var relativePath: String
    public var fileName: String
    /// Lowercased extension without the dot.
    public var fileExtension: String
    public var kind: AssetKind
    public var folderID: FolderID?
    public var fileSize: Int64
    public var width: Int?
    public var height: Int?
    public var sha256: String?
    /// Inode number, used to recognise the file after it is renamed or moved.
    public var fileIdentifier: Int64?
    public var fileCreatedAt: Date?
    public var fileModifiedAt: Date
    public var importedAt: Date
    /// 0 = unrated, 1–5 stars.
    public var rating: Int
    public var note: String
    public var sourceURL: String?
    /// Soft delete (Refbin trash). The file itself is untouched until the trash is emptied.
    public var deletedAt: Date?
    public var metadataState: MetadataState
    /// OCR, feature print and dominant colours (Phase 3).
    public var analysisState: AnalysisState

    public init(
        id: AssetID? = nil,
        relativePath: String,
        fileName: String,
        fileExtension: String,
        kind: AssetKind,
        folderID: FolderID?,
        fileSize: Int64,
        width: Int? = nil,
        height: Int? = nil,
        sha256: String? = nil,
        fileIdentifier: Int64? = nil,
        fileCreatedAt: Date? = nil,
        fileModifiedAt: Date,
        importedAt: Date = Date(),
        rating: Int = 0,
        note: String = "",
        sourceURL: String? = nil,
        deletedAt: Date? = nil,
        metadataState: MetadataState = .pending,
        analysisState: AnalysisState = .pending
    ) {
        self.id = id
        self.relativePath = relativePath
        self.fileName = fileName
        self.fileExtension = fileExtension
        self.kind = kind
        self.folderID = folderID
        self.fileSize = fileSize
        self.width = width
        self.height = height
        self.sha256 = sha256
        self.fileIdentifier = fileIdentifier
        self.fileCreatedAt = fileCreatedAt
        self.fileModifiedAt = fileModifiedAt
        self.importedAt = importedAt
        self.rating = rating
        self.note = note
        self.sourceURL = sourceURL
        self.deletedAt = deletedAt
        self.metadataState = metadataState
        self.analysisState = analysisState
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isTrashed: Bool { deletedAt != nil }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    public var format: SupportedFormat? { SupportedFormat.forExtension(fileExtension) }

    /// Cache key component that changes whenever the file content changes.
    public var contentVersion: String {
        sha256 ?? "\(fileSize)-\(Int64(fileModifiedAt.timeIntervalSince1970 * 1000))"
    }

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let relativePath = Column(CodingKeys.relativePath)
        public static let fileName = Column(CodingKeys.fileName)
        public static let folderID = Column(CodingKeys.folderID)
        public static let deletedAt = Column(CodingKeys.deletedAt)
        public static let metadataState = Column(CodingKeys.metadataState)
        public static let importedAt = Column(CodingKeys.importedAt)
        public static let rating = Column(CodingKeys.rating)
        public static let sha256 = Column(CodingKeys.sha256)
        public static let analysisState = Column(CodingKeys.analysisState)
    }
}
