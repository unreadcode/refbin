import Foundation

/// Where Vision work runs. The app uses `XPCImageAnalyzer` so Vision's models live in a
/// helper process that exits when idle (the main process never loads them); tests and
/// tools use `InProcessImageAnalyzer`.
public protocol ImageAnalyzing: Sendable {
    func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis?
    func featurePrint(fileAt url: URL) async -> FeatureVector?
    func featurePrint(imageData: Data) async -> FeatureVector?
    /// Foreground subject as a transparent PNG (on demand, never during indexing).
    func removeBackground(fileAt url: URL) async -> CutoutOutcome
    /// QR codes and barcodes in the image (on demand); `nil` when unreadable or unavailable.
    func detectCodes(fileAt url: URL) async -> [DetectedCode]?
    /// Only the kinds `options` turns on; the result's other fields are left empty.
    func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis?
    /// Lets a helper process go idle now (background work was paused).
    func relinquish()
}

extension ImageAnalyzing {
    /// Analysers that always do everything (tests); the indexer stores only the kinds asked for.
    public func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis? {
        await analyze(fileAt: url, format: format)
    }

    public func relinquish() {}
}

public struct InProcessImageAnalyzer: ImageAnalyzing {
    public init() {}

    public func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        await VisionAnalyzer.analyze(fileAt: url, format: format)
    }

    public func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis? {
        await VisionAnalyzer.analyze(fileAt: url, format: format, options: options)
    }

    public func featurePrint(fileAt url: URL) async -> FeatureVector? {
        await VisionAnalyzer.featurePrint(fileAt: url)
    }

    public func featurePrint(imageData: Data) async -> FeatureVector? {
        await VisionAnalyzer.featurePrint(imageData: imageData)
    }

    public func removeBackground(fileAt url: URL) async -> CutoutOutcome {
        await Task.detached(priority: .userInitiated) { ForegroundCutout.cutout(fileAt: url) }.value
    }

    public func detectCodes(fileAt url: URL) async -> [DetectedCode]? {
        await Task.detached(priority: .userInitiated) { BarcodeDetector.detect(fileAt: url) }.value
    }
}

/// Messages understood by the `RefbinAnalyzer` XPC service. Replies are JSON-encoded
/// `ImageAnalysis` / `FeatureVector` values, or `nil` when the file could not be read.
@objc public protocol RefbinAnalyzerXPC {
    /// `options` is `AnalysisOptions.wireValue`.
    func analyze(path: String, quickLook: Bool, options: Int, reply: @escaping @Sendable (Data?) -> Void)
    func featurePrint(path: String, reply: @escaping @Sendable (Data?) -> Void)
    func featurePrint(imageData: Data, reply: @escaping @Sendable (Data?) -> Void)
    /// Replies with PNG bytes and a status: 0 cut out, 1 no subject, 2 unreadable.
    func removeBackground(path: String, reply: @escaping @Sendable (Data?, Int) -> Void)
    /// JSON-encoded `[DetectedCode]`, or `nil` when the file could not be read.
    func detectCodes(path: String, reply: @escaping @Sendable (Data?) -> Void)
}

public enum RefbinAnalyzerService {
    public static let name = "org.refbin.Refbin.Analyzer"

    public static var interface: NSXPCInterface {
        NSXPCInterface(with: RefbinAnalyzerXPC.self)
    }

    /// Serves requests with the in-process analyzer (used by the XPC service itself).
    public static func handle<T: Encodable & Sendable>(_ work: @escaping @Sendable () async -> T?, reply: @escaping @Sendable (Data?) -> Void) {
        Task.detached(priority: .utility) {
            let value = await work()
            reply(value.flatMap { try? JSONEncoder().encode($0) })
        }
    }
}

/// Client for the analyzer XPC service. If the service cannot be reached (missing from the
/// bundle, crashed repeatedly), it falls back to analysing in-process so indexing never stalls.
public final class XPCImageAnalyzer: ImageAnalyzing, @unchecked Sendable {
    private let serviceName: String
    private let fallback = InProcessImageAnalyzer()
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    public init(serviceName: String = RefbinAnalyzerService.name) {
        self.serviceName = serviceName
    }

    deinit {
        connection?.invalidate()
    }

