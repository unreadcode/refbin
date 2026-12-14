import Foundation
import Testing
@testable import RefbinCore

// MARK: - Semantic versions

@Suite("Semantic versions")
struct SemanticVersionTests {
    @Test func parsesTagsAndShortForms() throws {
        #expect(SemanticVersion("1.2.3") == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(SemanticVersion("v1.2.3") == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(SemanticVersion("V1.2.3") == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(SemanticVersion(" v2.0 ") == SemanticVersion(major: 2))
        #expect(SemanticVersion("3") == SemanticVersion(major: 3))
        let full = try #require(SemanticVersion("v1.0.0-beta.2+exp.sha.5114f85"))
        #expect(full.prerelease == ["beta", "2"])
        #expect(full.buildMetadata == "exp.sha.5114f85")
        #expect(full.isPrerelease)
        #expect(full.description == "1.0.0-beta.2+exp.sha.5114f85")
        #expect(SemanticVersion("v1.0.0")?.description == "1.0.0")
    }

    @Test(arguments: ["", "v", "1.2.3.4", "1.x", "1..2", "1.0.0-", "1.0.0+", "1.0.0-beta..1", "1.0.0-01", "latest", "-1.0", "1.0.0-β"])
    func rejectsInvalidVersions(_ text: String) {
        #expect(SemanticVersion(text) == nil)
    }

    @Test func ordersBySemVerPrecedence() throws {
        // The example from semver.org, section 11.
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                       "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.9.0", "1.10.0", "2.0.0"]
        let versions = try ordered.map { try #require(SemanticVersion($0)) }
        for (lower, higher) in zip(versions, versions.dropFirst()) {
            #expect(lower < higher, "\(lower) < \(higher)")
            #expect(!(higher < lower))
        }
        #expect(versions.shuffled().sorted() == versions)
    }

    @Test func ignoresBuildMetadataAndPrefix() {
        #expect(SemanticVersion("v1.0.0+1") == SemanticVersion("1.0.0+2"))
        #expect(!(SemanticVersion("1.0.0+1")! < SemanticVersion("1.0.0+2")!))
        #expect(SemanticVersion("1.0") == SemanticVersion("v1.0.0"))
        #expect(Set([SemanticVersion("1.0.0")!, SemanticVersion("v1.0.0+9")!]).count == 1)
    }
}

// MARK: - GitHub Release JSON

