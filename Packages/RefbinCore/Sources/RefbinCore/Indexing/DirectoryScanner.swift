import Foundation

/// A supported file found on disk.
struct ScannedFile: Sendable, Hashable {
    var relativePath: String
    var fileName: String
    var format: SupportedFormat
    var fileSize: Int64
    var createdAt: Date?
    var modifiedAt: Date
    /// The file's inode number (stable across renames and moves on the same volume).
    var fileIdentifier: Int64? = nil

    var parentPath: String { RefbinPaths.parent(of: relativePath) }
}

struct ScanResult: Sendable {
    /// The subtree that was scanned (`""` = whole library).
    var scope: String
    /// Every directory in the scope, including `scope` itself unless it is the root.
    var directories: [String]
    var files: [ScannedFile]
}

/// Walks a library directory tree. Hidden entries (including `.refbin`) and package
/// contents are skipped; unsupported file types are ignored.
enum DirectoryScanner {
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
        .creationDateKey, .contentModificationDateKey, .fileIdentifierKey,
    ]

    static func scan(root: URL, scope: String) throws -> ScanResult {
        let rootURL = URL(fileURLWithPath: RefbinPaths.canonicalPath(root), isDirectory: true)
        let scopeURL = scope.isEmpty ? rootURL : rootURL.appendingPathComponent(scope, isDirectory: true)

        var directories: [String] = scope.isEmpty ? [] : [scope]
        var files: [ScannedFile] = []

        guard let enumerator = FileManager.default.enumerator(
            at: scopeURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return ScanResult(scope: scope, directories: [], files: [])
        }

        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            // Not `standardizedFileURL`: it strips `/private` and would break the prefix match.
            let path = url.path
            guard path.hasPrefix(rootPrefix) else { continue }
            let relative = String(path.dropFirst(rootPrefix.count))

            if values?.isDirectory == true {
                directories.append(relative)
                continue
            }
            guard values?.isRegularFile == true, let format = SupportedFormat.forURL(url) else { continue }

            files.append(ScannedFile(
                relativePath: relative,
                fileName: url.lastPathComponent,
                format: format,
                fileSize: Int64(values?.fileSize ?? 0),
                createdAt: values?.creationDate,
                modifiedAt: values?.contentModificationDate ?? Date(timeIntervalSince1970: 0),
                fileIdentifier: values?.fileIdentifier.map { Int64(bitPattern: $0) }
            ))
        }
        return ScanResult(scope: scope, directories: directories, files: files)
    }
}

extension Date {
    var millisecondsSince1970: Int64 { Int64((timeIntervalSince1970 * 1000).rounded(.down)) }
}
