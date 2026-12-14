import Foundation
import JavaScriptCore

/// Engine A: runs a plugin's JavaScript in the system JavaScriptCore.
///
/// The context only has `refbin.*`, `console`, `setTimeout` and the language built-ins:
/// no file system, no network, no module loading. Every host call goes through
/// `PluginHostAPI` and returns a Promise. All JavaScriptCore access happens on one serial
/// queue, so a slow script never blocks the UI. The context is created on first use and
/// released after `idleTimeout` seconds with no command running and no panel open.
public final class JavaScriptPluginEngine: PluginEngine, @unchecked Sendable {
    public let api: PluginHostAPI
    let idleTimeout: TimeInterval
    private let queue: DispatchQueue

    // Queue-confined state.
    private var context: JSContext?
    private var openPanels = Set<String>()
    private var running = 0
    private var idleGeneration = 0
    private var timers = Set<Int>()
    private var nextTimer = 0
    private var loads = 0

    static let maxScriptBytes = 4 << 20

    public init(api: PluginHostAPI, idleTimeout: TimeInterval = 120) {
        self.api = api
        self.idleTimeout = idleTimeout
        queue = DispatchQueue(label: "org.refbin.plugin.js.\(api.plugin.id)", qos: .userInitiated)
    }

    public var isActive: Bool {
        get async { await onQueue { self.context != nil } }
    }

    /// How many times the script was evaluated (tests: lazy loading and idle release).
    public var loadCount: Int {
        get async { await onQueue { self.loads } }
    }

