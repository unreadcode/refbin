import AppKit
import Observation
import RefbinCore
import SwiftUI

/// Checks GitHub Releases for a newer Refbin, downloads and verifies it, and hands it to
/// `UpdateInstaller`. Drives the Software Update window (`UpdateView`).
@MainActor
@Observable
final class UpdateController {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(latest: SemanticVersion?)
        case noReleases
        case available
        case downloading(received: Int64, expected: Int64)
        case verifying
        case readyToInstall
        case installing
        case failed(String)

        /// Work is under way that must not be interrupted by a new check.
        var isBusy: Bool {
            switch self {
            case .downloading, .verifying, .installing: true
            default: false
            }
        }
    }

    static let automaticChecksKey = "automaticallyChecksForUpdates"
    static let lastCheckKey = "lastUpdateCheck"
    static let skippedVersionKey = "skippedUpdateVersion"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    private(set) var phase: Phase = .idle
    private(set) var release: GitHubRelease?
    private(set) var availableVersion: SemanticVersion?
    private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: UpdateController.lastCheckKey) as? Date
    /// Brings the Software Update window forward; set by the main window, which has `openWindow`.
    @ObservationIgnored var presentWindow: (() -> Void)?

    var automaticallyChecks = UserDefaults.standard.bool(forKey: UpdateController.automaticChecksKey) {
        didSet {
            UserDefaults.standard.set(automaticallyChecks, forKey: Self.automaticChecksKey)
            if automaticallyChecks { checkIfDue() }
        }
    }

    let currentVersion: String
    @ObservationIgnored private let checker: UpdateChecker
    @ObservationIgnored private let installer: UpdateInstaller
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var scheduler: Task<Void, Never>?
    @ObservationIgnored private var staged: UpdateInstaller.StagedUpdate?
    @ObservationIgnored private var workDirectory: URL?

    init(bundle: Bundle = .main, checker: UpdateChecker = UpdateChecker()) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        #if DEBUG
        // Try the update window against a local fixture: REFBIN_UPDATE_FEED=http://127.0.0.1:8765/latest.json
        if let feed = ProcessInfo.processInfo.environment["REFBIN_UPDATE_FEED"].flatMap(URL.init(string:)) {
            self.checker = UpdateChecker(url: feed)
        } else {
            self.checker = checker
        }
        #else
        self.checker = checker
        #endif
        installer = UpdateInstaller(currentApp: bundle.bundleURL, bundleIdentifier: bundle.bundleIdentifier ?? "org.refbin.Refbin")
    }

    /// Why this copy can't update itself in place (shown before downloading).
    var installLocationProblem: InstallLocationProblem? {
        UpdateInstaller.installLocationProblem(for: installer.currentApp)
    }

    /// The disk image to download, if the release has one for this Mac.
    var diskImage: GitHubRelease.Asset? { release?.diskImage() }

    // MARK: Checking

    /// Starts the automatic checks: one now if the last was more than a day ago, then hourly
    /// re-evaluation. Also removes files left by abandoned updates.
    func start() {
        UpdateInstaller.removeLeftovers()
        guard scheduler == nil else { return }
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkIfDue()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    private func checkIfDue() {
        guard automaticallyChecks, !phase.isBusy, phase != .checking, phase != .available, phase != .readyToInstall else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.checkInterval { return }
        checkForUpdates(userInitiated: false)
    }

    /// Asks GitHub for the latest release. A check the user started reports every outcome; an
    /// automatic one only speaks up for a new version that was not skipped.
    func checkForUpdates(userInitiated: Bool) {
        if userInitiated { presentWindow?() }
        guard !phase.isBusy, phase != .checking else { return }
        if !userInitiated, phase == .available || phase == .readyToInstall { return }
        phase = .checking
        work = Task { [checker, currentVersion] in
            do {
                let result = try await checker.check(currentVersion: currentVersion)
                lastCheck = Date()
                UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
                switch result {
                case let .available(release, version):
                    let skipped = UserDefaults.standard.string(forKey: Self.skippedVersionKey).flatMap(SemanticVersion.init)
                    if !userInitiated, skipped == version {
                        phase = .idle
                        return
                    }
                    self.release = release
                    availableVersion = version
                    phase = .available
                    if !userInitiated { presentWindow?() }
                case let .upToDate(latest):
                    phase = userInitiated ? .upToDate(latest: latest) : .idle
                case .noReleases:
                    phase = userInitiated ? .noReleases : .idle
                }
            } catch {
                phase = userInitiated && !Task.isCancelled ? .failed(Self.message(for: error)) : .idle
            }
        }
    }

    // MARK: Downloading and installing

    /// Downloads the disk image (and its checksum, when published), verifies both and stages
    /// the new app. Falls back to the release page when there is nothing to install here.
    func downloadUpdate() {
        guard let release, let version = availableVersion, let image = release.diskImage(), installLocationProblem == nil else {
            openReleasePage()
            return
        }
        guard !phase.isBusy else { return }
        phase = .downloading(received: 0, expected: image.size)
        let checksumAsset = release.checksumAsset(for: image)
        work = Task { [installer] in
            var directory: URL?
            do {
                let folder = try UpdateInstaller.makeWorkDirectory()
                directory = folder
                workDirectory = folder

                // The checksum first: it is tiny, and a release without a readable one is refused
                // before the large download when one is listed.
                var expected: String?
                if let checksumAsset {
                    let text = try await Self.fetchText(checksumAsset.downloadURL)
                    guard let hash = Checksum.expectedSHA256(in: text, for: image.name) else { throw UpdateError.checksumUnreadable }
                    expected = hash
                }

                let destination = folder.appendingPathComponent(image.name)
                let file = try await UpdateDownloader().download(image.downloadURL, to: destination) { received, total in
                    Task { @MainActor in
                        guard case .downloading = self.phase else { return }
                        self.phase = .downloading(received: received, expected: total > 0 ? total : image.size)
                    }
                }
                try Task.checkCancellation()

                phase = .verifying
                let staged = try await Task.detached {
                    if let expected { try Checksum.verify(file, expected: expected) }
                    let staged = try await installer.stage(diskImage: file, expectedVersion: version, workDirectory: folder)
                    try? FileManager.default.removeItem(at: file)
                    return staged
                }.value
                try Task.checkCancellation()
                self.staged = staged
                phase = .readyToInstall
            } catch {
                if let directory { try? FileManager.default.removeItem(at: directory) }
                workDirectory = nil
                phase = error is CancellationError ? .available : .failed(Self.message(for: error))
            }
        }
    }

    func cancelDownload() {
        work?.cancel()
    }

    /// Quits Refbin; a helper swaps in the staged copy and reopens it.
    func installAndRelaunch() {
        guard let staged else { return }
        do {
            try installer.launchReplacement(with: staged)
            phase = .installing
            NSApp.terminate(nil)
        } catch {
            phase = .failed(Self.message(for: error))
            presentWindow?()
        }
    }

    /// Automatic checks stay quiet about this version from now on.
    func skipThisVersion() {
        if let availableVersion {
            UserDefaults.standard.set(availableVersion.description, forKey: Self.skippedVersionKey)
        }
        dismiss()
    }

    /// Forgets the outcome of the last check (closing the window, "Remind Me Later"). Closing
    /// the window also stops a check or download in progress.
    func dismiss() {
        work?.cancel()
        if !phase.isBusy, phase != .readyToInstall { phase = .idle }
    }

    func openReleasePage() {
        let url = release?.pageURL ?? URL(string: "https://github.com/unreadcode/Refbin/releases")!
        NSWorkspace.shared.open(url)
    }

    // MARK: Helpers

    private static func fetchText(_ url: URL) async throws -> String {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw UpdateError.downloadFailed(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    private static func message(for error: any Error) -> String {
        if let error = error as? UpdateError { return error.localizedDescription }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut, .dnsLookupFailed:
                return String(localized: "Refbin couldn’t reach GitHub. Check your internet connection and try again.")
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