@Suite("GitHub Release JSON")
struct GitHubReleaseTests {
    static let json = #"""
    {
      "url": "https://api.github.com/repos/unreadcode/Refbin/releases/1",
      "html_url": "https://github.com/unreadcode/Refbin/releases/tag/v1.1.0",
      "id": 1,
      "tag_name": "v1.1.0",
      "target_commitish": "main",
      "name": "Refbin 1.1.0",
      "draft": false,
      "prerelease": false,
      "created_at": "2027-01-10T08:00:00Z",
      "published_at": "2027-01-10T09:30:00Z",
      "author": { "login": "unreadcode", "id": 2 },
      "assets": [
        {
          "name": "Refbin-1.1.0-x86_64.dmg",
          "content_type": "application/x-apple-diskimage",
          "size": 1000,
          "browser_download_url": "https://github.com/unreadcode/Refbin/releases/download/v1.1.0/Refbin-1.1.0-x86_64.dmg"
        },
        {
          "name": "Refbin-1.1.0-arm64.dmg",
          "content_type": "application/x-apple-diskimage",
          "size": 48234567,
          "download_count": 3,
          "browser_download_url": "https://github.com/unreadcode/Refbin/releases/download/v1.1.0/Refbin-1.1.0-arm64.dmg"
        },
        {
          "name": "Refbin-1.1.0-arm64.dmg.sha256",
          "content_type": "text/plain",
          "size": 89,
          "browser_download_url": "https://github.com/unreadcode/Refbin/releases/download/v1.1.0/Refbin-1.1.0-arm64.dmg.sha256"
        }
      ],
      "body": "### Added\n\n- Something new.\n"
    }
    """#

    @Test func decodesTheFieldsTheUpdaterUses() throws {
        let release = try GitHubRelease.decode(Data(Self.json.utf8))
        #expect(release.tagName == "v1.1.0")
        #expect(release.name == "Refbin 1.1.0")
        #expect(release.version == SemanticVersion(major: 1, minor: 1))
        #expect(release.pageURL.absoluteString == "https://github.com/unreadcode/Refbin/releases/tag/v1.1.0")
        #expect(!release.isDraft && !release.isPrerelease)
        #expect(release.body == "### Added\n\n- Something new.\n")
        #expect(release.publishedAt == ISO8601DateFormatter().date(from: "2027-01-10T09:30:00Z"))
        #expect(release.assets.count == 3)
    }

    @Test func picksTheAppleSiliconDiskImageAndItsChecksum() throws {
        let release = try GitHubRelease.decode(Data(Self.json.utf8))
        let dmg = try #require(release.diskImage())
        #expect(dmg.name == "Refbin-1.1.0-arm64.dmg")
        #expect(dmg.size == 48_234_567)
        #expect(release.checksumAsset(for: dmg)?.name == "Refbin-1.1.0-arm64.dmg.sha256")
        #expect(release.diskImage(architecture: "x86_64")?.name == "Refbin-1.1.0-x86_64.dmg")
    }

    @Test func toleratesMissingOptionalFields() throws {
        let minimal = #"{"tag_name": "v2.0.0", "html_url": "https://github.com/unreadcode/Refbin/releases/tag/v2.0.0", "body": null, "published_at": null}"#
        let release = try GitHubRelease.decode(Data(minimal.utf8))
        #expect(release.body == nil)
        #expect(release.assets.isEmpty)
        #expect(release.diskImage() == nil)
        #expect(release.publishedAt == nil)
    }

    @Test func rejectsJSONWithoutATag() {
        #expect(throws: (any Error).self) { try GitHubRelease.decode(Data(#"{"message": "Not Found"}"#.utf8)) }
    }
}

// MARK: - Checking for updates

@Suite("Update checker")
struct UpdateCheckerTests {
    private static func checker(status: Int, body: String, headers: [String: String] = [:],
                                seen: RequestLog? = nil) -> UpdateChecker {
        UpdateChecker { request in
            seen?.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }

    @Test func reportsANewerRelease() async throws {
        let log = RequestLog()
        let result = try await Self.checker(status: 200, body: GitHubReleaseTests.json, seen: log).check(currentVersion: "1.0.0")
        guard case let .available(release, version) = result else {
            Issue.record("expected an update, got \(result)")
            return
        }
        #expect(version == SemanticVersion("1.1.0"))
        #expect(release.diskImage()?.name == "Refbin-1.1.0-arm64.dmg")

        let request = try #require(log.requests.first)
        #expect(request.url == UpdateChecker.latestReleaseURL)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Refbin/1.0.0")
    }

    @Test(arguments: ["1.1.0", "v1.1.0", "1.2.0", "2.0.0-beta.1"])
    func isUpToDateWhenTheReleaseIsNotNewer(_ current: String) async throws {
        let result = try await Self.checker(status: 200, body: GitHubReleaseTests.json).check(currentVersion: current)
        #expect(result == .upToDate(latest: SemanticVersion("1.1.0")))
    }

    @Test func treatsAPrereleaseOfTheSameVersionAsOlder() async throws {
        let result = try await Self.checker(status: 200, body: GitHubReleaseTests.json).check(currentVersion: "1.1.0-rc.2")
        guard case let .available(_, version) = result else {
            Issue.record("expected 1.1.0 to update 1.1.0-rc.2, got \(result)")
            return
        }
        #expect(version == SemanticVersion("1.1.0"))
    }

    @Test func ignoresDraftsPrereleasesAndOddTags() {
        let url = URL(string: "https://github.com/unreadcode/Refbin/releases")!
        let current = SemanticVersion(major: 1)
        #expect(UpdateChecker.compare(GitHubRelease(tagName: "v9.0.0", pageURL: url, isDraft: true), with: current) == .upToDate(latest: nil))
        #expect(UpdateChecker.compare(GitHubRelease(tagName: "v9.0.0", pageURL: url, isPrerelease: true), with: current) == .upToDate(latest: nil))
        #expect(UpdateChecker.compare(GitHubRelease(tagName: "nightly", pageURL: url), with: current) == .upToDate(latest: nil))
    }

    @Test func reportsNoReleasesOn404() async throws {
        let result = try await Self.checker(status: 404, body: #"{"message": "Not Found"}"#).check(currentVersion: "1.0.0")
        #expect(result == .noReleases)
    }

    @Test func reportsRateLimits() async throws {
        await #expect(throws: UpdateError.rateLimited) {
            try await Self.checker(status: 403, body: "{}", headers: ["X-RateLimit-Remaining": "0"]).check(currentVersion: "1.0.0")
        }
        await #expect(throws: UpdateError.rateLimited) {
            try await Self.checker(status: 429, body: "{}").check(currentVersion: "1.0.0")
        }
        await #expect(throws: UpdateError.server(status: 403)) {
            try await Self.checker(status: 403, body: "{}").check(currentVersion: "1.0.0")
        }
    }

    @Test func reportsServerErrorsAndBadJSON() async throws {
        await #expect(throws: UpdateError.server(status: 502)) {
            try await Self.checker(status: 502, body: "Bad gateway").check(currentVersion: "1.0.0")
        }
        await #expect(throws: UpdateError.unreadableResponse) {
            try await Self.checker(status: 200, body: "<html>").check(currentVersion: "1.0.0")
        }
        await #expect(throws: UpdateError.invalidVersion("dev")) {
            try await Self.checker(status: 200, body: GitHubReleaseTests.json).check(currentVersion: "dev")
        }
    }
}

final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { stored } }
    func append(_ request: URLRequest) { lock.withLock { stored.append(request) } }
}

// MARK: - Checksums

@Suite("Checksums")
struct ChecksumTests {
    static let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    static let other = String(repeating: "0", count: 64)

    @Test func readsShasumOutput() {
        #expect(Checksum.expectedSHA256(in: "\(Self.abc)  Refbin-1.0.0-arm64.dmg\n", for: "Refbin-1.0.0-arm64.dmg") == Self.abc)
        #expect(Checksum.expectedSHA256(in: "\(Self.abc.uppercased()) *Refbin-1.0.0-arm64.dmg", for: "Refbin-1.0.0-arm64.dmg") == Self.abc)
        #expect(Checksum.expectedSHA256(in: "\(Self.abc)  dist/Refbin-1.0.0-arm64.dmg", for: "Refbin-1.0.0-arm64.dmg") == Self.abc)
        #expect(Checksum.expectedSHA256(in: "\(Self.abc)\n", for: "anything.dmg") == Self.abc)
        let several = "# checksums\n\(Self.other)  Refbin-1.0.0-x86_64.dmg\n\(Self.abc)  Refbin-1.0.0-arm64.dmg\n"
        #expect(Checksum.expectedSHA256(in: several, for: "Refbin-1.0.0-arm64.dmg") == Self.abc)
    }

    @Test func refusesChecksumsForOtherFilesOrMalformedOnes() {
        #expect(Checksum.expectedSHA256(in: "\(Self.abc)  Refbin-0.9.0-arm64.dmg", for: "Refbin-1.0.0-arm64.dmg") == nil)
        #expect(Checksum.expectedSHA256(in: "abc123  Refbin-1.0.0-arm64.dmg", for: "Refbin-1.0.0-arm64.dmg") == nil)
        #expect(Checksum.expectedSHA256(in: "", for: "Refbin-1.0.0-arm64.dmg") == nil)
        #expect(Checksum.expectedSHA256(in: "<html>Not Found</html>", for: "Refbin-1.0.0-arm64.dmg") == nil)
    }

    @Test func hashesAndVerifiesFiles() throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)
        #expect(try Checksum.sha256(of: file) == Self.abc)
        try Checksum.verify(file, expected: Self.abc.uppercased())
        #expect(throws: UpdateError.checksumMismatch(expected: Self.other, actual: Self.abc)) {
            try Checksum.verify(file, expected: Self.other)
        }

        // Larger than one read chunk.
        let big = directory.url.appendingPathComponent("big.bin")
        try Data(repeating: 0x61, count: 3 << 20).write(to: big)
        #expect(try Checksum.sha256(of: big) == Checksum.sha256(of: big))
        #expect(try Checksum.sha256(of: big).count == 64)
    }
}

// MARK: - Release notes

@Suite("Release notes")
struct ReleaseNotesTests {
    @Test func splitsChangelogMarkdownIntoBlocks() {
        let markdown = """
        The first public release.
        Second line of the paragraph.

