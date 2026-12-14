import Foundation

public enum RefbinPaths {
    /// `~/Library/Application Support/Refbin`
    public static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Refbin", isDirectory: true)
    }

    /// Path of `url` relative to `root`, with `/` separators and no leading slash.
    /// Returns `""` for the root itself and `nil` when `url` is outside `root`.
    public static func relativePath(of url: URL, in root: URL) -> String? {
        let rootPath = canonicalPath(root)
        let path = canonicalPath(url)
        if path == rootPath { return "" }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    /// Absolute path with symlinks resolved, consistent for existing and deleted paths.
    ///
    /// `URL.resolvingSymlinksInPath()` strips `/private` only from paths that exist, so a
    /// deleted file reported by FSEvents (`/private/var/…`) would not match its root
    /// (`/var/…`). `realpath(3)` on the nearest existing ancestor avoids that.
    static func canonicalPath(_ url: URL) -> String {
        var current = url.standardizedFileURL.path
        var missing: [String] = []
        while true {
            if let resolved = realpath(current, nil) {
                defer { free(resolved) }
                var path = String(cString: resolved)
                for component in missing.reversed() {
                    path = path == "/" ? "/" + component : path + "/" + component
                }
                return path
            }
            let parent = (current as NSString).deletingLastPathComponent
            guard parent != current, !parent.isEmpty else { break }
            missing.append((current as NSString).lastPathComponent)
            current = parent
        }
        var path = url.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Parent of a relative path; `""` for top-level entries.
    static func parent(of relativePath: String) -> String {
        guard let slash = relativePath.lastIndex(of: "/") else { return "" }
        return String(relativePath[..<slash])
    }

    /// Joins relative path components, treating `""` as the library root.
    static func join(_ parent: String, _ child: String) -> String {
        parent.isEmpty ? child : parent + "/" + child
    }

    /// Deepest common ancestor of two relative directory paths.
    static func commonAncestor(_ a: String, _ b: String) -> String {
        let ac = a.split(separator: "/")
        let bc = b.split(separator: "/")
        var result: [Substring] = []
        for (x, y) in zip(ac, bc) {
            guard x == y else { break }
            result.append(x)
        }
        return result.joined(separator: "/")
    }
}
