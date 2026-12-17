import Foundation
import RefbinCore

/// XPC helper that runs Vision (OCR, feature prints, background removal, barcodes) and
/// colour extraction for Refbin.
///
/// Vision keeps its models resident once loaded (≈70 MB). Running it here keeps the main
/// app's idle footprint at its browsing baseline; this process exits after a short idle
/// period and launchd relaunches it on the next request.
final class AnalyzerService: NSObject, RefbinAnalyzerXPC, NSXPCListenerDelegate, @unchecked Sendable {
    private static let idleExitDelay: TimeInterval = 15

    private let analyzer = InProcessImageAnalyzer()
    private let lock = NSLock()
    private var inFlight = 0
    private var generation = 0

    // MARK: NSXPCListenerDelegate

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = RefbinAnalyzerService.interface
        connection.exportedObject = self
        connection.resume()
        return true
    }

    // MARK: RefbinAnalyzerXPC

    func analyze(path: String, quickLook: Bool, options: Int, reply: @escaping @Sendable (Data?) -> Void) {
        let url = URL(fileURLWithPath: path)
        let format = SupportedFormat.forExtension(url.pathExtension.lowercased())
            ?? (quickLook ? SupportedFormat.forExtension("pdf") : nil)
        let options = AnalysisOptions(wireValue: options)
        track(reply) { [analyzer] in await analyzer.analyze(fileAt: url, format: format, options: options) }
    }

    func featurePrint(path: String, reply: @escaping @Sendable (Data?) -> Void) {
        let url = URL(fileURLWithPath: path)
        track(reply) { [analyzer] in await analyzer.featurePrint(fileAt: url) }
    }

    func featurePrint(imageData: Data, reply: @escaping @Sendable (Data?) -> Void) {
        track(reply) { [analyzer] in await analyzer.featurePrint(imageData: imageData) }
    }

    func removeBackground(path: String, reply: @escaping @Sendable (Data?, Int) -> Void) {
        begin()
        Task.detached(priority: .userInitiated) { [self] in
            switch ForegroundCutout.cutout(fileAt: URL(fileURLWithPath: path)) {
            case let .png(data): reply(data, 0)
            case .noSubject: reply(nil, 1)
            case .unreadable, .unavailable: reply(nil, 2)
            }
            finished()
        }
    }

    func detectCodes(path: String, reply: @escaping @Sendable (Data?) -> Void) {
        track(reply) { BarcodeDetector.detect(fileAt: URL(fileURLWithPath: path)) }
    }

    // MARK: Idle exit

    private func begin() {
        lock.lock()
        inFlight += 1
        generation += 1
        lock.unlock()
    }

    private func track<T: Encodable & Sendable>(_ reply: @escaping @Sendable (Data?) -> Void, work: @escaping @Sendable () async -> T?) {
        begin()
        RefbinAnalyzerService.handle(work) { [self] data in
            reply(data)
            finished()
        }
    }

    private func finished() {
        lock.lock()
        inFlight -= 1
        let idleGeneration = generation
        let isIdle = inFlight == 0
        lock.unlock()
        guard isIdle else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleExitDelay) { [self] in
            lock.lock()
            let stillIdle = inFlight == 0 && generation == idleGeneration
            lock.unlock()
            // Nothing arrived since: release all Vision memory by ending the process.
            if stillIdle { exit(0) }
        }
    }
}

let service = AnalyzerService()
let listener = NSXPCListener.service()
listener.delegate = service
listener.resume()
