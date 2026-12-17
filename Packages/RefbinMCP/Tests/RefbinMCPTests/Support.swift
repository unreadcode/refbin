import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RefbinCore

/// A throwaway directory that is removed when the value is deinitialized.
final class TemporaryDirectory: @unchecked Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RefbinMCPTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Writes a real PNG filled with one colour.
    @discardableResult
    func writePNG(_ relative: String, red: Double, green: Double, blue: Double, width: Int = 80, height: Int = 60) throws -> URL {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return file
    }
}

/// Polls `condition` until it holds or the timeout elapses.
func eventually(timeout: Duration = .seconds(10), _ condition: () async throws -> Bool) async rethrows -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return try await condition()
}

/// Stands in for Touch ID / password confirmation; records what it was asked.
actor MockAuthorizer: DeletionAuthorizer {
    var answer: DeletionAuthorization
    private(set) var requests: [DeletionRequest] = []

    init(_ answer: DeletionAuthorization) { self.answer = answer }

    func setAnswer(_ answer: DeletionAuthorization) { self.answer = answer }

    func authorize(_ request: DeletionRequest) async -> DeletionAuthorization {
        requests.append(request)
        return answer
    }
}

/// A Refbin REST API over a temporary mounted library, the same code the app runs.
final class LibraryFixture: @unchecked Sendable {
    let root: TemporaryDirectory
    let store: TemporaryDirectory
    let outside: TemporaryDirectory
    let session: LibrarySession
    let server = APIServer()
    let token = "mcp-test-token"
    let authorizer = MockAuthorizer(.denied)
    private(set) var port: UInt16 = 0

    init() throws {
        root = try TemporaryDirectory()
        store = try TemporaryDirectory()
        outside = try TemporaryDirectory()
        session = LibrarySession(
            descriptor: try LibraryRegistry.mountFolder(root.url), rootURL: root.url,
            database: try LibraryDatabase.inMemory(), thumbnailDirectory: store.url.appendingPathComponent("thumbs"),
            analyzer: ColorOnlyAnalyzer())
    }

    func start() async throws {
        await session.start()
        let session = self.session
        let api = RefbinRESTAPI(applicationVersion: "0.1.0", buildVersion: "1", authorizer: authorizer) { session }
        port = try await server.start(APIServerConfiguration(port: 0, token: token)) { await api.handle($0) }
    }

    func stop() async {
        server.stop()
        await session.stop()
    }

    var apiURL: String { "http://127.0.0.1:\(port)" }

    /// Stores analysis results as the Vision helper would (OCR text, colours, feature print).
    func storeAnalysis(_ id: AssetID, ocr: String, red: Double, green: Double, blue: Double, print: [Float]) async throws {
        let analysis = ImageAnalysis(
            ocrText: ocr,
            featurePrint: FeatureVector(revision: 1, values: print),
            colors: [DominantColor(color: LabColor(red: red, green: green, blue: blue), ratio: 0.9)])
        try await session.writer.write { db in try LibraryIndexer.store(analysis, for: id, db) }
    }
}

/// Runs the real `refbin-mcp` binary and talks MCP to it over stdin/stdout.
final class MCPProcess: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []
    private var stderrData = Data()
    private var nextID = 1

    static var binary: URL {
        get throws {
            if let override = ProcessInfo.processInfo.environment["REFBIN_MCP_BINARY"] { return URL(fileURLWithPath: override) }
            // Next to the test bundle (swift test and xcodebuild both put products there).
            for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
                let candidate = bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("refbin-mcp")
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
            let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let candidate = package.appendingPathComponent(".build/debug/refbin-mcp")
            guard FileManager.default.isExecutableFile(atPath: candidate.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: candidate.path])
            }
            return candidate
        }
    }

    init(environment: [String: String]) throws {
        process.executableURL = try Self.binary
        // A clean environment: nothing from the developer's own Refbin leaks into the test.
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()].merging(environment) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.lock.withLock {
                self.buffer.append(data)
                while let newline = self.buffer.firstIndex(of: 0x0A) {
                    self.lines.append(String(decoding: self.buffer[..<newline], as: UTF8.self))
                    self.buffer.removeSubrange(...newline)
                }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.lock.withLock { self?.stderrData.append(data) }
        }
        try process.run()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    /// Every line written to stdout so far.
    var stdoutLines: [String] { lock.withLock { lines } }
    var stderrText: String { lock.withLock { String(decoding: stderrData, as: UTF8.self) } }

    func send(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    /// Sends several messages in a single write, as fast clients do.
    func sendBatched(_ objects: [[String: Any]]) throws {
        var data = Data()
        for object in objects {
            data.append(try JSONSerialization.data(withJSONObject: object))
            data.append(0x0A)
        }
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func makeRequest(_ method: String, _ params: [String: Any]? = nil) -> (Int, [String: Any]) {
        let id = lock.withLock { () -> Int in
            defer { nextID += 1 }
            return nextID
        }
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        return (id, message)
    }

    func request(_ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        let (id, message) = makeRequest(method, params)
        try send(message)
        return try await response(id: id)
    }

    func response(id: Int, timeout: Duration = .seconds(20)) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            for line in stdoutLines {
                if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                   (object["id"] as? Int) == id {
                    return object
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("No response to request \(id). stderr: \(stderrText)")
        throw CancellationError()
    }

    func initialize() async throws -> [String: Any] {
        let result = try await request("initialize", [
            "protocolVersion": "2025-06-18",
            "capabilities": [String: Any](),
            "clientInfo": ["name": "refbin-mcp-tests", "version": "1"],
        ])
        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        return result
    }

    /// `tools/call`, returning (isError, text of the first content item, all content).
    func callTool(_ name: String, _ arguments: [String: Any] = [:]) async throws -> (isError: Bool, text: String, content: [[String: Any]]) {
        let response = try await request("tools/call", ["name": name, "arguments": arguments])
        let result = try #require(response["result"] as? [String: Any], "tools/call \(name) failed: \(response)")
        let content = result["content"] as? [[String: Any]] ?? []
        return (result["isError"] as? Bool ?? false, content.first?["text"] as? String ?? "", content)
    }

    /// Like `callTool`, decoding the JSON text and requiring success.
    func callJSON(_ name: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let result = try await callTool(name, arguments)
        #expect(!result.isError, "\(name) failed: \(result.text)")
        return try #require(try JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any])
    }

    func closeInput() throws { try input.fileHandleForWriting.close() }
}

/// Indexing analysis without Vision: dominant colours only. A fresh `swift test` process
/// spends about 13 s loading the OCR model on its first image, longer than tests wait, while
/// tests that only need colours (or inject their own analysis) finish in milliseconds.
struct ColorOnlyAnalyzer: ImageAnalyzing {
    func analyze(fileAt url: URL, format: SupportedFormat?) async -> ImageAnalysis? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return ImageAnalysis(ocrText: "", featurePrint: nil, colors: DominantColorExtractor.extract(from: image))
    }

    func featurePrint(fileAt url: URL) async -> FeatureVector? { nil }
    func featurePrint(imageData: Data) async -> FeatureVector? { nil }
    func removeBackground(fileAt url: URL) async -> CutoutOutcome { .unreadable }
    func detectCodes(fileAt url: URL) async -> [DetectedCode]? { nil }
}
