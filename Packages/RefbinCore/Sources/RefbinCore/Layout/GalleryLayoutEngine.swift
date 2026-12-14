import CoreGraphics
import Foundation

/// The gallery's presentation modes.
public enum GalleryViewMode: String, CaseIterable, Sendable, Codable {
    case masonry
    case justified
    case grid
    case list

    public var localizedName: String {
        switch self {
        case .masonry: String(localized: "Waterfall", bundle: .module)
        case .justified: String(localized: "Justified", bundle: .module)
        case .grid: String(localized: "Grid", bundle: .module)
        case .list: String(localized: "List", bundle: .module)
        }
    }

    public var systemImage: String {
        switch self {
        case .masonry: "rectangle.3.group"
        case .justified: "rectangle.split.3x1"
        case .grid: "square.grid.3x3"
        case .list: "list.bullet"
        }
    }
}

/// Pure layout math for every gallery mode, kept in Core so it can be unit tested and
/// reused (e.g. by a future plugin `ImageGrid`). Inputs are aspect ratios (width / height);
/// unknown ratios should be passed as 1.
public struct GalleryLayoutEngine: Sendable {
    public struct Metrics: Sendable, Equatable {
        /// Masonry / grid: target column width. Justified: target row height. List: ignored.
        public var targetSize: CGFloat
        public var spacing: CGFloat
        public var insets: CGFloat
        /// Height of the name / info caption under each card (masonry, grid, justified).
        public var captionHeight: CGFloat
        public var listRowHeight: CGFloat

        public init(
            targetSize: CGFloat,
            spacing: CGFloat = 14,
            insets: CGFloat = 16,
            captionHeight: CGFloat = 34,
            listRowHeight: CGFloat = 44
        ) {
            self.targetSize = targetSize
            self.spacing = spacing
            self.insets = insets
            self.captionHeight = captionHeight
            self.listRowHeight = listRowHeight
        }
    }

    public struct Result: Sendable, Equatable {
        /// Full item frames (card + caption).
        public var frames: [CGRect]
        public var contentHeight: CGFloat
    }

    /// Ratios outside this range are clamped so panoramas and slivers stay usable.
    public static let aspectRange: ClosedRange<CGFloat> = 0.25...4

    public var mode: GalleryViewMode
    public var metrics: Metrics

    public init(mode: GalleryViewMode, metrics: Metrics) {
        self.mode = mode
        self.metrics = metrics
    }

    public func layout(aspectRatios: [CGFloat], width: CGFloat) -> Result {
        let available = max(1, width - metrics.insets * 2)
        switch mode {
        case .masonry: return masonry(aspectRatios, available)
        case .justified: return justified(aspectRatios, available)
        case .grid: return grid(aspectRatios.count, available)
        case .list: return list(aspectRatios.count, available)
        }
    }

    static func clamp(_ ratio: CGFloat) -> CGFloat {
        guard ratio.isFinite, ratio > 0 else { return 1 }
        return min(max(ratio, aspectRange.lowerBound), aspectRange.upperBound)
    }

    private func columns(_ available: CGFloat) -> (count: Int, width: CGFloat) {
        let target = max(40, metrics.targetSize)
        let count = max(1, Int((available + metrics.spacing) / (target + metrics.spacing)))
        let width = (available - metrics.spacing * CGFloat(count - 1)) / CGFloat(count)
        return (count, floor(width))
    }

    private func masonry(_ ratios: [CGFloat], _ available: CGFloat) -> Result {
        let (count, columnWidth) = columns(available)
        var heights = [CGFloat](repeating: metrics.insets, count: count)
        var frames: [CGRect] = []
        frames.reserveCapacity(ratios.count)
        for ratio in ratios {
            // Shortest column; ties go left so the first row fills left to right.
            var column = 0
            for index in 1..<count where heights[index] < heights[column] {
                column = index
            }
            let cardHeight = (columnWidth / Self.clamp(ratio)).rounded()
            let x = metrics.insets + CGFloat(column) * (columnWidth + metrics.spacing)
            let frame = CGRect(x: x, y: heights[column], width: columnWidth, height: cardHeight + metrics.captionHeight)
            frames.append(frame)
            heights[column] = frame.maxY + metrics.spacing
        }
        let maxHeight = heights.max() ?? metrics.insets
        return Result(frames: frames, contentHeight: ratios.isEmpty ? 0 : maxHeight - metrics.spacing + metrics.insets)
    }

    private func justified(_ ratios: [CGFloat], _ available: CGFloat) -> Result {
        let targetHeight = max(40, metrics.targetSize)
        var frames: [CGRect] = []
        frames.reserveCapacity(ratios.count)
        var y = metrics.insets
        var row: [CGFloat] = []

        func flush(isLast: Bool) {
            guard !row.isEmpty else { return }
            let gaps = metrics.spacing * CGFloat(row.count - 1)
            let naturalWidth = row.reduce(0) { $0 + $1 * targetHeight }
            // Stretch every full row to the exact width; the last row keeps the target height.
            let scale = isLast && naturalWidth + gaps < available ? 1 : (available - gaps) / naturalWidth
            let height = (targetHeight * scale).rounded()
            var x = metrics.insets
            for (index, ratio) in row.enumerated() {
                let isRowEnd = index == row.count - 1 && scale != 1
                // The last item absorbs rounding so the right edge is flush.
                let width = isRowEnd ? metrics.insets + available - x : (ratio * targetHeight * scale).rounded()
                frames.append(CGRect(x: x, y: y, width: width, height: height + metrics.captionHeight))
                x += width + metrics.spacing
            }
            y += height + metrics.captionHeight + metrics.spacing
            row.removeAll(keepingCapacity: true)
        }

        for ratio in ratios {
            row.append(Self.clamp(ratio))
            let width = row.reduce(0) { $0 + $1 * targetHeight } + metrics.spacing * CGFloat(row.count - 1)
            if width >= available { flush(isLast: false) }
        }
        flush(isLast: true)
        return Result(frames: frames, contentHeight: ratios.isEmpty ? 0 : y - metrics.spacing + metrics.insets)
    }

    private func grid(_ count: Int, _ available: CGFloat) -> Result {
        let (columns, side) = columns(available)
        var frames: [CGRect] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            let column = index % columns
            let row = index / columns
            frames.append(CGRect(
                x: metrics.insets + CGFloat(column) * (side + metrics.spacing),
                y: metrics.insets + CGFloat(row) * (side + metrics.captionHeight + metrics.spacing),
                width: side,
                height: side + metrics.captionHeight
            ))
        }
        let rows = (count + columns - 1) / columns
        let height = rows == 0 ? 0 : metrics.insets * 2 + CGFloat(rows) * (side + metrics.captionHeight) + CGFloat(rows - 1) * metrics.spacing
        return Result(frames: frames, contentHeight: height)
    }

    private func list(_ count: Int, _ available: CGFloat) -> Result {
        let rowHeight = metrics.listRowHeight
        let frames = (0..<count).map { index in
            CGRect(x: metrics.insets, y: metrics.insets / 2 + CGFloat(index) * rowHeight, width: available, height: rowHeight)
        }
        return Result(frames: frames, contentHeight: count == 0 ? 0 : CGFloat(count) * rowHeight + metrics.insets)
    }
}
