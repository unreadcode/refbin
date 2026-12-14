import AppKit
import SwiftUI

/// Restrained checkerboard behind images with transparency (PNG, SVG, cut-outs), so dark
/// line art stays visible in dark mode and white art in light mode. Mid-grey squares in
/// dark mode: dark enough to sit quietly in the dark UI, light enough for black strokes.
enum Checkerboard {
    /// Side of one square, in points.
    static let square: CGFloat = 8

    static func colors(dark: Bool) -> (NSColor, NSColor) {
        dark
            ? (NSColor(srgbRed: 0.34, green: 0.34, blue: 0.36, alpha: 1), NSColor(srgbRed: 0.28, green: 0.28, blue: 0.30, alpha: 1))
            : (NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), NSColor(srgbRed: 0.91, green: 0.91, blue: 0.92, alpha: 1))
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    @MainActor private static var patterns: [Bool: CGColor] = [:]

    /// Tiling pattern colour for `CALayer.backgroundColor`.
    @MainActor
    static func patternColor(for appearance: NSAppearance) -> CGColor {
        let dark = isDark(appearance)
        if let cached = patterns[dark] { return cached }
        let (light, shade) = colors(dark: dark)
        let tile = NSImage(size: NSSize(width: square * 2, height: square * 2), flipped: false) { rect in
            light.setFill(); rect.fill()
            shade.setFill()
            NSRect(x: 0, y: 0, width: square, height: square).fill()
            NSRect(x: square, y: square, width: square, height: square).fill()
            return true
        }
        let color = NSColor(patternImage: tile).cgColor
        patterns[dark] = color
        return color
    }
}

extension CGImage {
    /// The image has an alpha channel (it may still be fully opaque).
    var hasAlphaChannel: Bool {
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast: true
        default: false
        }
    }
}

/// SwiftUI checkerboard filling its frame; use as the `.background` of an image.
struct CheckerboardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let (light, shade) = Checkerboard.colors(dark: colorScheme == .dark)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: light)))
            var squares = Path()
            let side = Checkerboard.square
            for row in 0..<Int((size.height / side).rounded(.up)) {
                for column in 0..<Int((size.width / side).rounded(.up)) where (row + column) % 2 == 0 {
                    squares.addRect(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side))
                }
            }
            context.fill(squares, with: .color(Color(nsColor: shade)))
        }
        .accessibilityHidden(true)
    }
}
