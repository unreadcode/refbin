import Foundation
import Security

/// Installs a downloaded release over the running copy of Refbin.
///
/// `stage` mounts the disk image read-only and without showing it in Finder, copies the app out
/// with `ditto`, removes the quarantine attribute and checks the copy (bundle identifier, version,
/// code signature, developer). `launchReplacement` then starts a small script that waits for this
/// process to quit, swaps the app in place with `ditto` (putting the old copy back if that fails),
/// reopens it and deletes the temporary files.
public struct UpdateInstaller: Sendable {
    /// An app copied out of a disk image and verified, ready to replace the running one.
    public struct StagedUpdate: Equatable, Sendable {
        public let app: URL
        public let version: SemanticVersion
        /// Holds the download and the staged app; removed once the update is installed.
        public let workDirectory: URL
    }

    public let currentApp: URL
    public let bundleIdentifier: String

    public init(currentApp: URL = Bundle.main.bundleURL, bundleIdentifier: String) {
        self.currentApp = currentApp
        self.bundleIdentifier = bundleIdentifier
    }

    /// Prefix of the temporary folders updates are prepared in.
    public static let workDirectoryPrefix = "RefbinUpdate-"

    /// A new, empty folder for one update.
    public static func makeWorkDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(workDirectoryPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Deletes folders left by updates that were abandoned more than a day ago.
    public static func removeLeftovers(olderThan age: TimeInterval = 86_400) {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
        let entries = (try? fileManager.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(workDirectoryPrefix) {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > age {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    // MARK: Where the app is

    /// Why the app at `appURL` can't be replaced in place, or nil when it can.
    public static func installLocationProblem(for appURL: URL) -> InstallLocationProblem? {
        let path = appURL.standardizedFileURL.path
        if path.contains("/AppTranslocation/") { return .translocated }
        if let values = try? appURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]), values.volumeIsReadOnly == true {
            return .readOnlyVolume
        }
        let folder = appURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        guard fileManager.isWritableFile(atPath: folder.path), fileManager.isWritableFile(atPath: appURL.path) else {
            return .notWritable(folder: folder.path)
        }
        return nil
    }

    // MARK: Staging

    /// Copies the app out of `diskImage` into `workDirectory` and verifies it.
    public func stage(diskImage: URL, expectedVersion: SemanticVersion, workDirectory: URL) async throws -> StagedUpdate {
        let mountPoint = workDirectory.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let attach = Self.run("/usr/bin/hdiutil", [
            "attach", diskImage.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path,
        ])
        guard attach.status == 0 else { throw UpdateError.mountFailed }
        defer { Self.detach(mountPoint) }

        let contents = (try? FileManager.default.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)) ?? []
        let apps = contents.filter { $0.pathExtension == "app" }
        guard let source = apps.first(where: { Bundle(url: $0)?.bundleIdentifier == bundleIdentifier }) ?? apps.first else {
            throw UpdateError.appNotFound
        }

        let staged = workDirectory.appendingPathComponent(currentApp.lastPathComponent, isDirectory: true)
        try? FileManager.default.removeItem(at: staged)
        guard Self.run("/usr/bin/ditto", [source.path, staged.path]).status == 0 else { throw UpdateError.copyFailed }
        _ = Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", staged.path])

        try verify(staged, expectedVersion: expectedVersion)
        return StagedUpdate(app: staged, version: expectedVersion, workDirectory: workDirectory)
    }

    /// Checks that `app` is Refbin at `expectedVersion`, validly signed by the same developer as
    /// the running copy.
    public func verify(_ app: URL, expectedVersion: SemanticVersion) throws {
        guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier else { throw UpdateError.appNotFound }
        guard identifier == bundleIdentifier else { throw UpdateError.wrongBundleIdentifier(identifier) }
        let found = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        guard SemanticVersion(found) == expectedVersion else {
            throw UpdateError.wrongVersion(expected: expectedVersion.description, found: found)
        }
        guard let candidate = Self.signature(of: app), candidate.isValid else { throw UpdateError.invalidSignature }
        let current = Self.signature(of: currentApp)
        guard Self.acceptsSigner(current: current?.teamIdentifier, candidate: candidate.teamIdentifier) else {
            throw UpdateError.differentDeveloper
        }
    }

    /// A copy signed with a Developer ID only accepts updates from the same team. An ad-hoc signed
    /// copy (built locally) has no team to compare, so any validly signed update is accepted.
    public static func acceptsSigner(current: String?, candidate: String?) -> Bool {
        guard let current, !current.isEmpty else { return true }
        return candidate == current
    }

    struct Signature {
        let isValid: Bool
        let teamIdentifier: String?
    }

    static func signature(of app: URL) -> Signature? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let isValid = SecStaticCodeCheckValidity(staticCode, flags, nil) == errSecSuccess
        var information: CFDictionary?
        SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return Signature(isValid: isValid, teamIdentifier: team)
    }

    // MARK: Replacing the running app

    /// Starts the script that installs `staged` once process `processID` has quit. Quit the app
    /// right after calling this.
    public func launchReplacement(with staged: StagedUpdate, processID: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        if let problem = Self.installLocationProblem(for: currentApp) { throw UpdateError.cannotReplace(problem) }
        let script = staged.workDirectory.appendingPathComponent("install-update.sh")
        try Self.installScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(processID), staged.app.path, currentApp.path, staged.workDirectory.path, "1"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// `sh install-update.sh <pid> <staged app> <target app> <work dir> <relaunch: 1|0>`
    static let installScript = #"""
    #!/bin/sh
    # Written by Refbin's updater: replaces Refbin with a verified copy once it has quit.
    pid="$1" staged="$2" target="$3" work="$4" relaunch="${5:-1}"

    # Wait up to two minutes for the running copy to quit.
    tries=0
    while kill -0 "$pid" 2>/dev/null; do
        tries=$((tries + 1))
        [ "$tries" -gt 600 ] && exit 1
        sleep 0.2
    done

    backup="$work/previous.app"
    rm -rf "$backup"
    status=0
    if [ -e "$target" ] && ! mv "$target" "$backup"; then
        status=1
    elif ditto "$staged" "$target"; then
        xattr -dr com.apple.quarantine "$target" 2>/dev/null
    else
        status=1
        rm -rf "$target"
        [ -e "$backup" ] && mv "$backup" "$target"
    fi

    [ "$relaunch" = 1 ] && [ -e "$target" ] && open "$target"
    rm -rf "$work"
    exit "$status"
    """#

    // MARK: Helpers

    static func detach(_ mountPoint: URL) {
        if run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"]).status != 0 {
            _ = run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force", "-quiet"])
        }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, "\(error)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
