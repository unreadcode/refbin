import Foundation
import GRDB

// MARK: - Authorization

/// What the user is asked to approve before files are deleted for good.
public struct DeletionRequest: Sendable, Equatable {
    public enum Requester: String, Sendable, Equatable {
        /// refbin-mcp, on behalf of an AI assistant.
        case aiAssistant
        /// Any other client of the Local REST API.
        case otherApp
    }

    public var count: Int
    /// Up to three file names, for the prompt.
    public var sampleNames: [String]
    public var requester: Requester

    public init(count: Int, sampleNames: [String], requester: Requester) {
        self.count = count
        self.sampleNames = sampleNames
        self.requester = requester
    }
}

public enum DeletionAuthorization: Sendable, Equatable {
    case approved
    /// The user cancelled, or authentication failed.
    case denied
    case timedOut
    /// Authentication cannot run (no password set, no UI session…).
    case unavailable(String)
}

/// Asks the user to confirm a permanent deletion. The app implements it with
/// LocalAuthentication (Touch ID or the Mac password, a new `LAContext` every time);
/// tests substitute a mock. Without an authorizer, permanent deletion is unavailable.
public protocol DeletionAuthorizer: Sendable {
    func authorize(_ request: DeletionRequest) async -> DeletionAuthorization
}

// MARK: - Deletion

public struct PermanentDeletionResult: Sendable, Equatable {
    public var deleted: [AssetID]
    /// Items whose file could not be removed (they stay in the library).
    public var failed: [AssetID: String]
}

public enum PermanentDeletionError: LocalizedError, Sendable, Equatable {
    case notInLibrary([AssetID])
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case let .notInLibrary(ids):
            "These ids are not items of the open library: \(ids.map(String.init).joined(separator: ", "))."
        case let .unsafePath(path):
            "“\(path)” is not inside the library folder, so it was not deleted."
        }
    }
}

extension LibrarySession {
    /// The items to delete, all of which must belong to this library.
    public func assetsForPermanentDeletion(_ ids: [AssetID]) async throws -> [Asset] {
        let unique = Array(NSOrderedSet(array: ids)) as? [AssetID] ?? ids
        let assets = try await writer.read { db in try Asset.fetchAll(db, keys: unique) }
        let found = Set(assets.compactMap(\.id))
        let missing = unique.filter { !found.contains($0) }
        guard missing.isEmpty else { throw PermanentDeletionError.notInLibrary(missing) }
        // Keep the caller's order (for the names shown in the prompt).
        let byID = Dictionary(uniqueKeysWithValues: assets.compactMap { asset in asset.id.map { ($0, asset) } })
        return unique.compactMap { byID[$0] }
    }

    /// Deletes the files for good (not to the Finder trash), their thumbnails and their
    /// records. Call only after the user approved it.
    ///
    /// A symlink is removed itself, never the file it points to; a file reached through a
    /// symlinked folder outside the library is refused.
    public func deletePermanently(_ assets: [Asset]) async throws -> PermanentDeletionResult {
        var deleted: [AssetID] = []
        var failed: [AssetID: String] = [:]
        for asset in assets {
            guard let id = asset.id else { continue }
            do {
                try removeFile(of: asset)
                thumbnails.removeCached(for: asset)
                deleted.append(id)
            } catch {
                failed[id] = error.localizedDescription
            }
        }
        try await writer.write { [deleted] db in
            _ = try Asset.deleteAll(db, keys: deleted) // tags, OCR, colours, feature prints cascade
            _ = try AssetTombstone.filter(deleted.contains(Column("assetID"))).deleteAll(db)
        }
        return PermanentDeletionResult(deleted: deleted, failed: failed)
    }

    private func removeFile(of asset: Asset) throws {
        let relative = asset.relativePath
        guard !relative.isEmpty, !relative.hasPrefix("/"),
              !relative.split(separator: "/").contains("..") else {
            throw PermanentDeletionError.unsafePath(relative)
        }
        let root = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let url = fileURL(for: asset)
        // Resolve the folders on the way, but not the item itself.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard parent == root || parent.hasPrefix(root + "/") else {
            throw PermanentDeletionError.unsafePath(relative)
        }
        let target = (parent as NSString).appendingPathComponent(url.lastPathComponent)

        var info = stat()
        guard lstat(target, &info) == 0 else {
            if errno == ENOENT { return } // already gone: just drop the record
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target])
        }
        // Items are files (or links to files); never remove a directory tree from here.
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFLNK else { throw PermanentDeletionError.unsafePath(relative) }
        // `unlink` removes a symlink itself, not its target.
        guard unlink(target) == 0 else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: target])
        }
    }
}
