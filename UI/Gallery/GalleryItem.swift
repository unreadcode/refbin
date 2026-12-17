import AppKit
import RefbinCore

/// Shared thumbnail-loading behaviour for gallery cells. Loads are cancelled when the
/// cell is reused or scrolls off screen, so off-screen images never keep decoding.
class GalleryBaseItem: NSCollectionViewItem {
    let thumbnailView = ThumbnailLayerView()
    private var loadTask: Task<Void, Never>?
    /// What `loadTask` is fetching: the same request is left running when a cell is refreshed.
    private var loadingKey: String?
    private(set) var representedID: AssetID?

    /// - Parameter deferSharp: the gallery is mid-resize: show any size already in memory
    ///   (or decode the small one) and leave sharper sizes for when the resize settles.
    func loadThumbnail(asset: Asset, thumbnails: ThumbnailService, pixelEdge: CGFloat, deferSharp: Bool = false) {
        var size = ThumbnailSize.fitting(pixels: pixelEdge)
        let changedAsset = representedID != asset.id
        if let cached = thumbnails.cachedThumbnail(for: asset, size: size) {
            cancelLoading()
            representedID = asset.id
            thumbnailView.image = cached
            return
        }
        if deferSharp {
            if !changedAsset, thumbnailView.image != nil { return }
            if let any = ThumbnailSize.allCases.reversed().lazy.compactMap({ thumbnails.cachedThumbnail(for: asset, size: $0) }).first {
                cancelLoading()
                representedID = asset.id
                thumbnailView.image = any
                return
            }
            size = .small
        }
        // Refreshing a cell (e.g. indexing updated the asset's fields) must not restart a
        // load that is already fetching exactly this thumbnail.
        let key = "\(asset.id ?? 0)_\(asset.fileSize)_\(asset.fileModifiedAt.timeIntervalSince1970)_\(size.rawValue)"
        if !changedAsset, loadTask != nil, loadingKey == key { return }
        cancelLoading()
        representedID = asset.id
        #if DEBUG
        PerfProbe.thumbnailRequests += 1
        #endif
        // Keep the previous (smaller) image while zooming in; clear it for a different asset.
        if changedAsset { thumbnailView.image = nil }
        let id = asset.id
        loadingKey = key
        loadTask = Task { [weak self] in
            let image = try? await thumbnails.thumbnail(for: asset, size: size)
            guard !Task.isCancelled, let self else { return }
            self.loadTask = nil
            self.loadingKey = nil
            guard let image, self.representedID == id else { return }
            self.thumbnailView.image = image
        }
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        loadingKey = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelLoading()
        representedID = nil
        thumbnailView.image = nil
    }

    override var isSelected: Bool {
        didSet { selectionChanged() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { selectionChanged() }
    }

    var isVisuallySelected: Bool { isSelected || highlightState == .forSelection }

    func selectionChanged() {}
}

/// Root view of gallery cells. The layout already fixes every cell's frame, so skip the
/// Auto Layout fitting NSCollectionView otherwise runs for each visible cell on every
/// layout pass (each frame of a window resize).
final class GalleryCellView: NSView {
    // AppKit implements this in a private NSView category (NSCollectionViewReusable), so it
    // is replaced by selector rather than with `override`.
    @objc(preferredLayoutAttributesFittingAttributes:)
    func fixedLayoutAttributes(_ attributes: NSCollectionViewLayoutAttributes) -> NSCollectionViewLayoutAttributes {
        attributes
    }
}

/// Card for masonry / justified / grid: the image fills a rounded card whose frame already
/// has the image's aspect ratio (no letterboxing), with name and info below.
final class GalleryCardItem: GalleryBaseItem {
    static let identifier = NSUserInterfaceItemIdentifier("GalleryCardItem")

    private let nameLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let badge = KindBadgeView()
    private var captionHeight: CGFloat = 34

