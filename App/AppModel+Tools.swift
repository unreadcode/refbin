import AppKit
import RefbinCore

/// Built-in image tools: background removal and QR / barcode reading. The Vision work runs
/// in the RefbinAnalyzer XPC helper, which exits when idle and so releases its models.
extension AppModel {
    /// Selected still images (background removal needs pixels, not a document or a video).
    var cutoutCandidates: [Asset] {
        taggableSelection.filter { $0.kind == .image }
    }

    var canRemoveBackground: Bool { session != nil && !cutoutCandidates.isEmpty }

    /// Removes the background of the first selected image and puts a transparent PNG on the clipboard.
    func copySubjectOfSelection() {
        if let asset = cutoutCandidates.first { copySubject(of: asset) }
    }

    func copySubject(of asset: Asset) {
        guard asset.kind == .image, let session else { return }
        let url = session.fileURL(for: asset)
        notify(String(localized: "Remove Background"), String(localized: "Finding the subject of “\(asset.fileName)”…"))
        Task {
            let outcome = await analyzer.removeBackground(fileAt: url)
            guard case let .png(data) = outcome else { return report(outcome, for: asset) }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setData(data, forType: .png)
            pasteboard.writeObjects([item])
            notify(String(localized: "Subject Copied"), String(localized: "Paste it anywhere as a transparent PNG."))
        }
    }

    /// Removes the background of every selected image, saving `name-cutout.png` next to each
    /// original; the new files are added to the library.
    func saveSubjectsOfSelection() {
        saveSubjects(of: cutoutCandidates)
    }

    func saveSubjects(of assets: [Asset]) {
        let assets = assets.filter { $0.kind == .image }
        guard let session, !assets.isEmpty else { return }
        notify(String(localized: "Remove Background"), String(localized: "Processing \(assets.count) images…"))
        Task {
            var saved = 0, noSubject = 0, failed = 0
            var folders = Set<String>()
            for asset in assets {
                let source = session.fileURL(for: asset)
                switch await analyzer.removeBackground(fileAt: source) {
                case let .png(data):
                    let name = source.deletingPathExtension().lastPathComponent + "-cutout.png"
                    let destination = LibrarySession.uniqueDestination(for: name, in: source.deletingLastPathComponent())
                    do {
                        try data.write(to: destination, options: .withoutOverwriting)
                        saved += 1
                        folders.insert((asset.relativePath as NSString).deletingLastPathComponent)
                    } catch {
                        failed += 1
                    }
                case .noSubject:
                    noSubject += 1
                case .unavailable:
                    return report(.unavailable, for: asset)
                case .unreadable:
                    failed += 1
                }
            }
            // Index the new files now rather than waiting for the file watcher.
            for folder in folders { await session.rescan(relativePath: folder) }
            if assets.count == 1 && saved == 0 {
                return report(noSubject == 1 ? .noSubject : .unreadable, for: assets[0])
            }
            var message = String(localized: "Saved \(saved) transparent PNGs next to the originals.")
            if noSubject > 0 { message += " " + String(localized: "No clear subject in \(noSubject) images.") }
            if failed > 0 { message += " " + String(localized: "\(failed) images could not be processed.") }
            notify(String(localized: "Remove Background"), message)
        }
    }

    private func report(_ outcome: CutoutOutcome, for asset: Asset) {
        let title = String(localized: "Remove Background")
        switch outcome {
        case .png:
            break
        case .noSubject:
            plugins.post(PluginManager.Notice(title: title, message: String(localized: "No clear subject was found in “\(asset.fileName)”. Background removal works best on photos of people, animals and objects."), isError: true))
        case .unreadable:
            plugins.post(PluginManager.Notice(title: title, message: String(localized: "“\(asset.fileName)” could not be read."), isError: true))
        case .unavailable:
            plugins.post(PluginManager.Notice(title: title, message: String(localized: "Refbin’s image analysis helper isn’t responding. Try again in a moment."), isError: true))
        }
    }

    // MARK: - QR codes and barcodes

    /// Codes in one image, read on demand and remembered for the session (keyed by file
    /// version). Never part of library indexing.
    func detectedCodes(for asset: Asset) async -> [DetectedCode] {
        guard asset.kind == .image, let id = asset.id, let session else { return [] }
        let key = "\(id)-\(asset.fileSize)-\(asset.fileModifiedAt.timeIntervalSince1970)"
        if let cached = codeCache[key] { return cached }
        let codes = await analyzer.detectCodes(fileAt: session.fileURL(for: asset)) ?? []
        if codeCache.count > 300 { codeCache.removeAll() }
        codeCache[key] = codes
        return codes
    }
}
