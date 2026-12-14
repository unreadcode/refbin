import Foundation

/// A version number compared by Semantic Versioning 2.0 precedence: "v1.2.3", "1.2", "2.0.0-beta.2".
///
/// A leading "v" (as in Git tags) is ignored, missing minor and patch numbers count as 0, and build
/// metadata ("+…") is kept but plays no part in comparisons or equality.
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// Dot-separated pre-release identifiers: ["beta", "2"] for "-beta.2". Empty for a release.
    public let prerelease: [String]
    public let buildMetadata: String?

    public init(major: Int, minor: Int = 0, patch: Int = 0, prerelease: [String] = [], buildMetadata: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
        self.buildMetadata = buildMetadata
    }

    /// Parses "1.2.3", "v1.2.3", "1.2", "1", "1.2.3-rc.1" and "1.2.3+42"; nil for anything else.
    public init?(_ string: String) {
        var text = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))
        if let first = text.first, first == "v" || first == "V" { text = text.dropFirst() }
        guard !text.isEmpty else { return nil }

        var build: String?
        if let plus = text.firstIndex(of: "+") {
            let metadata = text[text.index(after: plus)...]
            guard Self.isValidIdentifierList(metadata) else { return nil }
            build = String(metadata)
            text = text[..<plus]
        }
        var prerelease: [String] = []
        if let hyphen = text.firstIndex(of: "-") {
            let identifiers = text[text.index(after: hyphen)...]
            guard Self.isValidIdentifierList(identifiers) else { return nil }
            prerelease = identifiers.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            // Numeric identifiers must not have leading zeros.
            guard prerelease.allSatisfy({ !(Self.isNumeric($0) && $0.count > 1 && $0.hasPrefix("0")) }) else { return nil }
            text = text[..<hyphen]
        }

        let core = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(core.count), core.allSatisfy({ Self.isNumeric($0) }) else { return nil }
        let numbers = core.compactMap { Int($0) }
        guard numbers.count == core.count else { return nil }
        self.init(
            major: numbers[0],
            minor: numbers.count > 1 ? numbers[1] : 0,
            patch: numbers.count > 2 ? numbers[2] : 0,
            prerelease: prerelease,
            buildMetadata: build
        )
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    /// "1.2.3", "1.2.3-beta.2" or "1.2.3-beta.2+42", without a "v".
    public var description: String {
        var text = "\(major).\(minor).\(patch)"
        if !prerelease.isEmpty { text += "-" + prerelease.joined(separator: ".") }
        if let buildMetadata { text += "+" + buildMetadata }
        return text
    }

    // MARK: Precedence

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.major == rhs.major && lhs.minor == rhs.minor && lhs.patch == rhs.patch && lhs.prerelease == rhs.prerelease
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // A pre-release comes before the release it leads up to.
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true): return false
        case (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            switch (Int(left), Int(right)) {
            case let (l?, r?): return l < r
            case (_?, nil): return true // numeric identifiers sort before alphanumeric ones
            case (nil, _?): return false
            case (nil, nil): return left < right // ASCII order
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    // MARK: Parsing helpers

    private static func isNumeric<S: StringProtocol>(_ text: S) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isValidIdentifierList(_ text: Substring) -> Bool {
        let identifiers = text.split(separator: ".", omittingEmptySubsequences: false)
        return !identifiers.isEmpty && identifiers.allSatisfy { identifier in
            !identifier.isEmpty && identifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