    override func loadView() {
        let root = GalleryCellView()
        root.wantsLayer = true
        for label in [nameLabel, infoLabel] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(label)
        }
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        nameLabel.textColor = .labelColor
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        infoLabel.textColor = .tertiaryLabelColor
        root.addSubview(thumbnailView)
        root.addSubview(badge)
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let cardHeight = max(0, bounds.height - captionHeight)
        // NSView is not flipped: y = 0 is the bottom edge.
        thumbnailView.frame = CGRect(x: 0, y: captionHeight, width: bounds.width, height: cardHeight)
        badge.frame = CGRect(x: 6, y: captionHeight + 6, width: 26, height: 18)
        nameLabel.frame = CGRect(x: 2, y: captionHeight - 19, width: bounds.width - 4, height: 15)
        infoLabel.frame = CGRect(x: 2, y: 1, width: bounds.width - 4, height: 13)
    }

    func configure(asset: Asset, thumbnails: ThumbnailService, cardSize: CGSize, scale: CGFloat, fill: Bool,
                   captionHeight: CGFloat, deferSharp: Bool = false) {
        self.captionHeight = captionHeight
        nameLabel.stringValue = asset.fileName
        infoLabel.stringValue = GalleryFormatting.info(for: asset)
        nameLabel.isHidden = captionHeight == 0
        infoLabel.isHidden = captionHeight == 0
        view.toolTip = asset.fileName
        badge.show(asset.kind)
        thumbnailView.fillsBounds = fill
        view.needsLayout = true
        loadThumbnail(asset: asset, thumbnails: thumbnails, pixelEdge: max(cardSize.width, cardSize.height) * scale,
                      deferSharp: deferSharp)
    }

    override func selectionChanged() {
        thumbnailView.isSelected = isVisuallySelected
        nameLabel.textColor = isVisuallySelected ? .controlAccentColor : .labelColor
    }
}

/// Compact list row: small thumbnail, name, dimensions, format, size, modified date.
final class GalleryListItem: GalleryBaseItem {
    static let identifier = NSUserInterfaceItemIdentifier("GalleryListItem")

    private let nameLabel = NSTextField(labelWithString: "")
    private let dimensionsLabel = NSTextField(labelWithString: "")
    private let formatLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")

    override func loadView() {
        let root = GalleryCellView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 6
        thumbnailView.cornerRadius = 4
        thumbnailView.showsSelectionRing = false
        root.addSubview(thumbnailView)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.font = .systemFont(ofSize: 12.5)
        for label in [dimensionsLabel, formatLabel, sizeLabel, dateLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .right
            label.lineBreakMode = .byTruncatingTail
        }
        for label in [nameLabel, dimensionsLabel, formatLabel, sizeLabel, dateLabel] {
            label.maximumNumberOfLines = 1
            root.addSubview(label)
        }
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let thumb: CGFloat = bounds.height - 8
        thumbnailView.frame = CGRect(x: 8, y: 4, width: thumb, height: thumb)
        let textY = (bounds.height - 16) / 2
        // Fixed-width columns from the right; the name takes what is left.
        let columns: [(NSTextField, CGFloat)] = [(dateLabel, 140), (sizeLabel, 80), (formatLabel, 56), (dimensionsLabel, 100)]
        var x = bounds.width - 12
        for (label, width) in columns {
            let visible = x - width > 260
            label.isHidden = !visible
            guard visible else { continue }
            x -= width
            label.frame = CGRect(x: x, y: textY, width: width - 8, height: 16)
        }
        let nameX = thumbnailView.frame.maxX + 10
        nameLabel.frame = CGRect(x: nameX, y: textY, width: max(0, x - nameX - 8), height: 16)
    }

    func configure(asset: Asset, thumbnails: ThumbnailService, rowHeight: CGFloat, scale: CGFloat) {
        nameLabel.stringValue = asset.fileName
        dimensionsLabel.stringValue = GalleryFormatting.dimensions(for: asset) ?? "—"
        formatLabel.stringValue = asset.fileExtension.uppercased()
        sizeLabel.stringValue = ByteCountFormatter.string(fromByteCount: asset.fileSize, countStyle: .file)
        dateLabel.stringValue = asset.fileModifiedAt.formatted(date: .abbreviated, time: .shortened)
        thumbnailView.fillsBounds = false
        loadThumbnail(asset: asset, thumbnails: thumbnails, pixelEdge: rowHeight * scale)
    }

    override func selectionChanged() {
        view.layer?.backgroundColor = isVisuallySelected
            ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            : NSColor.clear.cgColor
    }
}