    public func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        await analyze(fileAt: url, format: format, options: AnalysisOptions())
    }

    public func analyze(fileAt url: URL, format: SupportedFormat?, options: AnalysisOptions) async -> ImageAnalysis? {
        let quickLook = format?.strategy == .quickLook
        let wire = options.wireValue
        let result: Outcome<ImageAnalysis> = await call { proxy, reply in
            proxy.analyze(path: url.path, quickLook: quickLook, options: wire, reply: reply)
        }
        switch result {
        case let .value(analysis): return analysis
        case .unreadable: return nil
        case .unreachable: return await fallback.analyze(fileAt: url, format: format, options: options)
        }
    }

    /// Drops the connection so the helper's idle timer can end it. Called only once no
    /// request is in flight: an invalidated connection answers pending calls with an error.
    public func relinquish() {
        lock.lock()
        let connection = self.connection
        self.connection = nil
        lock.unlock()
        connection?.invalidate()
    }

    public func featurePrint(fileAt url: URL) async -> FeatureVector? {
        let result: Outcome<FeatureVector> = await call { proxy, reply in
            proxy.featurePrint(path: url.path, reply: reply)
        }
        switch result {
        case let .value(vector): return vector
        case .unreadable: return nil
        case .unreachable: return await fallback.featurePrint(fileAt: url)
        }
    }

    public func featurePrint(imageData: Data) async -> FeatureVector? {
        let result: Outcome<FeatureVector> = await call { proxy, reply in
            proxy.featurePrint(imageData: imageData, reply: reply)
        }
        switch result {
        case let .value(vector): return vector
        case .unreadable: return nil
        case .unreachable: return await fallback.featurePrint(imageData: imageData)
        }
    }

    /// Background removal runs only in the helper: when it cannot be reached the result is
    /// `.unavailable` rather than loading the segmentation model into the app.
    public func removeBackground(fileAt url: URL) async -> CutoutOutcome {
        let raw = await withCheckedContinuation { (continuation: CheckedContinuation<CutoutOutcome, Never>) in
            let once = ResumeOnce(continuation)
            let proxy = currentConnection().remoteObjectProxyWithErrorHandler { _ in once.resume(.unavailable) }
            guard let analyzer = proxy as? RefbinAnalyzerXPC else {
                once.resume(.unavailable)
                return
            }
            analyzer.removeBackground(path: url.path) { data, status in
                switch (status, data) {
                case let (0, data?): once.resume(.png(data))
                case (1, _): once.resume(.noSubject)
                default: once.resume(.unreadable)
                }
            }
        }
        return raw
    }

    /// Barcodes are a convenience: no card is shown when the helper is unavailable.
    public func detectCodes(fileAt url: URL) async -> [DetectedCode]? {
        let result: Outcome<[DetectedCode]> = await call { proxy, reply in
            proxy.detectCodes(path: url.path, reply: reply)
        }
        if case let .value(codes) = result { return codes }
        return nil
    }

    // MARK: - Plumbing

    private enum Outcome<T> {
        case value(T)
        /// The service answered: the file could not be decoded.
        case unreadable
        /// No answer (service missing or crashed).
        case unreachable
    }

    private func currentConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }
        let connection = NSXPCConnection(serviceName: serviceName)
        connection.remoteObjectInterface = RefbinAnalyzerService.interface
        // The service exits when idle; launchd relaunches it on the next message.
        connection.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.connection = nil
            self.lock.unlock()
        }
        connection.resume()
        self.connection = connection
        return connection
    }

    private func call<T: Decodable>(_ send: @escaping (RefbinAnalyzerXPC, @escaping @Sendable (Data?) -> Void) -> Void) async -> Outcome<T> {
        let raw = await withCheckedContinuation { (continuation: CheckedContinuation<RawReply, Never>) in
            let once = ResumeOnce(continuation)
            let proxy = currentConnection().remoteObjectProxyWithErrorHandler { _ in
                once.resume(.unreachable)
            }
            guard let analyzer = proxy as? RefbinAnalyzerXPC else {
                once.resume(.unreachable)
                return
            }
            send(analyzer) { data in
                once.resume(data.map(RawReply.data) ?? .unreadable)
            }
        }
        switch raw {
        case let .data(data):
            guard let value = try? JSONDecoder().decode(T.self, from: data) else { return .unreadable }
            return .value(value)
        case .unreadable:
            return .unreadable
        case .unreachable:
            return .unreachable
        }
    }

    private enum RawReply: Sendable {
        case data(Data)
        case unreadable
        case unreachable
    }

    /// XPC calls exactly one of reply / error handler, but guard against a double resume anyway.
    private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
        private var continuation: CheckedContinuation<T, Never>?
        private let lock = NSLock()

        init(_ continuation: CheckedContinuation<T, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: T) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}
