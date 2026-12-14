import AppKit
import RefbinCore
import SwiftUI

/// An Eagle library chosen for migration, waiting for the user to pick a destination.
struct EagleImportPlan: Identifiable {
    let id = UUID()
    let library: EagleLibrary
    let itemCount: Int

    enum Destination: Hashable {
        /// A new top-level folder (named after the Eagle library) in the open managed library.
        case currentLibrary
        /// A new managed library containing only the migrated items.
        case newManagedLibrary
    }
}

extension AppModel {
    /// Whether migrated files can be copied into the open library. Mounted folders are
    /// never written to by imports of this size.
    var canImportIntoCurrentLibrary: Bool {
        session?.descriptor.mode == .managed
    }

    func chooseEagleLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose an Eagle library (a folder ending in .library). It is only read, never changed.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prepareEagleImport(url)
    }

    func prepareEagleImport(_ url: URL) {
        do {
            let library = try EagleLibrary(url: url)
            eagleImport = EagleImportPlan(library: library, itemCount: try library.itemDirectories().count)
        } catch {
            present(error)
        }
    }

    /// Runs the migration. Returns `nil` when the user cancelled choosing a location.
    func runEagleImport(
        _ plan: EagleImportPlan,
        to destination: EagleImportPlan.Destination,
        progress: @escaping @MainActor (EagleImportProgress) -> Void
    ) async throws -> EagleImportResult? {
        let report: @Sendable (EagleImportProgress) -> Void = { value in
            Task { @MainActor in progress(value) }
        }
        switch destination {
        case .currentLibrary:
            guard let session, canImportIntoCurrentLibrary else { return nil }
            let folder = try await topLevelFolder(named: plan.library.name, in: session)
            let result = try await session.importEagleLibrary(at: plan.library.url, into: folder, progress: report)
            sidebarSelection = .folder(folder)
            return result

        case .newManagedLibrary:
            let panel = NSSavePanel()
            panel.nameFieldStringValue = plan.library.name
            // Start next to the Eagle library, never inside it (the panel would otherwise
            // remember the last folder browsed, which is the .library package itself).
            panel.directoryURL = plan.library.url.deletingLastPathComponent()
            panel.canCreateDirectories = true
            panel.prompt = String(localized: "Create")
            panel.message = String(localized: "Refbin will copy the Eagle library's files into this new library folder.")
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            let descriptor = try LibraryRegistry.createManagedLibrary(at: url)
            await open(descriptor)
            guard let session, session.descriptor.id == descriptor.id else { return nil }
            let result = try await session.importEagleLibrary(at: plan.library.url, into: nil, progress: report)
            sidebarSelection = .all
            return result
        }
    }

    /// Existing top-level folder with this name (so a repeated migration lands in the same
    /// place), or a new one.
    private func topLevelFolder(named name: String, in session: LibrarySession) async throws -> FolderID {
        if let existing = folders.first(where: { $0.folder.name.caseInsensitiveCompare(name) == .orderedSame })?.folder.id {
            return existing
        }
        let folder = try await session.createFolder(named: name, parent: nil)
        guard let id = folder.id else { throw CancellationError() }
        return id
    }
}
