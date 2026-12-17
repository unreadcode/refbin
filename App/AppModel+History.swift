import AppKit
import RefbinCore
import SwiftUI

// The History window and ⌘Z: every recorded batch of changes (see RefbinCore's ChangeLog).

@MainActor
extension AppModel {
    func startHistoryObservation(_ session: LibrarySession) {
        libraryTasks.append(Task { [weak self] in
            do {
                for try await sets in session.observeChangeSets() {
                    self?.receive(sets)
                }
            } catch {
                self?.present(error)
            }
        })
    }

    func resetHistory() {
        changeSets = []
        lastSeenChangeSetID = nil
        undoManager?.removeAllActions(withTarget: self)
    }

    private func receive(_ sets: [ChangeSet]) {
        changeSets = sets
        let newest = sets.first?.id ?? 0
        defer { lastSeenChangeSetID = max(lastSeenChangeSetID ?? 0, newest) }
        // The first load only sets the baseline: older batches are undone from the History window.
        guard let lastSeen = lastSeenChangeSetID else { return }
        for set in sets.reversed() where set.id > lastSeen {
            registerUndo(for: set)
        }
    }

    /// Edit › Undo for the user's own changes made in this window. Changes by plugins, AI
    /// assistants and other apps are undone from the History window, not by ⌘Z.
    private func registerUndo(for set: ChangeSet) {
        guard set.source.kind == .user, set.action != .undo, let undoManager else { return }
        let id = set.id
        undoManager.registerUndo(withTarget: self) { model in
            model.undo(changeSetID: id, fromUndoMenu: true)
        }
        undoManager.setActionName(set.undoActionName)
    }

    /// Undoes a batch and reports items that were left alone.
    func undo(changeSetID id: Int64, fromUndoMenu: Bool = false) {
        guard let session else { return }
        Task {
            do {
                let result = try await session.undoChangeSet(id)
                if !result.skipped.isEmpty {
                    errorMessage = String(localized: "\(result.skipped.count) items were left as they are because they were changed again later or no longer exist.")
                }
            } catch ChangeLogError.alreadyUndone where fromUndoMenu {
                // Already undone in the History window.
            } catch {
                present(error)
            }
        }
    }

    /// The batch a `.undo` batch reverted, for its title.
    func originalOfUndo(_ set: ChangeSet) -> ChangeSet? {
        guard let original = set.undoOf else { return nil }
        return changeSets.first { $0.id == original }
    }

    /// Shows the items in the gallery, selected.
    func revealInGallery(_ ids: [AssetID], includesTrash: Bool) {
        quickFilter = QuickFilter()
        clearSimilarity()
        searchText = ""
        sidebarSelection = includesTrash ? .trash : .all
        selectedAssetIDs = Set(ids)
        openWindowHandler?("main")
    }
}

// MARK: - Display text

extension ChangeField {
    var localizedName: String {
        switch self {
        case .tags: String(localized: "Tags")
        case .rating: String(localized: "Rating")
        case .note: String(localized: "Note")
        case .sourceURL: String(localized: "Source URL")
        case .trashed: String(localized: "Trash")
        case .fileName: String(localized: "File Name")
        }
    }
}

extension ChangeSource {
    var displayName: String {
        switch kind {
        case .user: String(localized: "You")
        case .plugin: name ?? String(localized: "Plugin")
        case .assistant: name ?? String(localized: "AI Assistant")
        case .api: name ?? String(localized: "Local API")
        }
    }

    var kindName: String {
        switch kind {
        case .user: String(localized: "You")
        case .plugin: String(localized: "Plugin")
        case .assistant: String(localized: "AI Assistant")
        case .api: String(localized: "Local API")
        }
    }

    var symbol: String {
        switch kind {
        case .user: "person.crop.circle"
        case .plugin: "puzzlepiece.extension"
        case .assistant: "sparkles"
        case .api: "network"
        }
    }
}

extension ChangeSet {
    /// “Edited Tags and Rating”, “Moved to Trash”, “Deleted Tag “mood””…
    func title(original: ChangeSet? = nil) -> String {
        switch action {
        case .edit:
            let names = fields.filter { $0 != .trashed && $0 != .fileName }.map(\.localizedName)
            let list = ListFormatter.localizedString(byJoining: names.isEmpty ? fields.map(\.localizedName) : names)
            return String(localized: "Edited \(list)")
        case .rename: return String(localized: "Renamed")
        case .trash: return String(localized: "Moved to Trash")
        case .restore: return String(localized: "Restored from Trash")
        case .renameTag: return String(localized: "Renamed Tag \(detail ?? "")")
        case .deleteTag: return String(localized: "Deleted Tag “\(detail ?? "")”")
        case .undo:
            if let original { return String(localized: "Undid “\(original.title())”") }
            return String(localized: "Undo")
        }
    }

    /// For Edit › Undo “…”.
    var undoActionName: String {
        switch action {
        case .edit: String(localized: "Edit")
        case .rename: String(localized: "Rename")
        case .trash: String(localized: "Move to Trash")
        case .restore: String(localized: "Restore")
        case .renameTag: String(localized: "Rename Tag")
        case .deleteTag: String(localized: "Delete Tag")
        case .undo: String(localized: "Undo")
        }
    }
}
