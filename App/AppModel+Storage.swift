import Foundation
import RefbinCore

/// Disk space: the thumbnail cache limit and which folders get the heavy analysis.
extension AppModel {
    /// UserDefaults key: thumbnail cache limit in MB per library, 0 = no limit.
    static let thumbnailCacheLimitKey = "thumbnailCacheLimitMB"
    static let defaultThumbnailCacheLimitMB = 2048
    /// Choices offered in Settings, in MB (0 = no limit).
    static let thumbnailCacheLimitChoices = [512, 1024, 2048, 5120, 10240, 0]

    static var thumbnailCacheLimitMB: Int {
        UserDefaults.standard.object(forKey: thumbnailCacheLimitKey) as? Int ?? defaultThumbnailCacheLimitMB
    }

    static var thumbnailCacheLimitBytes: Int64? {
        let megabytes = thumbnailCacheLimitMB
        return megabytes > 0 ? Int64(megabytes) << 20 : nil
    }

    func setThumbnailCacheLimit(megabytes: Int) {
        UserDefaults.standard.set(megabytes, forKey: Self.thumbnailCacheLimitKey)
        session?.thumbnails.setDiskCacheLimit(Self.thumbnailCacheLimitBytes)
        Task {
            // Eviction runs in the background; show the size once it settled.
            try? await Task.sleep(for: .milliseconds(600))
            await refreshThumbnailCacheUsage()
        }
    }

    func refreshThumbnailCacheUsage() async {
        guard let session else {
            thumbnailCacheUsage = nil
            return
        }
        thumbnailCacheUsage = await session.thumbnails.diskCacheUsage()
    }

    func clearThumbnailCache() async {
        guard let session else { return }
        await session.thumbnails.clearDiskCache()
        await refreshThumbnailCacheUsage()
    }

    // MARK: Analysis

    func setAnalysisPolicy(_ policy: AnalysisPolicy) {
        guard let session else { return }
        Task {
            do {
                try await session.setAnalysisPolicy(policy)
            } catch {
                present(error)
            }
        }
    }

    func setAnalysis(_ enabled: Bool, forFolder id: FolderID) {
        guard let session else { return }
        Task {
            do {
                try await session.setAnalysis(enabled, forFolder: id)
            } catch {
                present(error)
            }
        }
    }

    /// Walks the whole library folder again. File-system events miss changes made by another
    /// computer on a network share, or while a drive was attached elsewhere.
    func rescanLibrary() {
        guard let session else { return }
        Task { await session.rescan() }
    }

    // MARK: Analysis

    /// Turns kinds of analysis on or off for the open library.
    func setAnalysisOptions(_ options: AnalysisOptions) {
        analysisSettings.options = options
        runInSession { try await $0.setAnalysisOptions(options) }
    }

    /// Analyses a folder and its subfolders now, whatever the library's policy.
    func analyzeFolderNow(_ id: FolderID) {
        runInSession { try await $0.analyzeNow(folder: id) }
    }

    func setBackgroundWorkPaused(_ paused: Bool) {
        guard let session else { return }
        isBackgroundWorkPaused = paused
        Task { await session.setBackgroundWorkPaused(paused) }
    }

    /// The folder being browsed is analysed first.
    func updateAnalysisFocus() {
        guard let session else { return }
        let folder: FolderID? = if case .folder(let id) = sidebarSelection { id } else { nil }
        Task { await session.setAnalysisFocus(folder: folder) }
    }
}
