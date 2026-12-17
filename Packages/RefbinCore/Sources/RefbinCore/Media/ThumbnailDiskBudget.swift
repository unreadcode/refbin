import Foundation

/// Keeps a library's thumbnail cache under a size limit by deleting the least recently
/// used files.
///
/// Usage is measured once (in the background) by listing the cache, then kept up to date
/// as thumbnails are written. Going over the limit removes the oldest files, by
/// modification date, until the cache is at 80 % of the limit; a thumbnail read from disk
/// gets its date refreshed, so "oldest" means "least recently shown".
final class ThumbnailDiskBudget: @unchecked Sendable {
    /// Background pre-rendering stops at this share of the limit, so indexing a huge folder
    /// does not keep filling the cache only to evict what it just made.
    static let prewarmShare = 0.8
    private static let evictionTarget = 0.8

    let directory: URL
    private let lock = NSLock()
    private var usage: Int64?
    private var limit: Int64?
    private var isMeasuring = false
    private var isEvicting = false
    private var measureWaiters: [CheckedContinuation<Int64, Never>] = []

    init(directory: URL, limit: Int64? = nil) {
        self.directory = directory
        self.limit = limit
    }

    // MARK: - Reading

    /// Bytes on disk, measuring the cache first if that has not happened yet.
    func currentUsage() async -> Int64 {
        if let known = lock.withLock({ usage }) { return known }
        return await withCheckedContinuation { continuation in
            let start = lock.withLock { () -> Bool in
                measureWaiters.append(continuation)
                defer { isMeasuring = true }
                return !isMeasuring
            }
            if start { measureInBackground() }
        }
    }

    /// Whether indexing may pre-render another thumbnail.
    var allowsPrewarm: Bool {
        lock.withLock {
            guard let limit else { return true }
            guard let usage else { return false }
            return Double(usage) < Double(limit) * Self.prewarmShare
        }
    }

    var currentLimit: Int64? { lock.withLock { limit } }

    // MARK: - Updating

    func setLimit(_ newLimit: Int64?) {
        lock.withLock { limit = newLimit }
        Task.detached(priority: .utility) { [self] in
            _ = await currentUsage()
            evictIfNeeded()
        }
    }

    /// A thumbnail of `bytes` (allocated size) was added.
    func didWrite(bytes: Int64) {
        let over = lock.withLock { () -> Bool in
            guard let current = usage else { return false }
            usage = current + bytes
            guard let limit else { return false }
            return current + bytes > limit
        }
        if over { evictIfNeeded() }
    }

    /// Marks a cached file as just used.
    static func touch(_ url: URL) {
        _ = utimes(url.path, nil)
    }

    /// Deletes every cached thumbnail.
    func removeAll() {
        let fileManager = FileManager.default
        let entries = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for entry in entries {
            try? fileManager.removeItem(at: entry)
        }
        lock.withLock { usage = Self.listFiles(in: directory).reduce(0) { $0 + $1.size } }
    }

    // MARK: - Internals

    private func measureInBackground() {
        Task.detached(priority: .utility) { [self] in
            let total = Self.listFiles(in: directory).reduce(0) { $0 + $1.size }
            let waiters = lock.withLock { () -> [CheckedContinuation<Int64, Never>] in
                usage = total
                isMeasuring = false
                defer { measureWaiters = [] }
                return measureWaiters
            }
            waiters.forEach { $0.resume(returning: total) }
        }
    }

    private func evictIfNeeded() {
        let start = lock.withLock { () -> Bool in
            guard !isEvicting, let limit, let usage, usage > limit else { return false }
            isEvicting = true
            return true
        }
        guard start else { return }
        Task.detached(priority: .utility) { [self] in
            let target = lock.withLock { Int64(Double(limit ?? .max) * Self.evictionTarget) }
            var files = Self.listFiles(in: directory)
            var total = files.reduce(0) { $0 + $1.size }
            files.sort { $0.used < $1.used }
            for file in files where total > target {
                if (try? FileManager.default.removeItem(at: file.url)) != nil {
                    total -= file.size
                }
            }
            lock.withLock {
                usage = total
                isEvicting = false
            }
        }
    }

    private struct CachedFile {
        var url: URL
        var size: Int64
        var used: Date
    }

    private static let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .contentModificationDateKey, .isRegularFileKey]

    /// Every thumbnail file (hidden temporaries of writes in progress are skipped).
    private static func listFiles(in directory: URL) -> [CachedFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return [] }
        var files: [CachedFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            files.append(CachedFile(
                url: url,
                size: Int64(values.totalFileAllocatedSize ?? 0),
                used: values.contentModificationDate ?? .distantPast
            ))
        }
        return files
    }

    /// Allocated size of one file, for `didWrite`.
    static func allocatedSize(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
    }
}
