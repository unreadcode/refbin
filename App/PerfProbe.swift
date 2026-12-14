#if DEBUG
import AppKit
import QuartzCore

/// Debug-only animation probe. Launch a Debug build with `REFBIN_PERF_PROBE=1` and it zooms,
/// restores, minimizes and restores the library window (the same animated paths as a
/// title-bar double-click and the yellow button), logging frame pacing and how often the
/// gallery's hot paths ran during each animation.
@MainActor
enum PerfProbe {
    /// Incremented by the gallery while a phase is measured.
    static var galleryUpdates = 0
    static var layoutPrepares = 0
    static var thumbnailRequests = 0
    /// Incremented when the toolbar width budget changes.
    static var budgetChanges = 0
    /// Set by the library window: what the inspector toolbar button does.
    static var toggleInspectorAction: (() -> Void)?
    static var isInspectorPresented: (() -> Bool)?

    static var isEnabled: Bool { ProcessInfo.processInfo.environment["REFBIN_PERF_PROBE"] == "1" }

    static func startIfRequested() {
        guard isEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            await run()
        }
    }

    private static func run() async {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
              let view = window.contentView
        else { return log("no main window") }
        let rounds = Int(ProcessInfo.processInfo.environment["REFBIN_PERF_ROUNDS"] ?? "") ?? 3
        let mode = ProcessInfo.processInfo.environment["REFBIN_PERF_MODE"] ?? "window"
        // Every mode puts the window back as it found it (size, sidebar, inspector), since
        // the window's frame and split positions are saved.
        let split = window.contentView?.firstSubview(of: NSSplitView.self)
        let originalFrame = window.frame
        let originalSidebar = split?.arrangedSubviews.first?.frame.width
        let originalInspector = isInspectorPresented?()
        defer {
            if mode != "reset" {
                window.setFrame(originalFrame, display: true, animate: false)
                if let split, let originalSidebar { split.setPosition(originalSidebar, ofDividerAt: 0) }
                if let originalInspector, isInspectorPresented?() != originalInspector { toggleInspector(window) }
            }
        }
        if mode == "reset" {
            // Back to the default window: 1216 × 800 with a 240 pt sidebar and the inspector open.
            window.setFrame(NSRect(x: originalFrame.minX, y: originalFrame.maxY - 800, width: 1216, height: 800),
                            display: true, animate: false)
            split?.setPosition(240, ofDividerAt: 0)
            if isInspectorPresented?() == false { toggleInspector(window) }
            try? await Task.sleep(for: .milliseconds(500))
            log(String(format: "reset: window %.0f × %.0f, sidebar %.0f", window.frame.width, window.frame.height,
                       split?.arrangedSubviews.first?.frame.width ?? 0))
            // Quit normally so the window's restorable state is saved at this size.
            NSApp.terminate(nil)
            return
        }
        if mode == "inspector" {
            window.orderFrontRegardless()
            log("screen \(window.screen?.visibleFrame ?? .zero), window \(window.frame)")
            if let width = Double(ProcessInfo.processInfo.environment["REFBIN_PERF_WIDTH"] ?? "") {
                var frame = window.frame
                frame.size.width = width
                if let x = Double(ProcessInfo.processInfo.environment["REFBIN_PERF_X"] ?? "") { frame.origin.x = x }
                window.setFrame(frame, display: true, animate: false)
            }
            selectFirstItem(window)
            for split in window.contentView?.allSubviews(of: NSSplitView.self) ?? [] {
                let controller = split.delegate as? NSSplitViewController
                log("split delegate \(split.delegate.map { String(describing: type(of: $0)) } ?? "nil"): " +
                    (controller?.splitViewItems.map { "behavior \($0.behavior.rawValue) collapse \($0.collapseBehavior.rawValue) min \($0.minimumThickness) max \($0.maximumThickness) hold \($0.holdingPriority.rawValue)" }
                        .joined(separator: "; ") ?? "-"))
                for item in controller?.splitViewItems ?? [] {
                    let view = item.viewController.view
                    let widthConstraints = view.constraints.filter { $0.firstAttribute == .width || $0.secondAttribute == .width }
                        .map { "\($0.relation == .greaterThanOrEqual ? ">=" : $0.relation == .equal ? "==" : "<=")\($0.constant)@\($0.priority.rawValue)" }
                    log("  item \(type(of: view)) fitting \(view.fittingSize.width) width constraints \(widthConstraints)")
                }
            }
            try? await Task.sleep(for: .seconds(1))
            for round in 1...rounds {
                await measure("inspector-open", round: round, view: view, duration: 1.2) { toggleInspector(window) }
                await measure("inspector-close", round: round, view: view, duration: 1.2) { toggleInspector(window) }
            }
            return log("done")
        }
        if mode == "toolbar-fine" {
            guard let split = window.contentView?.firstSubview(of: NSSplitView.self) else { return }
            var frame = window.frame
            frame.size.width = 1100
            window.setFrame(frame, display: true, animate: false)
            for sidebar in stride(from: 200.0, through: 360, by: 8) {
                split.setPosition(sidebar, ofDividerAt: 0)
                try? await Task.sleep(for: .milliseconds(150))
                let items = (window.toolbar?.visibleItems ?? []).compactMap { item -> String? in
                    guard let view = item.view, view.window != nil else { return nil }
                    let f = view.convert(view.bounds, to: nil)
                    return String(format: "%@ %.0f-%.0f", String((item.label.isEmpty ? "?" : item.label).prefix(2)), f.minX, f.maxX)
                }
                log(String(format: "fine sidebar %.0f: hidden [%@] %@", sidebar,
                           hiddenToolbarItems(window).joined(separator: ","), items.joined(separator: " | ")))
            }
            return log("done")
        }
        if mode == "minsize" {
            for width in [900.0, 1050, 1100, 1300] {
                var frame = window.frame
                frame.size.width = width
                frame.size.height = 500
                window.setFrame(frame, display: true, animate: false)
                try? await Task.sleep(for: .milliseconds(300))
                log(String(format: "minsize: asked %.0f×500, got %.0f×%.0f", width, window.frame.width, window.frame.height))
            }
            return log("done")
        }
        if mode == "toolbar" {
            await sweepToolbar(window)
            return log("done")
        }
        for round in 1...rounds {
            await measure("zoom", round: round, view: view) { window.zoom(nil) }
            await measure("unzoom", round: round, view: view) { window.zoom(nil) }
            await measure("minimize", round: round, view: view, duration: 1.2) { window.miniaturize(nil) }
            await measure("restore", round: round, view: view, duration: 1.2) { window.deminiaturize(nil) }
        }
        log("done")
    }

    private static func measure(_ phase: String, round: Int, view: NSView, duration: Double = 1.0,
                                action: () -> Void) async {
        galleryUpdates = 0
        layoutPrepares = 0
        thumbnailRequests = 0
        budgetChanges = 0
        let recorder = FrameRecorder()
        if ProcessInfo.processInfo.environment["REFBIN_PERF_COLUMNS"] == "1", let window = view.window {
            let splits = window.contentView?.allSubviews(of: NSSplitView.self) ?? []
            let collection = window.contentView?.allSubviews(of: NSCollectionView.self).first
            recorder.sample = {
                let widths = splits.map { $0.arrangedSubviews.map { String(format: "%.0f", $0.frame.width) }.joined(separator: "/") }
                return widths.joined(separator: " ") + String(format: " gallery %.0f window %.0f min %.0f/%.0f", collection?.enclosingScrollView?.frame.width ?? 0,
                                                               window.frame.width, window.minSize.width, window.contentMinSize.width)
            }
        }
        let link = view.displayLink(target: recorder, selector: #selector(FrameRecorder.tick(_:)))
        link.add(to: .main, forMode: .common)
        let clock = ContinuousClock()
        let start = clock.now
        action()
        let actionTime = clock.now - start
        try? await Task.sleep(for: .seconds(duration))
        link.invalidate()
        if recorder.sample != nil {
            var last = ""
            for (index, line) in recorder.samples.enumerated() where line != last {
                log(String(format: "  %@ frame %d (+%.0f ms): %@", phase, index,
                           (recorder.stamps[index] - recorder.stamps[0]) * 1000, line))
                last = line
            }
        }

        let intervals = zip(recorder.stamps.dropFirst(), recorder.stamps).map { ($0 - $1) * 1000 }
        let refresh = (view.window?.screen?.minimumRefreshInterval ?? (1.0 / 60)) * 1000
        let hitches = intervals.filter { $0 > refresh * 1.5 }.count
        let worst = intervals.max() ?? 0
        log(String(format: "%@ #%d: action %.1f ms, frames %d, hitches %d, worst %.1f ms, updates %d, prepares %d, thumbs %d, budget %d, hidden %@",
                   phase, round, Double(actionTime.components.attoseconds) / 1e15 + Double(actionTime.components.seconds) * 1000,
                   intervals.count, hitches, worst, galleryUpdates, layoutPrepares, thumbnailRequests, budgetChanges,
                   hiddenToolbarItems(view.window).joined(separator: "+")))
    }

    /// The toolbar button, as a click would press it (so the same animation runs).
    private static func toggleInspector(_ window: NSWindow) {
        guard let toggleInspectorAction else { return log("no inspector action") }
        toggleInspectorAction()
    }

    /// Selects the first gallery item the way a click does, so the inspector shows an asset.
    private static func selectFirstItem(_ window: NSWindow) {
        guard let collection = window.contentView?.allSubviews(of: NSCollectionView.self).first,
              collection.numberOfSections > 0, collection.numberOfItems(inSection: 0) > 0 else { return log("no items") }
        let paths: Set<IndexPath> = [IndexPath(item: 0, section: 0)]
        collection.selectItems(at: paths, scrollPosition: [])
        collection.delegate?.collectionView?(collection, didSelectItemsAt: paths)
    }

    /// Labels of toolbar items in the overflow menu ("»").
    static func hiddenToolbarItems(_ window: NSWindow?) -> [String] {
        guard let toolbar = window?.toolbar else { return [] }
        let visible = Set((toolbar.visibleItems ?? []).map(ObjectIdentifier.init))
        let spaces: Set<NSToolbarItem.Identifier> = [.space, .flexibleSpace]
        return toolbar.items
            .filter { !spaces.contains($0.itemIdentifier) && !visible.contains(ObjectIdentifier($0)) }
            .map { $0.label.isEmpty ? $0.itemIdentifier.rawValue : $0.label }
            .filter { !$0.lowercased().contains("spacer") && !$0.contains("splitViewSeparator") }
    }

    /// Window widths from the minimum up, each with several sidebar widths, inspector open
    /// and closed; logs any combination that pushes a toolbar item into the overflow menu.
    private static func sweepToolbar(_ window: NSWindow) async {
        guard let split = window.contentView?.firstSubview(of: NSSplitView.self) else { return log("no split view") }
        for (index, view) in (window.contentView?.allSubviews(of: NSSplitView.self) ?? []).enumerated() {
            log("split \(index): \(view.arrangedSubviews.map { String(format: "%.0f%@", $0.frame.width, $0.isHidden ? "h" : "") })")
        }
        if let toolbar = window.toolbar {
            for item in toolbar.items {
                guard let view = item.view, let host = view.superview else { continue }
                let frame = view.convert(view.bounds, to: nil)
                log(String(format: "item %@: x %.0f w %.0f (viewer w %.0f)", item.label.isEmpty ? item.itemIdentifier.rawValue : item.label,
                           frame.minX, frame.width, host.frame.width))
            }
        }
        let original = window.frame
        var checked = 0, overflowing = 0
        for inspector in [true, false] {
            log("inspector pass: \(inspector ? "open" : "closed")")
            if isInspectorPresented?() != inspector { toggleInspector(window); try? await Task.sleep(for: .seconds(0.6)) }
            for width in stride(from: 1100.0, through: 1720, by: 20) {
                var frame = window.frame
                frame.size.width = width
                window.setFrame(frame, display: true, animate: false)
                for sidebar in stride(from: 200.0, through: 360, by: 20) {
                    split.setPosition(sidebar, ofDividerAt: 0)
                    try? await Task.sleep(for: .milliseconds(120))
                    checked += 1
                    let hidden = hiddenToolbarItems(window)
                    if !hidden.isEmpty || sidebar == 240 {
                        if !hidden.isEmpty { overflowing += 1 }
                        log(String(format: "%@: window %.0f, sidebar %.0f (actual %.0f), inspector %@: %@",
                                   hidden.isEmpty ? "ok" : "overflow", width, sidebar, split.arrangedSubviews.first?.frame.width ?? 0,
                                   inspector ? "open" : "closed", hidden.joined(separator: ", ")))
                    }
                }
            }
        }
        split.setPosition(240, ofDividerAt: 0)
        window.setFrame(original, display: true, animate: false)
        log("toolbar sweep: \(checked) layouts, \(overflowing) with overflow")
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data(("PERFPROBE " + message + "\n").utf8))
    }

    final class FrameRecorder: NSObject {
        var stamps: [CFTimeInterval] = []
        var samples: [String] = []
        var sample: (() -> String)?
        @objc func tick(_ link: CADisplayLink) {
            stamps.append(link.timestamp)
            if let sample { samples.append(sample()) }
        }
    }
}
#endif
