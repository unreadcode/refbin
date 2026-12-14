import CoreGraphics
import Foundation

/// One representative colour of an image and the share of pixels it stands for.
public struct DominantColor: Codable, Sendable, Hashable {
    public var color: LabColor
    /// Fraction of (opaque) pixels in this colour's cluster, 0...1.
    public var ratio: Double

    public init(color: LabColor, ratio: Double) {
        self.color = color
        self.ratio = ratio
    }
}

/// Extracts 3–5 dominant colours with k-means in CIELAB.
///
/// The image is first redrawn at 64×64 (about 4k pixels), so cost and memory are tiny
/// and independent of the source size. Seeding is deterministic (most populated coarse
/// cells), so the same image always yields the same palette.
public enum DominantColorExtractor {
    static let sampleEdge = 64
    static let maximumColors = 5
    /// Clusters closer than this (ΔE₀₀) are merged: they read as one colour.
    static let mergeDistance = 8.0
    /// Clusters smaller than this are dropped unless needed to reach the minimum.
    static let minimumRatio = 0.03
    static let minimumColors = 3

    public static func extract(from image: CGImage) -> [DominantColor] {
        let pixels = samplePixels(image)
        guard !pixels.isEmpty else { return [] }

        var centers = seeds(for: pixels, count: maximumColors)
        var assignment = [Int](repeating: 0, count: pixels.count)
        for _ in 0..<10 {
            var changed = false
            for (index, pixel) in pixels.enumerated() {
                let nearest = nearestCenter(pixel, centers)
                if nearest != assignment[index] {
                    assignment[index] = nearest
                    changed = true
                }
            }
            var sums = [(l: Double, a: Double, b: Double, n: Int)](repeating: (0, 0, 0, 0), count: centers.count)
            for (index, pixel) in pixels.enumerated() {
                let c = assignment[index]
                sums[c].l += pixel.l; sums[c].a += pixel.a; sums[c].b += pixel.b; sums[c].n += 1
            }
            for c in centers.indices where sums[c].n > 0 {
                let n = Double(sums[c].n)
                centers[c] = LabColor(l: sums[c].l / n, a: sums[c].a / n, b: sums[c].b / n)
            }
            if !changed { break }
        }

        var counts = [Int](repeating: 0, count: centers.count)
        for c in assignment { counts[c] += 1 }
        var clusters = centers.indices
            .filter { counts[$0] > 0 }
            .map { DominantColor(color: centers[$0], ratio: Double(counts[$0]) / Double(pixels.count)) }
            .sorted { $0.ratio > $1.ratio }

        clusters = merge(clusters)
        let significant = clusters.filter { $0.ratio >= minimumRatio }
        let kept = significant.count >= minimumColors ? significant : Array(clusters.prefix(minimumColors))
        return Array(kept.prefix(maximumColors))
    }

    // MARK: - Steps

    /// Opaque pixels of a 64×64 sRGB redraw, converted to Lab.
    static func samplePixels(_ image: CGImage) -> [LabColor] {
        let edge = sampleEdge
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
        guard let data = context.data else { return [] }
        let bytes = data.bindMemory(to: UInt8.self, capacity: edge * edge * 4)

        var pixels: [LabColor] = []
        pixels.reserveCapacity(edge * edge)
        for i in 0..<(edge * edge) {
            let alpha = Double(bytes[i * 4 + 3])
            guard alpha >= 128 else { continue } // transparent areas are not part of the palette
            let scale = 255 / alpha
            pixels.append(LabColor(
                red: min(Double(bytes[i * 4]) * scale / 255, 1),
                green: min(Double(bytes[i * 4 + 1]) * scale / 255, 1),
                blue: min(Double(bytes[i * 4 + 2]) * scale / 255, 1)
            ))
        }
        return pixels
    }

    /// Means of the most populated coarse Lab cells, skipping cells too close to a chosen seed.
    static func seeds(for pixels: [LabColor], count: Int) -> [LabColor] {
        var cells: [Int: (l: Double, a: Double, b: Double, n: Int)] = [:]
        for p in pixels {
            let key = ColorBucket.id(for: p)
            var cell = cells[key] ?? (0, 0, 0, 0)
            cell.l += p.l; cell.a += p.a; cell.b += p.b; cell.n += 1
            cells[key] = cell
        }
        let ranked = cells
            .sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }
            .map { cell -> LabColor in
                let n = Double(cell.value.n)
                return LabColor(l: cell.value.l / n, a: cell.value.a / n, b: cell.value.b / n)
            }
        var chosen: [LabColor] = []
        for candidate in ranked where chosen.count < count {
            if chosen.allSatisfy({ $0.distance76(to: candidate) > 12 }) { chosen.append(candidate) }
        }
        for candidate in ranked where chosen.count < count && !chosen.contains(candidate) {
            chosen.append(candidate)
        }
        return chosen
    }

    private static func nearestCenter(_ pixel: LabColor, _ centers: [LabColor]) -> Int {
        var best = 0
        var bestDistance = Double.infinity
        for (index, center) in centers.enumerated() {
            let dl = pixel.l - center.l, da = pixel.a - center.a, db = pixel.b - center.b
            let d = dl * dl + da * da + db * db
            if d < bestDistance { bestDistance = d; best = index }
        }
        return best
    }

    /// Greedily folds clusters that are perceptually the same colour into the larger one.
    static func merge(_ clusters: [DominantColor]) -> [DominantColor] {
        var result: [DominantColor] = []
        for cluster in clusters { // largest first
            if let index = result.firstIndex(where: { $0.color.deltaE2000(to: cluster.color) < mergeDistance }) {
                let total = result[index].ratio + cluster.ratio
                let w1 = result[index].ratio / total, w2 = cluster.ratio / total
                let a = result[index].color, b = cluster.color
                result[index] = DominantColor(
                    color: LabColor(l: a.l * w1 + b.l * w2, a: a.a * w1 + b.a * w2, b: a.b * w1 + b.b * w2),
                    ratio: total)
            } else {
                result.append(cluster)
            }
        }
        return result.sorted { $0.ratio > $1.ratio }
    }
}
