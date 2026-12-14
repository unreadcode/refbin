import Foundation

/// What a check for updates found.
public enum UpdateCheckResult: Equatable, Sendable {
    /// The latest release is not newer than the running version.
    case upToDate(latest: SemanticVersion?)
    /// A newer release.
    case available(GitHubRelease, version: SemanticVersion)
    /// The repository has no published release yet.
    case noReleases
}

/// Asks GitHub for the latest release of Refbin and compares it with the running version.
public struct UpdateChecker: Sendable {
    /// Performs one HTTP request. Replaced in tests so that nothing goes to the network.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/unreadcode/Refbin/releases/latest")!

    public let url: URL
    private let fetch: Fetch

    public init(url: URL = UpdateChecker.latestReleaseURL, fetch: @escaping Fetch = UpdateChecker.urlSessionFetch) {
        self.url = url
        self.fetch = fetch
    }

    /// - Parameter currentVersion: The running app's version, e.g. `CFBundleShortVersionString`.
    public func check(currentVersion: String) async throws -> UpdateCheckResult {
        guard let current = SemanticVersion(currentVersion) else {
            throw UpdateError.invalidVersion(currentVersion)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Refbin/\(current)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await fetch(request)
        switch response.statusCode {
        case 200..<300:
            break
        case 404:
            return .noReleases
        case 403, 429:
            if response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" || response.statusCode == 429 {
                throw UpdateError.rateLimited
            }
            throw UpdateError.server(status: response.statusCode)
        default:
            throw UpdateError.server(status: response.statusCode)
        }

        let release: GitHubRelease
        do {
            release = try GitHubRelease.decode(data)
        } catch {
            throw UpdateError.unreadableResponse
        }
        return Self.compare(release, with: current)
    }

    /// Whether `release` is an update for `current`. Drafts, pre-releases and tags that are not
    /// versions never are.
    public static func compare(_ release: GitHubRelease, with current: SemanticVersion) -> UpdateCheckResult {
        guard !release.isDraft, !release.isPrerelease, let latest = release.version else {
            return .upToDate(latest: nil)
        }
        return latest > current ? .available(release, version: latest) : .upToDate(latest: latest)
    }

    public static let urlSessionFetch: Fetch = { request in
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.unreadableResponse }
        return (data, http)
    }
}