        ### Added

        #### Libraries
        - Mount any folder: nothing is
          copied or moved.
        - **Bold** and `code`.
          - Nested item.
        1. Numbered.

        ---
        ```sh
        shasum -a 256 -c Refbin.dmg.sha256
        ```
        """
        #expect(ReleaseNotesBlock.parse(markdown) == [
            .paragraph("The first public release. Second line of the paragraph."),
            .heading(level: 3, text: "Added"),
            .heading(level: 4, text: "Libraries"),
            .listItem(marker: "•", depth: 0, text: "Mount any folder: nothing is copied or moved."),
            .listItem(marker: "•", depth: 0, text: "**Bold** and `code`."),
            .listItem(marker: "•", depth: 1, text: "Nested item."),
            .listItem(marker: "1.", depth: 0, text: "Numbered."),
            .rule,
            .code("shasum -a 256 -c Refbin.dmg.sha256"),
        ])
    }

    @Test func joinsWrappedChineseLinesWithoutASpace() {
        let markdown = """
        Refbin 的第一个公开版本：一个原生的 Mac 素材库，
        需要 macOS 14。

        - 标签、评分和备注
          会跟着文件走，即使 Refbin
          没有运行。
        """
        #expect(ReleaseNotesBlock.parse(markdown) == [
            .paragraph("Refbin 的第一个公开版本：一个原生的 Mac 素材库，需要 macOS 14。"),
            .listItem(marker: "•", depth: 0, text: "标签、评分和备注会跟着文件走，即使 Refbin 没有运行。"),
        ])
    }

    @Test func handlesEmptyAndUnterminatedInput() {
        #expect(ReleaseNotesBlock.parse("").isEmpty)
        #expect(ReleaseNotesBlock.parse("#NoSpace\r\n```\nopen") == [.paragraph("#NoSpace"), .code("open")])
    }
}

// MARK: - Installing

@Suite("Update installer")
struct UpdateInstallerTests {
    @Test func acceptsOnlyTheSameDeveloper() {
        #expect(UpdateInstaller.acceptsSigner(current: "ABCDE12345", candidate: "ABCDE12345"))
        #expect(!UpdateInstaller.acceptsSigner(current: "ABCDE12345", candidate: "ZZZZZ99999"))
        #expect(!UpdateInstaller.acceptsSigner(current: "ABCDE12345", candidate: nil))
        // Ad-hoc signed local builds have no team to compare.
        #expect(UpdateInstaller.acceptsSigner(current: nil, candidate: "ABCDE12345"))
        #expect(UpdateInstaller.acceptsSigner(current: nil, candidate: nil))
    }

    @Test func findsWhereTheAppCannotBeReplaced() throws {
        let directory = try TemporaryDirectory()
        let folder = try directory.makeDirectory("Apps")
        let app = try directory.makeDirectory("Apps/Refbin.app")
        #expect(UpdateInstaller.installLocationProblem(for: app) == nil)

        let translocated = URL(fileURLWithPath: "/private/var/folders/xy/T/AppTranslocation/1234/d/Refbin.app")
        #expect(UpdateInstaller.installLocationProblem(for: translocated) == .translocated)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(UpdateInstaller.installLocationProblem(for: app) == .notWritable(folder: folder.path))
    }

    @Test func verifiesBundleVersionAndSignature() throws {
        // A signed app that is always present, standing in for a downloaded update.
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let bundle = try #require(Bundle(url: calculator))
        let identifier = try #require(bundle.bundleIdentifier)
        let versionString = try #require(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let version = try #require(SemanticVersion(versionString))

        let installer = UpdateInstaller(currentApp: calculator, bundleIdentifier: identifier)
        try installer.verify(calculator, expectedVersion: version)
        #expect(throws: UpdateError.wrongVersion(expected: "999.0.0", found: versionString)) {
            try installer.verify(calculator, expectedVersion: SemanticVersion(major: 999))
        }
        #expect(throws: UpdateError.wrongBundleIdentifier(identifier)) {
            try UpdateInstaller(currentApp: calculator, bundleIdentifier: "org.refbin.Refbin").verify(calculator, expectedVersion: version)
        }
        #expect(UpdateInstaller.signature(of: calculator)?.isValid == true)
    }

    @Test func rejectsAnUnsignedOrTamperedApp() throws {
        let directory = try TemporaryDirectory()
        let app = try directory.makeDirectory("Fake.app/Contents/MacOS")
            .deletingLastPathComponent().deletingLastPathComponent()
        let plist: [String: Any] = ["CFBundleIdentifier": "org.refbin.Refbin", "CFBundleShortVersionString": "1.1.0",
                                    "CFBundleExecutable": "Fake", "CFBundlePackageType": "APPL"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Fake"))

        let installer = UpdateInstaller(currentApp: app, bundleIdentifier: "org.refbin.Refbin")
        #expect(throws: UpdateError.invalidSignature) {
            try installer.verify(app, expectedVersion: SemanticVersion(major: 1, minor: 1))
        }
    }

    @Test func installScriptReplacesTheAppOnceTheOldProcessHasQuit() throws {
        let directory = try TemporaryDirectory()
        let work = try directory.makeDirectory("work")
        let staged = try directory.makeDirectory("work/Refbin.app/Contents")
        try Data("new".utf8).write(to: staged.appendingPathComponent("version"))
        let target = try directory.makeDirectory("Applications/Refbin.app/Contents")
        try Data("old".utf8).write(to: target.appendingPathComponent("version"))
        let targetApp = target.deletingLastPathComponent()

        let status = try runInstallScript(pid: exitedProcessID(), staged: staged.deletingLastPathComponent(), target: targetApp, work: work)
        #expect(status == 0)
        #expect(try String(contentsOf: targetApp.appendingPathComponent("Contents/version"), encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: work.path), "temporary files are removed")
    }

    @Test func installScriptPutsTheOldAppBackWhenTheCopyFails() throws {
        let directory = try TemporaryDirectory()
        let work = try directory.makeDirectory("work")
        let target = try directory.makeDirectory("Applications/Refbin.app/Contents")
        try Data("old".utf8).write(to: target.appendingPathComponent("version"))
        let targetApp = target.deletingLastPathComponent()
        let missing = work.appendingPathComponent("Missing.app")

        let status = try runInstallScript(pid: exitedProcessID(), staged: missing, target: targetApp, work: work)
        #expect(status == 1)
        #expect(try String(contentsOf: targetApp.appendingPathComponent("Contents/version"), encoding: .utf8) == "old")
    }

    @Test func installScriptWaitsForTheRunningProcess() throws {
        let directory = try TemporaryDirectory()
        let work = try directory.makeDirectory("work")
        let staged = try directory.makeDirectory("work/Refbin.app")
        try Data("new".utf8).write(to: staged.appendingPathComponent("version"))
        let target = try directory.makeDirectory("Applications/Refbin.app")
        try Data("old".utf8).write(to: target.appendingPathComponent("version"))

        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["1"]
        try sleeper.run()
        let started = Date()
        let status = try runInstallScript(pid: sleeper.processIdentifier, staged: staged, target: target, work: work)
        #expect(status == 0)
        #expect(Date().timeIntervalSince(started) >= 0.8, "the swap waits until the process has exited")
        #expect(try String(contentsOf: target.appendingPathComponent("version"), encoding: .utf8) == "new")
    }

    private func exitedProcessID() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    private func runInstallScript(pid: Int32, staged: URL, target: URL, work: URL) throws -> Int32 {
        let script = work.deletingLastPathComponent().appendingPathComponent("install-update.sh")
        try UpdateInstaller.installScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Relaunch is off: tests must not open anything.
        process.arguments = [script.path, String(pid), staged.path, target.path, work.path, "0"]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

// MARK: - Downloads

@Suite("Update downloader")
struct UpdateDownloaderTests {
    @Test func downloadsAFileAndReportsProgress() async throws {
        let directory = try TemporaryDirectory()
        let source = directory.url.appendingPathComponent("source.dmg")
        try Data(repeating: 7, count: 256 * 1024).write(to: source)
        let destination = directory.url.appendingPathComponent("download.dmg")

        let reports = RequestLogCounter()
        let result = try await UpdateDownloader().download(source, to: destination) { received, _ in reports.record(received) }
        #expect(result == destination)
        #expect(try Data(contentsOf: destination) == Data(contentsOf: source))
        #expect(reports.last == 256 * 1024)
    }
}

final class RequestLogCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0
    var last: Int64 { lock.withLock { value } }
    func record(_ received: Int64) { lock.withLock { value = received } }
}

// MARK: - CHANGELOG.md

@Suite("CHANGELOG release notes script")
struct ChangelogScriptTests {
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // RefbinCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // RefbinCore
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent()
    static let script = repositoryRoot.appendingPathComponent("scripts/changelog_section.sh")

    static let changelog = """
    # Changelog