enum GalleryFormatting {
    static func dimensions(for asset: Asset) -> String? {
        guard let width = asset.width, let height = asset.height else { return nil }
        return "\(width) × \(height)"
    }

    static func info(for asset: Asset) -> String {
        let type = asset.fileExtension.uppercased()
        if let dimensions = dimensions(for: asset) {
            return "\(dimensions) · \(type)"
        }
        return type
    }

    /// 1:05 / 1:02:03
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let (hours, minutes, secs) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// SF Symbol marking non-image media on a tile, if any.
    static func badgeSymbol(for kind: AssetKind) -> String? {
        switch kind {
        case .video: "play.fill"
        case .audio: "waveform"
        case .font: "textformat"
        case .design: "paintbrush.pointed.fill"
        default: nil
        }
    }
}

/// Small dark pill in a tile's corner identifying videos, audio, fonts and design files.
final class KindBadgeView: NSView {
    private let imageView = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = 9
        imageView.contentTintColor = .white
        imageView.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ kind: AssetKind) {
        guard let symbol = GalleryFormatting.badgeSymbol(for: kind) else {
            isHidden = true
            return
        }
        isHidden = false
        imageView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: kind.localizedName)
        toolTip = kind.localizedName
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds.insetBy(dx: 4, dy: 3)
    }
}

/// Draws a `CGImage` via `CALayer.contents` (GPU-composited, no redraw on scroll).
/// `fillsBounds` = aspect-fill inside a rounded card; otherwise aspect-fit on a soft background.
final class ThumbnailLayerView: NSView {
    private let imageLayer = CALayer()
    /// Checkerboard under images with transparency, sized to the drawn picture.
    private let backingLayer = CALayer()
    private let ringLayer = CALayer()

    var image: CGImage? {
        didSet {
            imageLayer.contents = image
            let transparent = image?.hasAlphaChannel ?? false
            if transparent != !backingLayer.isHidden {
                backingLayer.isHidden = !transparent
                needsLayout = true
            }
            updateAppearance()
        }
    }

    var fillsBounds = true {
        didSet {
            guard fillsBounds != oldValue else { return }
            imageLayer.contentsGravity = fillsBounds ? .resizeAspectFill : .resizeAspect
            needsLayout = true
            updateAppearance()
        }
    }

    var cornerRadius: CGFloat = 8 {
        didSet { needsLayout = true }
    }

    var showsSelectionRing = true
    var isSelected = false {
        didSet { updateAppearance() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        ringLayer.actions = ["bounds": NSNull(), "position": NSNull(), "borderWidth": NSNull()]
        backingLayer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        backingLayer.masksToBounds = true
        backingLayer.isHidden = true
        layer?.addSublayer(backingLayer)
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(ringLayer)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        let inset: CGFloat = fillsBounds ? 0 : 6
        imageLayer.frame = bounds.insetBy(dx: inset, dy: inset)
        imageLayer.cornerRadius = fillsBounds ? cornerRadius : 2
        if !backingLayer.isHidden {
            backingLayer.frame = drawnImageRect(in: imageLayer.frame)
            backingLayer.cornerRadius = imageLayer.cornerRadius
        }
        layer?.cornerRadius = cornerRadius
        ringLayer.frame = bounds.insetBy(dx: -3, dy: -3)
        ringLayer.cornerRadius = cornerRadius + 3
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    /// Where the picture lands inside `rect`: all of it when filling, the aspect-fit
    /// rectangle otherwise.
    private func drawnImageRect(in rect: CGRect) -> CGRect {
        guard !fillsBounds, let image, image.width > 0, image.height > 0 else { return rect }
        let scale = min(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func updateAppearance() {
        if !backingLayer.isHidden {
            backingLayer.backgroundColor = Checkerboard.patternColor(for: effectiveAppearance)
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Placeholder tint while loading; letterbox tint only in fit mode.
            let showsBackground = !fillsBounds || image == nil
            layer?.backgroundColor = showsBackground
                ? NSColor.quaternaryLabelColor.withAlphaComponent(0.1).cgColor
                : NSColor.clear.cgColor
            ringLayer.borderColor = NSColor.controlAccentColor.cgColor
            ringLayer.borderWidth = showsSelectionRing && isSelected ? 3 : 0
        }
    }
}
