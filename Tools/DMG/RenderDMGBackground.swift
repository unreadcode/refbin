// Draws the DMG installer window background at 1x and 2x, in the night indigo palette of
// the app icon. The packaging script combines both into one HiDPI background.tiff.
//
//   swift Tools/DMG/RenderDMGBackground.swift <out-dir> <AppIcon.appiconset> <version>
//
// Geometry is shared with scripts/package_dmg.sh: the window is 660 × 420 pt, Refbin.app
// sits centred at (170, 240) and Applications at (490, 240), both as 128 pt icons.

import AppKit

let size = CGSize(width: 660, height: 420)
let appCenter = CGPoint(x: 170, y: 240)
let applicationsCenter = CGPoint(x: 490, y: 240)
/// Finder centres an item's name this far below a 128 pt icon's centre.
let labelOffset: CGFloat = 87

let args = CommandLine.arguments
guard args.count == 4 else {
    FileHandle.standardError.write("usage: RenderDMGBackground.swift <out-dir> <AppIcon.appiconset> <version>\n".data(using: .utf8)!)
    exit(64)
}
let outDir = URL(fileURLWithPath: args[1])
let iconURL = URL(fileURLWithPath: args[2]).appendingPathComponent("icon_256x256@2x.png")
let version = args[3]

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Deterministic noise, so every run produces identical images.
struct SplitMix { var state: UInt64; mutating func next() -> Double {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
} }