    public func run(command: String, context value: JSONValue) async throws -> JSONValue {
        guard api.plugin.commands.contains(where: { $0.id == command }) else { throw PluginError.unknownCommand(command) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            queue.async {
                self.running += 1
                self.idleGeneration += 1
                let finish = Once { (result: Result<JSONValue, Error>) in
                    self.running -= 1
                    self.scheduleIdle()
                    continuation.resume(with: result)
                }
                do {
                    let context = try self.loadedContext()
                    let promise = context.objectForKeyedSubscript("__refbinRun").call(withArguments: [command, value.jsonString])
                    if let error = self.takeException(context) { return finish(.failure(error)) }
                    self.whenSettled(promise, in: context) { result in
                        finish(result.flatMap { string in
                            Result { try JSONValue.parse(string ?? "null") }.mapError { _ in PluginError.script("invalid result") }
                        })
                    }
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    public func deliver(event: String, payload: JSONValue) async {
        let failure: String? = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            queue.async {
                if event == "ui.closed", let panel = payload["panel"]?.string { self.openPanels.remove(panel) }
                guard let context = self.context else { return continuation.resume(returning: nil) }
                self.running += 1
                let finish = Once { (result: Result<String?, Error>) in
                    self.running -= 1
                    self.scheduleIdle()
                    if case let .failure(error) = result { continuation.resume(returning: error.localizedDescription) }
                    else { continuation.resume(returning: nil) }
                }
                let promise = context.objectForKeyedSubscript("__refbinDeliver").call(withArguments: [event, payload.jsonString])
                if let error = self.takeException(context) { return finish(.failure(error)) }
                self.whenSettled(promise, in: context, finish.callAsFunction)
            }
        }
        if let failure { await api.environment.pluginLog(api.plugin, level: "error", message: failure) }
    }

    /// JavaScript commands stop by checking the result of `refbin.ui.progress()`.
    public func cancel() async {}

    public func shutdown() async {
        await onQueue {
            self.context = nil
            self.openPanels = []
            self.timers = []
            self.idleGeneration += 1
        }
    }

    // MARK: - Context

    private func loadedContext() throws -> JSContext {
        if let context { return context }
        let script: String
        do {
            let size = (try FileManager.default.attributesOfItem(atPath: api.plugin.mainURL.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= Self.maxScriptBytes else { throw PluginError.invalidParams("script larger than 4 MB") }
            script = try String(contentsOf: api.plugin.mainURL, encoding: .utf8)
        }
        guard let machine = JSVirtualMachine(), let context = JSContext(virtualMachine: machine) else {
            throw PluginError.unsupported("JavaScriptCore is unavailable")
        }
        context.name = api.plugin.name
        installNatives(in: context)
        context.evaluateScript(Self.prelude, withSourceURL: URL(string: "refbin://prelude.js"))
        if let error = takeException(context) { throw error }
        context.evaluateScript(script, withSourceURL: api.plugin.mainURL)
        if let error = takeException(context) { throw error }
        loads += 1
        self.context = context
        let api = self.api
        Task { await api.environment.pluginLog(api.plugin, level: "system", message: "Loaded \(api.plugin.mainURL.lastPathComponent).") }
        return context
    }

    private func installNatives(in context: JSContext) {
        let host: @convention(block) (String, String) -> JSValue = { [weak self] method, params in
            let context = JSContext.current()!
            return JSValue(newPromiseIn: context) { resolve, reject in
                guard let self, let resolve, let reject else { return }
                let callbacks = Unchecked((resolve, reject, context))
                let api = self.api
                Task {
                    let outcome: Result<String, Error>
                    do {
                        let value = try await api.call(method, try JSONValue.parse(params))
                        outcome = .success(value.jsonString)
                    } catch {
                        outcome = .failure(error)
                    }
                    self.queue.async {
                        let (resolve, reject, context) = callbacks.value
                        switch outcome {
                        case let .success(json):
                            if method == "ui.showPanel", let id = (try? JSONValue.parse(json))?.string { self.openPanels.insert(id) }
                            if method == "ui.closePanel", let id = (try? JSONValue.parse(params))?["id"]?.string { self.openPanels.remove(id) }
                            resolve.call(withArguments: [json])
                        case let .failure(error):
                            reject.call(withArguments: [JSValue(newErrorFromMessage: error.localizedDescription, in: context) as Any])
                        }
                    }
                }
            }
        }
        context.setObject(host, forKeyedSubscript: "__refbinHost" as NSString)

        let setTimeout: @convention(block) (JSValue, Double) -> Int = { [weak self] function, milliseconds in
            guard let self else { return 0 }
            self.nextTimer += 1
            let id = self.nextTimer
            self.timers.insert(id)
            let box = Unchecked(function)
            self.queue.asyncAfter(deadline: .now() + max(milliseconds, 0) / 1000) { [weak self] in
                guard let self, self.timers.remove(id) != nil, self.context != nil else { return }
                box.value.call(withArguments: [])
            }
            return id
        }
        let clearTimeout: @convention(block) (Int) -> Void = { [weak self] id in self?.timers.remove(id) }
        context.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(clearTimeout, forKeyedSubscript: "clearTimeout" as NSString)
    }

    private func takeException(_ context: JSContext) -> PluginError? {
        guard let exception = context.exception else { return nil }
        context.exception = nil
        return .script(Self.describe(exception))
    }

    static func describe(_ value: JSValue) -> String {
        if value.isObject, let message = value.objectForKeyedSubscript("message"), !message.isUndefined {
            let line = value.objectForKeyedSubscript("line")
            let suffix = line.map { $0.isUndefined ? "" : " (line \($0.toInt32()))" } ?? ""
            return (message.toString() ?? "error") + suffix
        }
        return value.toString() ?? "error"
    }

    /// Calls back once with the promise's JSON-string result or its rejection.
    private func whenSettled(_ promise: JSValue?, in context: JSContext, _ completion: @escaping (Result<String?, Error>) -> Void) {
        guard let promise, promise.isObject, promise.hasProperty("then") else {
            return completion(.success(promise?.isString == true ? promise?.toString() : "null"))
        }
        let once = Once(completion)
        let fulfilled: @convention(block) (JSValue) -> Void = { value in once(.success(value.isString ? value.toString() : "null")) }
        let rejected: @convention(block) (JSValue) -> Void = { error in once(.failure(PluginError.script(Self.describe(error)))) }
        promise.invokeMethod("then", withArguments: [JSValue(object: fulfilled, in: context) as Any, JSValue(object: rejected, in: context) as Any])
    }

    private func scheduleIdle() {
        guard running == 0, openPanels.isEmpty, context != nil else { return }
        idleGeneration += 1
        let generation = idleGeneration
        queue.asyncAfter(deadline: .now() + idleTimeout) { [weak self] in
            guard let self, generation == self.idleGeneration, self.running == 0, self.openPanels.isEmpty else { return }
            self.context = nil
            self.timers = []
        }
    }

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: body()) } }
    }

    // MARK: - Prelude

    static let prelude = #"""
    (function (global) {
      'use strict';
      const native = global.__refbinHost;
      delete global.__refbinHost;
      const call = (method, params) =>
        native(method, JSON.stringify(params === undefined ? null : params)).then((json) => JSON.parse(json));
      const commands = Object.create(null);
      const listeners = Object.create(null);
      const panelHandlers = Object.create(null);
      let panelCounter = 0;
      const format = (args) => args.map((value) => {
        if (typeof value === 'string') return value;
        if (value instanceof Error) return value.message;
        try { return JSON.stringify(value); } catch (e) { return String(value); }
      }).join(' ');
      const log = (level) => (...args) => { call('log', { level, message: format(args) }); };
      global.console = { log: log('info'), info: log('info'), debug: log('debug'), warn: log('warning'), error: log('error') };
      const ids = (value) => (Array.isArray(value) ? value : [value]);
      const refbin = Object.freeze({
        call,
        app: Object.freeze({ info: () => call('app.info') }),
        commands: Object.freeze({ register(id, handler) { commands[id] = handler; } }),
        selection: Object.freeze({ get: () => call('selection.get') }),
        items: Object.freeze({
          get: (list) => call('items.get', { ids: ids(list) }),
          update: (list, changes) => call('items.update', Object.assign({}, changes, { ids: ids(list) })),
          path: (id) => call('items.path', { id }),
          add: (options) => call('items.add', options),
        }),
        folders: Object.freeze({ list: () => call('folders.list') }),
        net: Object.freeze({ fetch: (url, options) => call('net.fetch', Object.assign({}, options, { url })) }),
        storage: Object.freeze({
          get: (key) => call('storage.get', { key }),
          set: (key, value) => call('storage.set', { key, value }),
        }),
        ui: Object.freeze({
          notify: (title, message) => call('ui.notify', { title, message }),
          progress: (done, total, message) => call('ui.progress', { done, total, message }).then((r) => r.cancelled),
          showPanel(schema, onAction) {
            const id = schema.id || 'panel-' + (++panelCounter);
            if (onAction) panelHandlers[id] = onAction;
            return call('ui.showPanel', Object.assign({}, schema, { id }));
          },
          updatePanel: (id, schema) => call('ui.showPanel', Object.assign({}, schema, { id })),
          closePanel(id) { delete panelHandlers[id]; return call('ui.closePanel', { id }); },
        }),
        on(event, handler) { (listeners[event] = listeners[event] || []).push(handler); },
      });
      Object.defineProperty(global, 'refbin', { value: refbin, enumerable: true });
      global.__refbinRun = function (id, contextJSON) {
        const handler = commands[id];
        if (!handler) return Promise.reject(new Error('Command "' + id + '" is not registered.'));
        const context = JSON.parse(contextJSON);
        return Promise.resolve()
          .then(() => handler(context))
          .then((value) => JSON.stringify(value === undefined ? null : value));
      };
      global.__refbinDeliver = function (event, payloadJSON) {
        const payload = JSON.parse(payloadJSON);
        const tasks = [];
        if (event === 'ui.action' || event === 'ui.closed') {
          const handler = panelHandlers[payload.panel];
          if (handler) {
            const action = event === 'ui.closed' ? 'close' : payload.action;
            tasks.push(Promise.resolve().then(() => handler(action, payload.values || {}, payload)));
          }
          if (event === 'ui.closed') delete panelHandlers[payload.panel];
        }
        (listeners[event] || []).forEach((handler) => tasks.push(Promise.resolve().then(() => handler(payload))));
        return Promise.all(tasks).then(() => 'null');
      };
    })(this);
    """#
}

/// Runs a closure at most once.
final class Once<T>: @unchecked Sendable {
    private var body: ((T) -> Void)?
    private let lock = NSLock()

    init(_ body: @escaping (T) -> Void) { self.body = body }

    func callAsFunction(_ value: T) {
        let body = lock.withLock { () -> ((T) -> Void)? in
            defer { self.body = nil }
            return self.body
        }
        body?(value)
    }
}

/// Moves a non-Sendable value across a boundary the caller guarantees is safe (here: the JS queue).
struct Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
