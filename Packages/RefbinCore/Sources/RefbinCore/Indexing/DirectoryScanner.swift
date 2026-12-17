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
    /// Directories that could not be listed and files whose attributes could not be read
    /// (no permission, I/O errors on a flaky drive). What the library has under them is kept
    /// as it is: not seeing a file there says nothing about whether it is gone.
    var unreadable: [String] = []

    /// Whether `path` is, or lies under, something the scan could not read.
    func isUnreadable(_ path: String) -> Bool {
        unreadable.contains { $0.isEmpty || path == $0 || path.hasPrefix($0 + "/") }
    }
}

private final class UnreadableList: @unchecked Sendable {
    var urls: [URL] = []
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
        let failures = UnreadableList()
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        func relativePath(_ url: URL) -> String? {
            let path = url.path
            if path + "/" == rootPrefix { return "" }
            guard path.hasPrefix(rootPrefix) else { return nil }
            return String(path.dropFirst(rootPrefix.count))
        }

        // The enumerator reports nothing at all when the scope itself cannot be opened.
        guard DirectoryScanner.canList(scopeURL) else {
            return ScanResult(scope: scope, directories: directories, files: [], unreadable: [scope])
        }

        guard let enumerator = FileManager.default.enumerator(
            at: scopeURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in
                failures.urls.append(url)
                return true
            }
        ) else {
            return ScanResult(scope: scope, directories: directories, files: [], unreadable: [scope])
        }

        for case let url as URL in enumerator {
            // Not `standardizedFileURL`: it strips `/private` and would break the prefix match.
            guard let relative = relativePath(url) else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                failures.urls.append(url)
                continue
            }

            if values.isDirectory == true {
                directories.append(relative)
                continue
            }
            guard values.isRegularFile == true, let format = SupportedFormat.forURL(url) else { continue }

            files.append(ScannedFile(
                relativePath: relative,
                fileName: url.lastPathComponent,
                format: format,
                fileSize: Int64(values.fileSize ?? 0),
                createdAt: values.creationDate,
                modifiedAt: values.contentModificationDate ?? Date(timeIntervalSince1970: 0),
                fileIdentifier: values.fileIdentifier.map { Int64(bitPattern: $0) }
            ))
        }
        let unreadable = failures.urls.compactMap(relativePath)
        return ScanResult(scope: scope, directories: directories, files: files, unreadable: unreadable)
    }

    /// Whether the directory can be opened for listing. `fileExists` is not enough: a folder
    /// the app may not read (a removable volume it has no permission for, say) exists but
    /// lists as empty, which would look like every file in it was deleted.
    static func canList(_ url: URL) -> Bool {
        guard let dir = opendir(url.path) else { return false }
        closedir(dir)
        return true
    }
}

extension Date {
    var millisecondsSince1970: Int64 { Int64((timeIntervalSince1970 * 1000).rounded(.down)) }
}
