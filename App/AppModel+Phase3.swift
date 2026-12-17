import AppKit
import RefbinCore
import SwiftUI
import UniformTypeIdentifiers

/// Phase 3: AI search, colour filtering, smart folders, tags and duplicates.
extension AppModel {
    // MARK: Similar images

    func findSimilar(to id: AssetID) {
        guard let asset = assets.first(where: { $0.id == id }) ?? selectedAssets.first(where: { $0.id == id }) else { return }
        // No feature print (the basic index of a big library, or similar-image search turned
        // off): read this one image now rather than rank against a vector it does not have.
        if let session {
            Task {
                if (try? await session.hasFeaturePrint(id)) == true {
                    showSimilar(to: asset)
                } else {
                    selectedAssetIDs = [id]
                    searchSimilar(toFileAt: session.fileURL(for: asset))
                }
            }
            return
        }
        showSimilar(to: asset)
    }

    private func showSimilar(to asset: Asset) {
        guard let id = asset.id else { return }
        closeViewer()
        if sidebarSelection == .duplicates || sidebarSelection == .trash {
            sidebarSelection = .all
        }
        searchText = ""
        similarityTarget = SimilarityTarget(label: asset.fileName, similarity: .asset(id))
        selectedAssetIDs = [id]
        isFilterBarVisible = true
    }

    /// Ranks the library by similarity to an image that is not (necessarily) in it.
    func searchSimilar(toFileAt url: URL) {
        Task {
            guard let vector = await analyzer.featurePrint(fileAt: url) else {
                errorMessage = String(localized: "Refbin could not read this image.")
                return
            }
            startSimilaritySearch(label: url.lastPathComponent, vector: vector)
        }
    }

    func searchSimilar(toImageData data: Data) {
        Task {
            guard let vector = await analyzer.featurePrint(imageData: data) else {
                errorMessage = String(localized: "Refbin could not read this image.")
                return
            }
            startSimilaritySearch(label: String(localized: "Dropped Image"), vector: vector)
        }
    }

    private func startSimilaritySearch(label: String, vector: FeatureVector) {
        closeViewer()
        if sidebarSelection == .duplicates || sidebarSelection == .trash {
            sidebarSelection = .all
        }
        searchText = ""
        similarityTarget = SimilarityTarget(label: label, similarity: .vector(vector))
        isFilterBarVisible = true
    }

    func clearSimilarity() {
        similarityTarget = nil
    }

    // MARK: Colour

    func filterByColor(_ color: LabColor) {
        if sidebarSelection == .duplicates || sidebarSelection == .trash {
            sidebarSelection = .all
        }
        closeViewer()
        quickFilter.color = color
        isFilterBarVisible = true
    }

    // MARK: Smart folders

    func newSmartFolder(fromCurrentFilter: Bool) {
        let filter = fromCurrentFilter ? quickFilter.assetFilter : AssetFilter(conditions: [FilterCondition(field: .rating, op: .atLeast, number: 4)])
        smartFolderDraft = SmartFolder(
            name: String(localized: "New Smart Folder"),
            filter: filter,
            searchText: fromCurrentFilter ? searchText : "")
    }

    func editSmartFolder(_ id: SmartFolderID) {
        smartFolderDraft = smartFolders.first { $0.id == id }
    }

    func saveSmartFolder(_ folder: SmartFolder) async -> Bool {
        guard let session else { return false }
        do {
            let saved = try await session.saveSmartFolder(folder)
            if folder.id == nil, let id = saved.id {
                // Show the new folder; its rules replace the ad-hoc filter.
                quickFilter = QuickFilter()
                searchText = ""
                sidebarSelection = .smartFolder(id)
            }
            return true
        } catch {
            present(error)
            return false
        }
    }

    func deleteSmartFolder(_ id: SmartFolderID) {
        guard let session else { return }
        Task {
            do { try await session.deleteSmartFolder(id) } catch { present(error) }
        }
    }

    // MARK: Tags

    func runInSession(_ operation: @escaping @Sendable (LibrarySession) async throws -> Void) {
        guard let session else { return }
        Task {
            do { try await operation(session) } catch { present(error) }
        }
    }

    func toggleTagFilter(_ id: TagID) {
        if quickFilter.tagIDs.contains(id) {
            quickFilter.tagIDs.remove(id)
        } else {
            quickFilter.tagIDs.insert(id)
        }
    }

    func toggleTagGroupFilter(_ id: Int64) {
        if quickFilter.tagGroupIDs.contains(id) {
            quickFilter.tagGroupIDs.remove(id)
        } else {
            quickFilter.tagGroupIDs.insert(id)
        }
    }

    // MARK: Analysis

    func reanalyzeSelection() {
        let ids = Array(selectedAssetIDs)
        guard !ids.isEmpty else { return }
        runInSession { try await $0.reanalyze(ids) }
    }

    /// Some selected image has not been analysed yet (the basic index, or analysis still
    /// running): the menus offer "Analyze Now" instead of "Analyze Again".
    var selectionNeedsAnalysis: Bool {
        selectedAssets.contains { $0.analysisState != .ready }
    }

    /// Analyses the selected images now, whatever the library's policy, even while paused.
    func analyzeSelectionNow() {
        let ids = Array(selectedAssetIDs)
        guard !ids.isEmpty else { return }
        runInSession { try await $0.analyzeNow(ids) }
    }

    /// Analyses the selection: what is missing, or everything again when nothing is.
    func analyzeSelection() {
        if selectionNeedsAnalysis { analyzeSelectionNow() } else { reanalyzeSelection() }
    }

    // MARK: Duplicates

    /// Moves every asset of a duplicate group except `keep` to Refbin's trash.
    func resolveDuplicates(_ group: DuplicateGroup, keeping keep: AssetID) {
        let others = group.assets.compactMap(\.id).filter { $0 != keep }
        guard !others.isEmpty else { return }
        runInSession { try await $0.moveToTrash(others) }
    }

    func trash(_ ids: [AssetID]) {
        guard !ids.isEmpty else { return }
        runInSession { try await $0.moveToTrash(ids) }
    }
}

extension DropImporter {
    /// An image file URL or raw image data from a drag, for "search by image".
    static func searchImage(from pasteboard: NSPasteboard) -> (url: URL?, data: Data?)? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }) {
            return (url, nil)
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")] {
            if let data = pasteboard.data(forType: type) { return (nil, data) }
        }
        return nil
    }
}
