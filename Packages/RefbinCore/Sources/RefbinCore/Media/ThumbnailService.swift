import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Thumbnail edge lengths, in pixels. Requests snap up to one of these so the
/// disk cache holds at most three variants per asset.
public enum ThumbnailSize: Int, Sendable, CaseIterable, Comparable {
    case small = 256
    case medium = 512
    case large = 1024

    /// Smallest bucket at least `pixels` long.
    public static func fitting(pixels: CGFloat) -> ThumbnailSize {
        allCases.first { CGFloat($0.rawValue) >= pixels } ?? .large
    }

    public static func < (lhs: ThumbnailSize, rhs: ThumbnailSize) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Thread-safe in-memory LRU-ish cache (NSCache) for decoded thumbnails.
final class ThumbnailMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CGImage>()

    init(costLimitBytes: Int) {
        cache.totalCostLimit = costLimitBytes
    }

    func image(forKey key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: CGImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    func remove(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }
}

/// Produces grid thumbnails without ever decoding a full-resolution original on the UI path.
///
/// Lookup order: memory (`NSCache`) → disk cache → generate. Generation uses
/// `CGImageSourceCreateThumbnailAtIndex` for raster formats and `QLThumbnailGenerator`
/// for everything else. Cancelling the calling task (e.g. a cell scrolled off screen)
/// abandons queued work and cancels in-flight QuickLook requests.
public final class ThumbnailService: Sendable {
    public let rootURL: URL
    private let cacheDirectory: URL
    private let memory: ThumbnailMemoryCache
    private let limiter: AsyncLimiter
    /// Indexing's pre-rendering has its own slots, so on-screen cells never queue behind it.
    private let backgroundLimiter: AsyncLimiter
    private let budget: ThumbnailDiskBudget

    public init(rootURL: URL, cacheDirectory: URL, memoryCostLimit: Int = 48 << 20, maxConcurrentDecodes: Int = 4) {
        self.rootURL = rootURL
        self.cacheDirectory = cacheDirectory
        self.memory = ThumbnailMemoryCache(costLimitBytes: memoryCostLimit)
        self.limiter = AsyncLimiter(limit: maxConcurrentDecodes)
        self.backgroundLimiter = AsyncLimiter(limit: LibraryIndexer.metadataConcurrency)
        self.budget = ThumbnailDiskBudget(directory: cacheDirectory)
    }

    // MARK: - Disk cache size

    /// Caps the disk cache (`nil`: no limit); least recently shown thumbnails go first.
    public func setDiskCacheLimit(_ bytes: Int64?) {
        budget.setLimit(bytes)
    }

    public var diskCacheLimit: Int64? { budget.currentLimit }

    /// Bytes the disk cache takes up.
    public func diskCacheUsage() async -> Int64 {
        await budget.currentUsage()
    }

    /// Deletes every cached thumbnail (they are made again when shown).
    public func clearDiskCache() async {
        memory.removeAll()
        await Task.detached(priority: .userInitiated) { [budget] in budget.removeAll() }.value
    }

    /// Synchronous memory-cache lookup for immediate display when a cell is reused.
    public func cachedThumbnail(for asset: Asset, size: ThumbnailSize) -> CGImage? {
        guard let key = cacheKey(asset, size) else { return nil }
        return memory.image(forKey: key)
    }

    public func thumbnail(for asset: Asset, size: ThumbnailSize) async throws -> CGImage {
        guard let key = cacheKey(asset, size) else { throw CancellationError() }
        if let hit = memory.image(forKey: key) { return hit }

        let diskURL = diskURL(forKey: key)
        let sourceURL = rootURL.appendingPathComponent(asset.relativePath)
        let format = asset.format

        let budget = self.budget
        let image: CGImage = try await limiter.run {
            if let cached = Self.decodeCached(at: diskURL) {
                ThumbnailDiskBudget.touch(diskURL)
                return cached
            }
            try Task.checkCancellation()
            let generated = try await MediaRenderer.image(at: sourceURL, format: format, maxPixels: size.rawValue)
            if Self.writeCache(generated, to: diskURL) {
                budget.didWrite(bytes: ThumbnailDiskBudget.allocatedSize(of: diskURL))
            }
            return generated
        }

        memory.insert(image, forKey: key)
        return image
    }

