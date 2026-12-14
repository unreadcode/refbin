import AppKit
import RefbinCore

/// `NSCollectionViewLayout` backed by `GalleryLayoutEngine` (masonry, justified, grid, list).
///
/// Frames are computed once per `prepare()` and bucketed into horizontal bands, so the
/// per-scroll `layoutAttributesForElements(in:)` query only touches nearby items even
/// with tens of thousands of assets.
final class GalleryLayout: NSCollectionViewLayout {
    var engine = GalleryLayoutEngine(mode: .masonry, metrics: .init(targetSize: 200)) {
        didSet { if engine.mode != oldValue.mode || engine.metrics != oldValue.metrics { invalidateLayout() } }
    }

    /// Aspect ratios (width / height) in display order. Set by the coordinator.
    var aspectRatios: [CGFloat] = [] {
        didSet { if aspectRatios != oldValue { invalidateLayout() } }
    }

    private var attributes: [NSCollectionViewLayoutAttributes] = []
    /// Item indices per 512 pt horizontal band, for fast rect queries.
    private var bands: [[Int]] = []
    private var contentHeight: CGFloat = 0
    private var preparedWidth: CGFloat = 0
    private static let bandHeight: CGFloat = 512

    /// Called when a new width is laid out (window resize, sidebar or inspector toggles).
    var onWidthChange: (() -> Void)?

    override func prepare() {
        super.prepare()
        #if DEBUG
        PerfProbe.layoutPrepares += 1
        #endif
        guard let collectionView else { return }
        let width = collectionView.enclosingScrollView?.contentView.bounds.width ?? collectionView.bounds.width
        let widthChanged = preparedWidth != 0 && width != preparedWidth
        preparedWidth = width
        let result = engine.layout(aspectRatios: aspectRatios, width: width)
        contentHeight = result.contentHeight

        // During a window resize this runs on every animation frame: reuse the attribute
        // objects (only frames change) and rebuild the bands in place.
        let frames = result.frames
        if attributes.count != frames.count {
            attributes = frames.indices.map { NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: $0, section: 0)) }
        }
        let bandCount = Int(contentHeight / Self.bandHeight) + 1
        if bands.count < bandCount {
            bands.append(contentsOf: Array(repeating: [], count: bandCount - bands.count))
        }
        for band in bands.indices { bands[band].removeAll(keepingCapacity: true) }
        for (index, frame) in frames.enumerated() {
            attributes[index].frame = frame
            let first = max(0, Int(frame.minY / Self.bandHeight))
            let last = min(bands.count - 1, Int(frame.maxY / Self.bandHeight))
            guard first <= last else { continue }
            for band in first...last { bands[band].append(index) }
        }
        if widthChanged { onWidthChange?() }
    }

    override var collectionViewContentSize: NSSize {
        let visibleHeight = collectionView?.enclosingScrollView?.contentView.bounds.height ?? 0
        return NSSize(width: preparedWidth, height: max(contentHeight, visibleHeight))
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard !attributes.isEmpty else { return [] }
        let first = max(0, Int(rect.minY / Self.bandHeight))
        let last = min(bands.count - 1, Int(rect.maxY / Self.bandHeight))
        guard last >= first else { return [] }
        var seen = Set<Int>()
        var result: [NSCollectionViewLayoutAttributes] = []
        for band in first...last {
            for index in bands[band] where seen.insert(index).inserted {
                if attributes[index].frame.intersects(rect) {
                    result.append(attributes[index])
                }
            }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != preparedWidth
    }

    func frame(at index: Int) -> CGRect? {
        attributes.indices.contains(index) ? attributes[index].frame : nil
    }

    var itemCount: Int { attributes.count }

    /// Index of the item visually nearest to `index` in `direction` (for arrow-key navigation).
    func neighbor(of index: Int, direction: NavigationDirection) -> Int? {
        guard let origin = frame(at: index) else { return nil }
        switch direction {
        case .left: return index > 0 ? index - 1 : nil
        case .right: return index + 1 < attributes.count ? index + 1 : nil
        case .up, .down:
            if engine.mode == .list {
                let next = direction == .up ? index - 1 : index + 1
                return attributes.indices.contains(next) ? next : nil
            }
            // Nearest item whose centre is above / below, weighted towards the same column.
            var best: (index: Int, score: CGFloat)?
            for (candidate, attribute) in attributes.enumerated() where candidate != index {
                let frame = attribute.frame
                let isBelow = frame.minY >= origin.maxY - 1
                let isAbove = frame.maxY <= origin.minY + 1
                guard direction == .down ? isBelow : isAbove else { continue }
                let dy = abs(frame.midY - origin.midY)
                let dx = abs(frame.midX - origin.midX)
                let score = dy + dx * 3
                if best == nil || score < best!.score { best = (candidate, score) }
            }
            return best?.index
        }
    }

    enum NavigationDirection {
        case left, right, up, down
    }
}