    ## [Unreleased]

    ## [1.1.0] - 2027-01-10

    ### Fixed

    - Something.

    ## [1.0.0] - 2026-12-14

    The first release.

    ### Added
    - Everything.

    [Unreleased]: https://github.com/unreadcode/Refbin/compare/v1.1.0...HEAD
    [1.1.0]: https://github.com/unreadcode/Refbin/compare/v1.0.0...v1.1.0
    [1.0.0]: https://github.com/unreadcode/Refbin/releases/tag/v1.0.0
    """

    private func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func extractsOneVersionWithOrWithoutV() throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("CHANGELOG.md")
        try Self.changelog.write(to: file, atomically: true, encoding: .utf8)

        let newer = try run(["v1.1.0", file.path])
        #expect(newer.status == 0)
        #expect(newer.output == "### Fixed\n\n- Something.\n")

        // The last section stops before the link references.
        let first = try run(["1.0.0", file.path])
        #expect(first.status == 0)
        #expect(first.output == "The first release.\n\n### Added\n- Everything.\n")
    }

    @Test func failsForMissingOrEmptySections() throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("CHANGELOG.md")
        try Self.changelog.write(to: file, atomically: true, encoding: .utf8)
        #expect(try run(["2.0.0", file.path]).status == 1)
        #expect(try run(["Unreleased", file.path]).status == 1)
        // "1.0" must not match "1.0.0".
        #expect(try run(["1.0", file.path]).status == 1)
        #expect(try run([]).status == 2)
    }

    @Test func theProjectVersionHasReleaseNotes() throws {
        let project = try String(contentsOf: Self.repositoryRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let line = try #require(project.split(separator: "\n").first { $0.contains("CFBundleShortVersionString:") })
        let version = line.split(separator: "\"")[1]
        let result = try run([String(version)])
        #expect(result.status == 0, "CHANGELOG.md needs a ## [\(version)] section")
        #expect(result.output.contains("### "))

        // Chinese first, then English after a rule: both show in the update window.
        let blocks = ReleaseNotesBlock.parse(result.output)
        let rule = try #require(blocks.firstIndex(of: .rule), "the English and Chinese notes are separated by ---")
        let hasChinese: (ReleaseNotesBlock) -> Bool = { block in
            let text: String
            switch block {
            case let .heading(_, value), let .listItem(_, _, value), let .paragraph(value), let .code(value): text = value
            case .rule: return false
            }
            return text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
        // Mostly Chinese ("#### App" is the same in both languages).
        let chinese = blocks[..<rule].filter(hasChinese).count
        #expect(blocks.first.map(hasChinese) == true && chinese * 10 >= rule * 9, "the Chinese notes come first")
        #expect(!blocks[rule...].contains(where: hasChinese), "English notes follow")
        #expect(blocks.filter { if case .heading = $0 { true } else { false } }.count >= 4)
    }
}

// MARK: - Staging a real disk image (opt-in)

/// `REFBIN_UPDATE_DMG=dist/Refbin-1.0.0-arm64.dmg swift test --package-path Packages/RefbinCore --filter UpdateStagingTests`
/// mounts a DMG built by scripts/package_dmg.sh, copies Refbin out of it and verifies it,
/// as the in-app updater does. Off by default: it needs a built disk image.
@Suite("Staging a real disk image", .enabled(if: ProcessInfo.processInfo.environment["REFBIN_UPDATE_DMG"] != nil))
struct UpdateStagingTests {
    @Test func stagesAndVerifiesThePackagedApp() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["REFBIN_UPDATE_DMG"])
        let dmg = URL(fileURLWithPath: path, relativeTo: ChangelogScriptTests.repositoryRoot).standardizedFileURL
        let checksumFile = dmg.appendingPathExtension("sha256")
        if let text = try? String(contentsOf: checksumFile, encoding: .utf8) {
            let expected = try #require(Checksum.expectedSHA256(in: text, for: dmg.lastPathComponent))
            try Checksum.verify(dmg, expected: expected)
        }
        let version = try #require(dmg.lastPathComponent.split(separator: "-").dropFirst().first.flatMap { SemanticVersion(String($0)) })

        let directory = try TemporaryDirectory()
        // The "running" copy is the staged app itself: same team (or both ad-hoc signed).
        let installer = UpdateInstaller(currentApp: directory.url.appendingPathComponent("Refbin.app"), bundleIdentifier: "org.refbin.Refbin")
        let staged = try await installer.stage(diskImage: dmg, expectedVersion: version, workDirectory: directory.url)
        #expect(staged.version == version)
        #expect(Bundle(url: staged.app)?.bundleIdentifier == "org.refbin.Refbin")
        #expect(UpdateInstaller.signature(of: staged.app)?.isValid == true)
        let quarantine = UpdateInstaller.run("/usr/bin/xattr", ["-p", "com.apple.quarantine", staged.app.path])
        #expect(quarantine.status != 0, "the quarantine attribute is removed")
        let mounts = UpdateInstaller.run("/sbin/mount", []).output
        let mountPoint = directory.url.appendingPathComponent("mount").resolvingSymlinksInPath().path
        #expect(!mounts.contains(mountPoint) && !mounts.contains(directory.url.lastPathComponent), "the disk image is detached")

        #expect(throws: UpdateError.wrongVersion(expected: "99.0.0", found: version.description)) {
            try installer.verify(staged.app, expectedVersion: SemanticVersion(major: 99))
        }
    }
}
