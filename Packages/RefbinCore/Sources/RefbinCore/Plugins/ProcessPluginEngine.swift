import Darwin
import Foundation

/// Engine B: the plugin is a separate program (Python, Swift, Go, a shell script, …)
/// that speaks JSON-RPC 2.0 over stdin/stdout, one JSON message per line.
///
/// The process starts when a command first runs and exits after `idleTimeout` seconds
/// without activity, so an idle plugin uses no memory. A crash only fails the requests in
/// flight; the next command starts a fresh process. The environment is minimal (no
/// `DYLD_*`, a private `HOME`), and stdout/stderr are size-limited.
///
/// Host → plugin: `initialize`, `command.run` (requests), `ui.action`, `ui.closed`,
/// `canvas.message`, `canvas.closed`, `$/cancel`, `shutdown` (notifications).
/// Plugin → host: any `PluginHostAPI` method as a request or notification.
public actor ProcessPluginEngine: PluginEngine {
    public let api: PluginHostAPI
    let idleTimeout: Duration

    private var process: Process?
    private var input: FileHandle?
    private var generation = 0
    private var outputEnded = Set<Int>()
    private var stopping = false
    private var initialization: Task<Void, Error>?
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 1
    private var activeCommands = 0
    private var canvasOpen = false
    private var idleTask: Task<Void, Never>?
    private var stderrTail: [String] = []
    private var stderrBytes = 0

    /// How many times the program was started (tests).
    public private(set) var launchCount = 0

    static let maxLineBytes = 16 << 20

    /// Every running plugin program, so the app can stop them synchronously when it quits.
    private static let registry = ProcessRegistry()

    /// Terminates all plugin programs right away (call from `applicationWillTerminate`).
    public static func terminateAllProcesses() {
        registry.terminateAll()
    }

    static let maxStderrBytes = 1 << 20

    public init(api: PluginHostAPI, idleTimeout: Double? = nil) {
        self.api = api
        let seconds = idleTimeout ?? api.plugin.manifest.process?.idleTimeout ?? 20
        self.idleTimeout = .milliseconds(Int(max(seconds, 0.1) * 1000))
    }

    public var isActive: Bool { process?.isRunning == true }
    public var processIdentifier: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }

    public func run(command: String, context: JSONValue) async throws -> JSONValue {
        guard api.plugin.commands.contains(where: { $0.id == command }) else { throw PluginError.unknownCommand(command) }
        activeCommands += 1
        idleTask?.cancel()
        defer {
            activeCommands -= 1
            scheduleIdle()
        }
        try await ensureStarted()
        return try await request("command.run", ["command": .string(command), "context": context])
    }

    public func deliver(event: String, payload: JSONValue) async {
        if event == "canvas.closed" { canvasOpen = false }
        if process?.isRunning == true {
            try? send(["jsonrpc": "2.0", "method": .string(event), "params": payload])
        }
        scheduleIdle()
    }

    public func cancel() async {
        if process?.isRunning == true { try? send(["jsonrpc": "2.0", "method": "$/cancel", "params": [:]]) }
    }

    public func shutdown() async {
        idleTask?.cancel()
        guard let process, process.isRunning else {
            cleanUp(generation: generation, status: 0)
            return
        }
        stopping = true
        let gen = generation
        try? send(["jsonrpc": "2.0", "method": "shutdown", "params": [:]])
        try? input?.close()
        input = nil
        for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { process.terminate() }
        for _ in 0..<20 where process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        cleanUp(generation: gen, status: 0)
    }

    /// The last lines the program wrote to stderr.
    public var recentErrorOutput: [String] { stderrTail }

    // MARK: - Lifecycle

    private func ensureStarted() async throws {
        if process?.isRunning != true || initialization == nil {
            try launch()
            let language = PluginLanguage.current
            let granted = api.settings.granted(api.plugin.id).sorted().map { JSONValue.string($0.rawValue) }
            initialization = Task {
                _ = try await self.request("initialize", [
                    "apiVersion": .number(Double(PluginManifest.supportedAPIVersion)), "language": .string(language),
                    "pluginID": .string(api.plugin.id), "permissions": .array(granted), "appVersion": .string(api.appVersion),
                ])
            }
        }
        do {
            try await initialization?.value
        } catch {
            initialization = nil
            throw error
        }
    }

    private func launch() throws {
        signal(SIGPIPE, SIG_IGN)
        let plugin = api.plugin
        let process = Process()
        let arguments = plugin.manifest.process?.arguments ?? []
        if let interpreter = plugin.interpreterURL {
            process.executableURL = interpreter
            process.arguments = [plugin.mainURL.path] + arguments
        } else {
            process.executableURL = plugin.mainURL
            process.arguments = arguments
        }
        process.currentDirectoryURL = plugin.directory
        try? FileManager.default.createDirectory(at: api.dataDirectory, withIntermediateDirectories: true)
        process.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": api.dataDirectory.path,
            "TMPDIR": FileManager.default.temporaryDirectory.path,
            "LANG": "en_US.UTF-8",
            "PYTHONIOENCODING": "utf-8",
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "REFBIN_PLUGIN_ID": plugin.id,
            "REFBIN_PLUGIN_DATA": api.dataDirectory.path,
            "REFBIN_LANGUAGE": PluginLanguage.current,
            "REFBIN_API_VERSION": String(PluginManifest.supportedAPIVersion),
        ]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        generation += 1
        let gen = generation
        stopping = false
        stderrTail = []
        stderrBytes = 0
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { await self?.received(errorOutput: data) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { await self?.terminated(generation: gen, status: status) }
        }
        do {
            try process.run()
        } catch {
            continuation.finish()
            throw PluginError.crashed(status: -1, detail: error.localizedDescription)
        }
        self.process = process
        Self.registry.add(process)
        input = stdin.fileHandleForWriting
        launchCount += 1
        let pid = process.processIdentifier
        Task { await self.log("system", "Started \(plugin.mainURL.lastPathComponent) (pid \(pid)).") }
        Task { await self.read(stream, generation: gen) }
    }

    private func read(_ stream: AsyncStream<Data>, generation gen: Int) async {
        var buffer = Data()
        for await chunk in stream {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if gen == generation, !line.isEmpty { handle(line) }
            }
            if buffer.count > Self.maxLineBytes {
                await log("error", "Output line longer than 16 MB; stopping the plugin.")
                if gen == generation { process?.terminate() }
                break
            }
        }
        outputEnded.insert(gen)
    }

    private func terminated(generation gen: Int, status: Int32) async {
        // Let the last lines of output arrive first.
        for _ in 0..<10 where !outputEnded.contains(gen) { try? await Task.sleep(for: .milliseconds(20)) }
        outputEnded.remove(gen)
        cleanUp(generation: gen, status: status)
    }

    private func cleanUp(generation gen: Int, status: Int32) {
        guard gen == generation, process != nil || !pending.isEmpty else { return }
        let unexpected = !stopping
        if let process { Self.registry.remove(process) }
        process = nil
        input = nil
        initialization = nil
        stopping = false
        idleTask?.cancel()
        let detail = stderrTail.last ?? ""
        let failure: PluginError = unexpected ? .crashed(status: status, detail: detail) : .cancelled
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(throwing: failure) }
        if canvasOpen {
            canvasOpen = false
            let environment = api.environment, id = api.plugin.id
            Task { await environment.pluginCloseCanvas(pluginID: id) }
        }
        if unexpected {
            let message = failure.errorDescription ?? ""
            Task { await self.log("error", message) }
        }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        guard activeCommands == 0, !canvasOpen, pending.isEmpty, process?.isRunning == true else { return }
        let delay = idleTimeout
        idleTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.idleExpired()
        }
    }

    private func idleExpired() async {
        guard activeCommands == 0, !canvasOpen, pending.isEmpty else { return }
        await log("system", "Stopped after being idle.")
        await shutdown()
    }

    // MARK: - JSON-RPC

    private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let id = nextID
        nextID += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            } catch {
                pending.removeValue(forKey: id)?.resume(throwing: error)
            }
        }
    }

    private func send(_ message: JSONValue) throws {
        guard let input else { throw PluginError.crashed(status: -1, detail: "") }
        var data = message.data
        data.append(0x0A)
        try input.write(contentsOf: data)
    }

    private func handle(_ line: Data) {
        guard let message = try? JSONValue.parse(line), message.object != nil else {
            let text = String(decoding: line.prefix(300), as: UTF8.self)
            Task { await self.log("warning", "Ignored output that is not JSON-RPC: \(text)") }
            return
        }
        if let method = message["method"]?.string {
            let params = message["params"] ?? .null
            if let id = message["id"], !id.isNull {
                Task { await self.serve(id: id, method: method, params: params) }
            } else {
                Task { await self.notify(method: method, params: params) }
            }
        } else if let id = message["id"]?.int, let continuation = pending.removeValue(forKey: id) {
            if let error = message["error"] {
                continuation.resume(throwing: PluginError.script(error["message"]?.string ?? error.jsonString))
            } else {
                continuation.resume(returning: message["result"] ?? .null)
            }
            scheduleIdle()
        }
    }

    private func serve(id: JSONValue, method: String, params: JSONValue) async {
        do {
            let result = try await api.call(method, params)
            if method == "canvas.open" { canvasOpen = true }
            if method == "canvas.close" { canvasOpen = false }
            try? send(["jsonrpc": "2.0", "id": id, "result": result])
        } catch {
            let code = (error as? PluginError)?.rpcCode ?? -32000
            try? send(["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(error.localizedDescription)]])
        }
    }

    private func notify(method: String, params: JSONValue) async {
        do {
            _ = try await api.call(method, params)
            if method == "canvas.close" { canvasOpen = false }
        } catch {
            await log("warning", "\(method): \(error.localizedDescription)")
        }
    }

    private func received(errorOutput data: Data) async {
        guard stderrBytes < Self.maxStderrBytes else { return }
        stderrBytes += data.count
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        stderrTail = Array((stderrTail + lines).suffix(50))
        for line in lines { await log("stderr", line) }
    }

    private func log(_ level: String, _ message: String) async {
        await api.environment.pluginLog(api.plugin, level: level, message: message)
    }
}

private final class ProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func add(_ process: Process) { lock.withLock { processes[ObjectIdentifier(process)] = process } }
    func remove(_ process: Process) { lock.withLock { processes[ObjectIdentifier(process)] = nil } }

    func terminateAll() {
        let running = lock.withLock { Array(processes.values) }
        for process in running where process.isRunning {
            process.terminate()
        }
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline, running.contains(where: \.isRunning) { usleep(20_000) }
        for process in running where process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
