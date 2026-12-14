import Foundation

/// The parts of a GitHub Release (REST API, `GET /repos/{owner}/{repo}/releases/latest`) that
/// the updater uses.
public struct GitHubRelease: Decodable, Equatable, Sendable {
    public struct Asset: Decodable, Equatable, Sendable {
        public let name: String
        public let downloadURL: URL
        /// Bytes.
        public let size: Int64
        public let contentType: String?

        public init(name: String, downloadURL: URL, size: Int64, contentType: String? = nil) {
            self.name = name
            self.downloadURL = downloadURL
            self.size = size
            self.contentType = contentType
        }

        enum CodingKeys: String, CodingKey {
            case name
            case downloadURL = "browser_download_url"
            case size
            case contentType = "content_type"
        }
    }

    public let tagName: String
    public let name: String?
    /// Markdown release notes (taken from CHANGELOG.md by the release workflow).
    public let body: String?
    public let pageURL: URL
    public let isDraft: Bool
    public let isPrerelease: Bool
    public let publishedAt: Date?
    public let assets: [Asset]

    public init(
        tagName: String, name: String? = nil, body: String? = nil, pageURL: URL,
        isDraft: Bool = false, isPrerelease: Bool = false, publishedAt: Date? = nil, assets: [Asset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.pageURL = pageURL
        self.isDraft = isDraft
        self.isPrerelease = isPrerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case pageURL = "html_url"
        case isDraft = "draft"
        case isPrerelease = "prerelease"
        case publishedAt = "published_at"
        case assets
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        pageURL = try container.decode(URL.self, forKey: .pageURL)
        isDraft = try container.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false
        isPrerelease = try container.decodeIfPresent(Bool.self, forKey: .isPrerelease) ?? false
        publishedAt = try container.decodeIfPresent(Date.self, forKey: .publishedAt)
        assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }

    /// Decodes the JSON of one release.
    public static func decode(_ data: Data) throws -> GitHubRelease {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubRelease.self, from: data)
    }

    /// The version in the tag ("v1.2.0" → 1.2.0), or nil when the tag is not a version.
    public var version: SemanticVersion? { SemanticVersion(tagName) }

    /// The installer disk image: "Refbin-<version>-<architecture>.dmg" first, then any other DMG.
    public func diskImage(architecture: String = "arm64") -> Asset? {
        let dmgs = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        return dmgs.first { $0.name.lowercased().hasSuffix("-\(architecture.lowercased()).dmg") } ?? dmgs.first
    }

    /// The checksum file published next to `asset` ("<name>.sha256"), if any.
    public func checksumAsset(for asset: Asset) -> Asset? {
        assets.first { $0.name == asset.name + ".sha256" }
            ?? assets.first { $0.name.lowercased() == asset.name.lowercased() + ".sha256" }
    }
}
