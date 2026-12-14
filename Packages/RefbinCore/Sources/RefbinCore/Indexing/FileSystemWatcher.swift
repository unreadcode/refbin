import CoreServices
import Foundation

/// A batch of file system changes below a watched root.
struct FileSystemEventBatch: Sendable {
    /// Absolute paths reported by FSEvents.
    var paths: [String]
    /// FSEvents dropped events or coalesced them; the whole tree must be rescanned.
    var requiresFullRescan: Bool
}

/// Thin wrapper over an FSEvents stream with file-level events.
final class FileSystemWatcher: @unchecked Sendable {
    private let root: URL
    private let latency: CFTimeInterval
    private let handler: @Sendable (FileSystemEventBatch) -> Void
    private let queue = DispatchQueue(label: "org.refbin.fsevents", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?

    init(root: URL, latency: CFTimeInterval = 0.5, handler: @escaping @Sendable (FileSystemEventBatch) -> Void) {
        self.root = root
        self.latency = latency
        self.handler = handler
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagNoDefer
        )
        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            fileSystemWatcherCallback,
            &context,
            [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    fileprivate func deliver(paths: [String], flags: [FSEventStreamEventFlags]) {
        let rescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagRootChanged
        )
        let requiresFullRescan = flags.contains { $0 & rescanMask != 0 }
        handler(FileSystemEventBatch(paths: paths, requiresFullRescan: requiresFullRescan))
    }
}

private func fileSystemWatcherCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ info: UnsafeMutableRawPointer?,
    _ count: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIDs: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let watcher = Unmanaged<FileSystemWatcher>.fromOpaque(info).takeUnretainedValue()
    // With kFSEventStreamCreateFlagUseCFTypes, eventPaths is a CFArray of CFString.
    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
    let flags = Array(UnsafeBufferPointer(start: eventFlags, count: count))
    watcher.deliver(paths: paths, flags: flags)
}
