import Foundation

/// A palette distilled from several images, exportable as code (Palette Board › Copy Palette).
public struct ExportPalette: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        /// Code-friendly English name: `blue`, `blue-2`, …
        public var name: String
        public var hex: String
        /// Share of the selected images this colour covers, 0…1.
        public var weight: Double
    }

    public var entries: [Entry]

    public enum Format: String, CaseIterable, Sendable {
        case cssVariables, tailwind, swiftUI, svg
    }

    /// Merges the images' dominant colours (closer than ΔE₀₀ 10 count as one), weighting
    /// each image equally, and keeps the `limit` most prominent.
    public init(images: [[DominantColor]], limit: Int = 10) {
        // Each cluster: total weight, and the single heaviest colour as its representative.
        var clusters: [(color: LabColor, weight: Double, heaviest: Double)] = []
        let share = 1 / Double(max(images.count, 1))
        for palette in images {
            for dominant in palette {
                let weight = dominant.ratio * share
                if let index = clusters.firstIndex(where: { $0.color.deltaE2000(to: dominant.color) < 10 }) {
                    if weight > clusters[index].heaviest {
                        clusters[index].color = dominant.color
                        clusters[index].heaviest = weight
                    }
                    clusters[index].weight += weight
                } else {
                    clusters.append((dominant.color, weight, weight))
                }
            }
        }
        let ranked = clusters.sorted { $0.weight > $1.weight }.prefix(limit)
        var used: [String: Int] = [:]
        entries = ranked.map { cluster in
            let base = ColorName.nearest(to: cluster.color).rawValue
            used[base, default: 0] += 1
            let name = used[base]! == 1 ? base : "\(base)-\(used[base]!)"
            return Entry(name: name, hex: cluster.color.hex, weight: cluster.weight)
        }
    }

    public init(entries: [Entry]) {
        self.entries = entries
    }

    public func code(_ format: Format) -> String {
        switch format {
        case .cssVariables:
            let lines = entries.map { "  --color-\($0.name): \($0.hex);" }
            return ":root {\n" + lines.joined(separator: "\n") + "\n}\n"
        case .tailwind:
            let lines = entries.map { "          '\($0.name)': '\($0.hex)'," }
            return """
                // tailwind.config.js — use as bg-palette-\(entries.first?.name ?? "blue"), text-palette-…
                module.exports = {
                  theme: {
                    extend: {
                      colors: {
                        palette: {
                \(lines.joined(separator: "\n"))
                        },
                      },
                    },
                  },
                }

                """
        case .swiftUI:
            let lines = entries.map { entry -> String in
                let (r, g, b) = Self.components(entry.hex)
                return "    static let \(Self.identifier(entry.name)) = Color(red: \(Self.decimal(r)), green: \(Self.decimal(g)), blue: \(Self.decimal(b))) // \(entry.hex)"
            }
            return "import SwiftUI\n\nextension Color {\n" + lines.joined(separator: "\n") + "\n}\n"
        case .svg:
            let width = 120, height = 150
            let swatches = entries.enumerated().map { index, entry -> String in
                let x = index * width
                let (r, g, b) = Self.components(entry.hex)
                let ink = 0.299 * r + 0.587 * g + 0.114 * b > 0.6 ? "#1D1D1F" : "#FFFFFF"
                return """
                      <g transform="translate(\(x) 0)">
                        <rect width="\(width)" height="\(height)" fill="\(entry.hex)"/>
                        <text x="12" y="\(height - 30)" fill="\(ink)" font-size="13" font-weight="600">\(entry.name)</text>
                        <text x="12" y="\(height - 12)" fill="\(ink)" font-size="12">\(entry.hex)</text>
                      </g>
                    """
            }
            let total = max(entries.count, 1) * width
            return """
                <svg xmlns="http://www.w3.org/2000/svg" width="\(total)" height="\(height)" viewBox="0 0 \(total) \(height)" font-family="-apple-system, Helvetica, Arial, sans-serif">
                \(swatches.joined(separator: "\n"))
                </svg>

                """
        }
    }

    /// `blue-2` → `paletteBlue2`.
    static func identifier(_ name: String) -> String {
        "palette" + name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    static func components(_ hex: String) -> (Double, Double, Double) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return (0, 0, 0) }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    static func decimal(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}