    /// On-disk thumbnail file (generated if needed), e.g. for API clients that want a path.
    public func thumbnailFile(for asset: Asset, size: ThumbnailSize) async throws -> URL {
        guard let key = cacheKey(asset, size) else { throw CancellationError() }
        let url = diskURL(forKey: key)
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = try await thumbnail(for: asset, size: size)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        return url
    }

    /// Generates the disk-cache entry without keeping the image in memory (background indexing).
    ///
    /// Stays out of the memory cache: a large folder pre-renders thousands of thumbnails,
    /// which would evict the ones the gallery is showing.
    public func prewarm(_ asset: Asset, size: ThumbnailSize) async {
        guard let key = cacheKey(asset, size) else { return }
        let diskURL = diskURL(forKey: key)
        // Near the cache limit, thumbnails are made when they are shown instead.
        guard budget.allowsPrewarm,
              !FileManager.default.fileExists(atPath: diskURL.path), memory.image(forKey: key) == nil else { return }
        let sourceURL = rootURL.appendingPathComponent(asset.relativePath)
        let format = asset.format
        let budget = self.budget
        _ = try? await backgroundLimiter.run {
            guard !FileManager.default.fileExists(atPath: diskURL.path) else { return }
            try Task.checkCancellation()
            let generated = try await MediaRenderer.image(at: sourceURL, format: format, maxPixels: size.rawValue)
            if Self.writeCache(generated, to: diskURL) {
                budget.didWrite(bytes: ThumbnailDiskBudget.allocatedSize(of: diskURL))
            }
        }
    }

    public func purgeMemory() {
        memory.removeAll()
    }

    /// Drops every cached size of `asset` (memory and disk), e.g. after its file was deleted.
    public func removeCached(for asset: Asset) {
        for size in ThumbnailSize.allCases {
            guard let key = cacheKey(asset, size) else { continue }
            memory.remove(forKey: key)
            try? FileManager.default.removeItem(at: diskURL(forKey: key))
        }
    }

    // MARK: - Keys & paths

    private func cacheKey(_ asset: Asset, _ size: ThumbnailSize) -> String? {
        guard let id = asset.id else { return nil }
        let mtime = Int64(asset.fileModifiedAt.timeIntervalSince1970 * 1000)
        return "\(id)_\(asset.fileSize)_\(mtime)_\(size.rawValue)"
    }

    private func diskURL(forKey key: String) -> URL {
        // Shard into 256 subdirectories to keep directory listings small.
        let shard = String(format: "%02x", UInt8(truncatingIfNeeded: key.hashValueStable))
        return cacheDirectory
            .appendingPathComponent(shard, isDirectory: true)
            .appendingPathComponent(key)
    }

    // MARK: - Decode / encode

    private static func decodeCached(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func imageIOThumbnail(at url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func quickLookThumbnail(at url: URL, maxPixels: Int) async throws -> CGImage {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: maxPixels, height: maxPixels),
            scale: 1,
            representationTypes: .thumbnail
        )
        nonisolated(unsafe) let unsafeRequest = request
        return try await withTaskCancellationHandler {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: unsafeRequest)
            return representation.cgImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(unsafeRequest)
        }
    }

    /// JPEG for opaque images (a 256 px thumbnail is ~7–15 KB), PNG only when there is alpha.
    @discardableResult
    private static func writeCache(_ image: CGImage, to url: URL) -> Bool {
        let hasAlpha: Bool = switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
        let type = (hasAlpha ? UTType.png : UTType.jpeg).identifier as CFString
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString)")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
        // Atomic publish so a concurrent reader never sees a half-written file.
        if rename(temporary.path, url.path) != 0 {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
        return true
    }
}

private extension String {
    /// FNV-1a; `hashValue` is randomized per process and unusable for on-disk layout.
    var hashValueStable: UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
