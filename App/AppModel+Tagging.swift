import Foundation
import RefbinCore

/// Native batch tagging: Palette Board, Tag by Orientation and Edit Tags & Rating.
extension AppModel {
    /// Selected items in gallery order, excluding the trash.
    var taggableSelection: [Asset] {
        isShowingTrash ? [] : orderedSelectedAssets
    }

    var canTagSelection: Bool { session != nil && !taggableSelection.isEmpty }

    func tagSelectionByOrientation() {
        let assets = taggableSelection
        guard let session, !assets.isEmpty else { return }
        Task {
            do {
                let tagged = try await session.tagByOrientation(assets)
                let skipped = assets.count - tagged
                var message = String(localized: "Tagged \(tagged) items as landscape, portrait or square.")
                if skipped > 0 {
                    message += " " + String(localized: "Skipped \(skipped) items of unknown size.")
                }
                notify(String(localized: "Tag by Orientation"), message)
            } catch {
                present(error)
            }
        }
    }

    func openPaletteBoard() {
        openWindowHandler?(PaletteBoardView.windowID)
    }

    func editSelectionTags() {
        guard canTagSelection else { return }
        activeSheet = .batchTags
    }

    func applyBatchEdit(_ edit: BatchTagEdit, to ids: [AssetID]) {
        guard let session, !ids.isEmpty, !edit.isEmpty else { return }
        Task {
            do {
                try await session.apply(edit, to: ids)
                notify(String(localized: "Edit Tags & Rating"), String(localized: "Updated \(ids.count) items."))
            } catch {
                present(error)
            }
        }
    }

    /// Adds a colour's name as a tag (Palette Board).
    func tag(_ ids: [AssetID], with color: ColorName) async -> Bool {
        guard let session, !ids.isEmpty else { return false }
        do {
            try await session.modifyTags(adding: [color.tagName], removing: [], for: ids)
            return true
        } catch {
            present(error)
            return false
        }
    }

    /// A short message in the corner of the main window (and a system notification while
    /// Refbin is in the background).
    func notify(_ title: String, _ message: String) {
        plugins.post(PluginManager.Notice(title: title, message: message, isError: false))
    }
}
