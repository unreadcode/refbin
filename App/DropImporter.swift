import AppKit
import RefbinCore
import UniformTypeIdentifiers

/// What a drag or paste carried, read synchronously while the pasteboard is still valid.
enum DropPayload {
    /// Local files or folders (Finder, desktop, other apps).
    case files([URL], sourceURL: URL?)
    /// Files promised by the source app (Safari / Chrome image drags, Photos).
    case promises([NSFilePromiseReceiver], sourceURL: URL?)
    /// http(s) image URLs with no file behind them.
    case remote([URL])
    /// Raw image bytes (screenshots, copied images).
    case imageData(Data, fileExtension: String, sourceURL: URL?)
}

/// Turns drag-and-drop / pasteboard contents into library imports. Shared by the gallery,
/// the floating dropzone and "Import from Clipboard".
@MainActor
enum DropImporter {
    static var acceptedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .URL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// Image data types read from the pasteboard as they are (no re-encoding), best first.
    private static let rawImageTypes: [(NSPasteboard.PasteboardType, String)] = [
        (.png, "png"),
        (NSPasteboard.PasteboardType(UTType.jpeg.identifier), "jpg"),
        (NSPasteboard.PasteboardType(UTType.gif.identifier), "gif"),
        (NSPasteboard.PasteboardType(UTType.webP.identifier), "webp"),
        (NSPasteboard.PasteboardType(UTType.heic.identifier), "heic"),
    ]
    private static let chromiumSourceURLType = NSPasteboard.PasteboardType("org.chromium.source-url")

    /// Where the pasteboard content came from: a web URL, Chromium's source URL, the
    /// `<img>` of copied HTML, or a bare URL as text.
    static func sourceURL(in pasteboard: NSPasteboard) -> URL? {
        PasteboardSource.sourceURL(
            urls: pasteboard.readObjects(forClasses: [NSURL.self], options: nil)?.compactMap { $0 as? URL } ?? [],
            chromiumSourceURL: pasteboard.string(forType: chromiumSourceURLType),
            html: pasteboard.string(forType: .html),
            text: pasteboard.string(forType: .string))
    }

    /// Cheap check for menu validation: does the pasteboard hold anything importable?
    static func canImport(from pasteboard: NSPasteboard) -> Bool {
        let types = Set(pasteboard.types ?? [])
        let imageTypes: Set<NSPasteboard.PasteboardType> = Set(rawImageTypes.map(\.0) + [.tiff, .fileURL])
        if !types.isDisjoint(with: imageTypes) { return true }
        if !types.isDisjoint(with: Set(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })) {
            return true
        }
        return pasteboard.string(forType: .string).flatMap(PasteboardSource.webURL) != nil
            || types.contains(.URL)
    }

    static func payload(from pasteboard: NSPasteboard) -> DropPayload? {
        let webURL = sourceURL(in: pasteboard)

        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            return .files(files, sourceURL: webURL)
        }
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            return .promises(promises, sourceURL: webURL)
        }
        for (type, fileExtension) in rawImageTypes {
            if let data = pasteboard.data(forType: type) {
                return .imageData(data, fileExtension: fileExtension, sourceURL: webURL)
            }
        }
        if let data = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            return .imageData(png, fileExtension: "png", sourceURL: webURL)
        }
        // Only a URL that was copied as such, never one found in HTML (rich text with links).
        let copiedURL = PasteboardSource.sourceURL(
            urls: pasteboard.readObjects(forClasses: [NSURL.self], options: nil)?.compactMap { $0 as? URL } ?? [],
            text: pasteboard.string(forType: .string))
        if let copiedURL {
            return .remote([copiedURL])
        }
        return nil
    }

    static func perform(_ payload: DropPayload, session: LibrarySession, folder: FolderID?) async throws -> ImportResult {
        switch payload {
        case let .files(urls, sourceURL):
            // A single dragged file from a browser download keeps its page as the source.
            let source = urls.count == 1 ? sourceURL : nil
            return try await session.importItems(urls.map { ImportItem(url: $0, sourceURL: source) }, into: folder)

        case let .promises(receivers, sourceURL):
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("RefbinPromises-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            var files: [URL] = []
            for receiver in receivers {
                files += await receive(receiver, into: staging)
            }
            return try await session.importItems(files.map { ImportItem(url: $0, sourceURL: sourceURL) }, into: folder)

        case let .remote(urls):
            return try await session.importRemoteImages(urls, into: folder)

        case let .imageData(data, fileExtension, sourceURL):
            let name = PasteboardSource.suggestedName(for: sourceURL, fileExtension: fileExtension,
                                                      fallback: String(localized: "Pasted Image"))
            return try await session.importImageData(data, suggestedName: name, sourceURL: sourceURL, into: folder)
        }
    }

    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Waits for every file a receiver promised (or its errors).
    private static func receive(_ receiver: NSFilePromiseReceiver, into directory: URL) async -> [URL] {
        let expected = max(1, receiver.fileTypes.count)
        nonisolated(unsafe) let receiver = receiver
        return await withCheckedContinuation { (continuation: CheckedContinuation<[URL], Never>) in
            let collector = PromiseCollector(expected: expected, continuation: continuation)
            receiver.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: promiseQueue) { url, error in
                collector.add(error == nil ? url : nil)
            }
        }
    }
}

/// Collects promise callbacks (delivered on a background queue) and resumes once.
private final class PromiseCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private var received = 0
    private let expected: Int
    private var continuation: CheckedContinuation<[URL], Never>?

    init(expected: Int, continuation: CheckedContinuation<[URL], Never>) {
        self.expected = expected
        self.continuation = continuation
    }

    func add(_ url: URL?) {
        lock.lock()
        if let url { urls.append(url) }
        received += 1
        let done = received >= expected ? continuation : nil
        if done != nil { continuation = nil }
        let result = urls
        lock.unlock()
        done?.resume(returning: result)
    }
}
