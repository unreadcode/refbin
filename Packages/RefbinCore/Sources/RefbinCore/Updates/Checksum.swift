import CryptoKit
import Foundation

/// SHA-256 checksums in the format written by `shasum -a 256` ("<hex>  <file name>").
public enum Checksum {
    /// The expected SHA-256 (lowercase hex) for `fileName` in the contents of a checksum file.
    ///
    /// Accepts "<hex>  <name>", "<hex> *<name>" (binary mode) and a bare "<hex>". A line that names
    /// a file counts only for that file; a bare hash counts for whichever file it was published with.
    public static func expectedSHA256(in checksumFile: String, for fileName: String) -> String? {
        var unnamed: String?
        for rawLine in checksumFile.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let hash = parts[0].lowercased()
            guard isSHA256Hex(hash) else { continue }
            guard parts.count == 2 else {
                unnamed = unnamed ?? hash
                continue
            }
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            if name == fileName || (name as NSString).lastPathComponent == fileName { return hash }
        }
        return unnamed
    }

    /// SHA-256 of a file (lowercase hex), read in 1 MB chunks.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Throws `UpdateError.checksumMismatch` unless `file` hashes to `expected`.
    public static func verify(_ file: URL, expected: String) throws {
        let actual = try sha256(of: file)
        guard actual == expected.lowercased() else {
            throw UpdateError.checksumMismatch(expected: expected.lowercased(), actual: actual)
        }
    }

    static func isSHA256Hex(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy(\.isHexDigit)
    }
}