func draw(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size // 72 dpi at 1x, 144 dpi at 2x: Finder maps both onto the same 660 × 420 pt.
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let ctx = context.cgContext
    // Top-left origin, matching Finder's icon positions.
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    let flipped = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.current = flipped

    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func gradient(_ colors: [NSColor], _ locations: [CGFloat]? = nil) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: locations)!
    }

    // Night indigo field, lighter at the top like the icon plate.
    ctx.drawLinearGradient(gradient([rgb(0x2A2870), rgb(0x1A1A48), rgb(0x111131)], [0, 0.55, 1]),
                           start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
    // Soft glow behind the header and a cooler one low on the right.
    ctx.drawRadialGradient(gradient([rgb(0x6E6CE0, 0.34), rgb(0x6E6CE0, 0)]),
                           startCenter: CGPoint(x: 330, y: 40), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 40), endRadius: 300, options: [])
    ctx.drawRadialGradient(gradient([rgb(0x3FB8A8, 0.10), rgb(0x3FB8A8, 0)]),
                           startCenter: CGPoint(x: 560, y: 400), startRadius: 0,
                           endCenter: CGPoint(x: 560, y: 400), endRadius: 260, options: [])

    // Frosted grain: fine, faint specks at device resolution.
    var random = SplitMix(state: 0x5EED)
    let pixel = 1 / scale
    for _ in 0..<Int(size.width * size.height * 0.10 * scale * scale) {
        let x = CGFloat(random.next()) * size.width, y = CGFloat(random.next()) * size.height
        let light = random.next() > 0.5
        ctx.setFillColor((light ? NSColor.white : NSColor.black).withAlphaComponent(0.035).cgColor)
        ctx.fill(CGRect(x: (x * scale).rounded(.down) / scale, y: (y * scale).rounded(.down) / scale, width: pixel, height: pixel))
    }

    // Header: icon, wordmark, instruction.
    if let icon = NSImage(contentsOf: iconURL) {
        icon.draw(in: CGRect(x: 233, y: 30, width: 52, height: 52))
    }
    let title = NSAttributedString(string: "Refbin", attributes: [
        .font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: rgb(0xFFFFFF, 0.96), .kern: 0.2])
    title.draw(at: CGPoint(x: 295, y: 36))
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    NSAttributedString(string: "Drag Refbin to Applications to install", attributes: [
        .font: NSFont.systemFont(ofSize: 13.5, weight: .medium), .foregroundColor: rgb(0xFFFFFF, 0.78),
        .paragraphStyle: paragraph]).draw(in: CGRect(x: 0, y: 98, width: size.width, height: 20))
    NSAttributedString(string: "将 Refbin 拖到「应用程序」即可完成安装", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular), .foregroundColor: rgb(0xFFFFFF, 0.50),
        .paragraphStyle: paragraph]).draw(in: CGRect(x: 0, y: 119, width: size.width, height: 18))

    // Frosted wells behind the two icons and their labels.
    for center in [appCenter, applicationsCenter] {
        let well = CGRect(x: center.x - 82, y: center.y - 80, width: 164, height: 188)
        let path = CGPath(roundedRect: well, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.085), rgb(0xFFFFFF, 0.035)]),
                               start: CGPoint(x: 0, y: well.minY), end: CGPoint(x: 0, y: well.maxY), options: [])
        ctx.restoreGState()
        // Rim lit from above, like the icon.
        ctx.saveGState()
        ctx.addPath(path); ctx.setLineWidth(1); ctx.replacePathWithStrokedPath(); ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0.06)]),
                               start: CGPoint(x: 0, y: well.minY), end: CGPoint(x: 0, y: well.maxY), options: [])
        ctx.restoreGState()
    }

    // Finder draws item names black in light mode and white in dark mode, and the colour cannot
    // be set. A lavender pill of relative luminance ≈ 0.18 behind each name gives both about 4.6:1.
    for center in [appCenter, applicationsCenter] {
        let pill = CGRect(x: center.x - 62, y: center.y + labelOffset - 11, width: 124, height: 22)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 11, cornerHeight: 11, transform: nil))
        ctx.setFillColor(rgb(0x7471A2).cgColor)
        ctx.fillPath()
    }

    // Arrow from the app to Applications: dashed shaft, solid head, coral → amber → mint
    // like the cards in the icon. It stays clear of both wells.
    let y = appCenter.y
    let start = appCenter.x + 98, tip = applicationsCenter.x - 98
    let headLength: CGFloat = 15, headHalf: CGFloat = 9
    let arrowColors = gradient([rgb(0xFF8F7E), rgb(0xFFC55C), rgb(0x6FE0C4)], [0, 0.5, 1])
    ctx.saveGState()
    // Dots of the shaft, evenly spaced up to the head.
    let shaftEnd = tip - headLength - 8, spacing: CGFloat = 9.5, radius: CGFloat = 2
    let count = Int(((shaftEnd - start) / spacing).rounded(.down))
    let offset = start + (shaftEnd - start - CGFloat(count) * spacing) / 2
    for index in 0...count {
        ctx.addEllipse(in: CGRect(x: offset + CGFloat(index) * spacing - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }
    ctx.move(to: CGPoint(x: tip, y: y))
    ctx.addLine(to: CGPoint(x: tip - headLength, y: y - headHalf))
    ctx.addQuadCurve(to: CGPoint(x: tip - headLength, y: y + headHalf), control: CGPoint(x: tip - headLength + 5, y: y))
    ctx.closePath()
    ctx.clip()
    ctx.drawLinearGradient(arrowColors, start: CGPoint(x: start, y: y), end: CGPoint(x: tip, y: y), options: [])
    ctx.restoreGState()

    // Footer.
    NSAttributedString(string: "Version \(version)  ·  GPL-3.0  ·  macOS 14 or later", attributes: [
        .font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: rgb(0xFFFFFF, 0.32), .paragraphStyle: paragraph])
        .draw(in: CGRect(x: 0, y: 388, width: size.width, height: 16))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for (scale, name) in [(CGFloat(1), "background.png"), (2, "background@2x.png")] {
    let data = draw(scale: scale).representation(using: .png, properties: [:])!
    try data.write(to: outDir.appendingPathComponent(name))
}
print("wrote background.png and background@2x.png to \(outDir.path)")
