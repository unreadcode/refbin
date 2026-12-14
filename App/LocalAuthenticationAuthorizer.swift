import AppKit
import LocalAuthentication
import RefbinCore

/// Confirms permanent deletions requested through the Local REST API (and so by refbin-mcp)
/// with Touch ID or the Mac's login password.
///
/// - The prompt always comes from Refbin.app, never from the headless refbin-mcp process.
/// - Every request gets a brand-new `LAContext` with no reuse window, so an earlier success
///   never approves a later deletion.
/// - Prompts are shown one at a time; each times out after 45 seconds, which counts as a refusal.
final class LocalAuthenticationAuthorizer: DeletionAuthorizer {
    static let timeout: Duration = .seconds(45)

    private let gate = PromptGate()

    func authorize(_ request: DeletionRequest) async -> DeletionAuthorization {
        await gate.serialize {
            await Self.prompt(for: request)
        }
    }

    @MainActor
    private static func prompt(for request: DeletionRequest) async -> DeletionAuthorization {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedCancelTitle = String(localized: "Don’t Delete")
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable(error?.localizedDescription ?? String(localized: "Authentication is not available."))
        }

        // Bring Refbin forward so the prompt is not hidden behind a terminal or an editor.
        NSApp.activate()
        let reason = Self.reason(for: request)
        let box = ContextBox(context)
        return await withTaskGroup(of: DeletionAuthorization.self) { group in
            group.addTask {
                do {
                    return try await box.context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .approved : .denied
                } catch let error as LAError {
                    switch error.code {
                    case .passcodeNotSet, .notInteractive:
                        return .unavailable(error.localizedDescription)
                    default:
                        return .denied // cancelled, failed, invalidated by the timeout…
                    }
                } catch {
                    return .denied
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return Task.isCancelled ? .denied : .timedOut
            }
            let first = await group.next() ?? .denied
            // Dismisses the prompt if it is still open (timeout) and ends the other task.
            box.context.invalidate()
            group.cancelAll()
            return first
        }
    }

    /// Completes “Refbin is trying to …” in the system prompt.
    static func reason(for request: DeletionRequest) -> String {
        let separator = String(localized: ", ", comment: "Separates file names in a list")
        var names = request.sampleNames.joined(separator: separator)
        if request.count > request.sampleNames.count {
            names = String(localized: "\(names) and others")
        }
        switch (request.requester, request.count) {
        case (.aiAssistant, 1):
            return String(localized: "permanently delete “\(names)”, as an AI assistant requested. This can’t be undone.")
        case (.aiAssistant, _):
            return String(localized: "permanently delete \(request.count) files (\(names)), as an AI assistant requested. This can’t be undone.")
        case (.otherApp, 1):
            return String(localized: "permanently delete “\(names)”, as another app requested. This can’t be undone.")
        case (.otherApp, _):
            return String(localized: "permanently delete \(request.count) files (\(names)), as another app requested. This can’t be undone.")
        }
    }
}

/// Runs prompts one after another.
private actor PromptGate {
    private var tail: Task<Void, Never>?

    func serialize<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let previous = tail
        let task = Task { () -> T in
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}

/// `LAContext` is thread-safe for evaluate/invalidate but not marked Sendable.
private final class ContextBox: @unchecked Sendable {
    let context: LAContext
    init(_ context: LAContext) { self.context = context }
}
