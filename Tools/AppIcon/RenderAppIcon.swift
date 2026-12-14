// Draws the Refbin app icon from vectors at each size of AppIcon.appiconset.
// Run from the repository root:
//   swift Tools/AppIcon/RenderAppIcon.swift Resources/Assets.xcassets/AppIcon.appiconset
// Geometry follows the macOS icon grid: 1024 canvas, 824 x 824 continuous-corner plate
// (22.5 % corner radius) centred with 100 px margins, and a restrained drop shadow.
import AppKit
import CoreImage
import SwiftUI

struct RGBA { var r, g, b, a: CGFloat
    init(_ hex: UInt32, _ a: CGFloat = 1) { r = CGFloat((hex >> 16) & 0xFF) / 255; g = CGFloat((hex >> 8) & 0xFF) / 255; b = CGFloat(hex & 0xFF) / 255; self.a = a }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

struct Palette {
    var background: [RGBA]          // top → bottom
    var glow: RGBA                  // soft light, top left
    var rim: RGBA                   // inner border of the plate
    var back: [RGBA]                // back wall of the bin
    var cards: [[RGBA]]             // left, right, middle: top → bottom
    var cardStroke: RGBA
    var glyph: RGBA                 // sun and hills on the front card
    var glassTint: [RGBA]           // front panel tint, top → bottom
    var glassStroke: RGBA
    var glassEdge: RGBA             // highlight along the top edge
    var handle: RGBA
    var handleStroke: RGBA
}

/// Night indigo plate, coral / mint / amber cards, frosted glass front.
let palette = Palette(
    background: [RGBA(0x3A3F9E), RGBA(0x1A1C52)],
    glow: RGBA(0x8C8CFF, 0.35), rim: RGBA(0xFFFFFF, 0.14),
    back: [RGBA(0x10123A, 0.55), RGBA(0x0B0C2A, 0.7)],
    cards: [[RGBA(0xFF8A7A), RGBA(0xFF5A5F)], [RGBA(0x5FE0C8), RGBA(0x1FB89E)], [RGBA(0xFFD66B), RGBA(0xFFB020)]],
    cardStroke: RGBA(0xFFFFFF, 0.45), glyph: RGBA(0xFFFFFF, 0.92),
    glassTint: [RGBA(0xC9CCFF, 0.30), RGBA(0x8A8FE8, 0.22)],
    glassStroke: RGBA(0xFFFFFF, 0.35), glassEdge: RGBA(0xFFFFFF, 0.75),
    handle: RGBA(0xFFFFFF, 0.30), handleStroke: RGBA(0xFFFFFF, 0.55))

func continuous(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func gradient(_ colors: [RGBA]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cg) as CFArray, locations: nil)!
}

func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [RGBA], from: CGPoint, to: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func stroke(_ ctx: CGContext, _ path: CGPath, _ color: RGBA, _ width: CGFloat, inset: Bool = true) {
    ctx.saveGState()
    if inset { ctx.addPath(path); ctx.clip() }
    ctx.addPath(path); ctx.setStrokeColor(color.cg); ctx.setLineWidth(inset ? width * 2 : width); ctx.strokePath()
    ctx.restoreGState()
}

func makeContext(_ px: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Work in a 1024 canvas with a top-left origin.
    let s = CGFloat(px) / 1024
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: s, y: -s)
    ctx.interpolationQuality = .high; ctx.setShouldAntialias(true)
    return ctx
}

// Geometry, in the 1024 canvas (top-left origin).
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let plateRadius: CGFloat = 824 * 0.225
let backWall = CGRect(x: 246, y: 488, width: 532, height: 314)
let front = CGRect(x: 206, y: 540, width: 612, height: 286)
let cardSize = CGSize(width: 268, height: 336)
// left, right, middle (drawn in this order, middle on top)
let cardPlacements: [(center: CGPoint, degrees: CGFloat)] = [(CGPoint(x: 392, y: 452), -13), (CGPoint(x: 632, y: 452), 13), (CGPoint(x: 512, y: 404), 0)]

/// Back wall and the three cards: what shows through the front panel.
func drawContents(_ ctx: CGContext, _ p: Palette, scale: CGFloat) {
    let back = continuous(backWall, 56)
    fill(ctx, back, p.back, from: CGPoint(x: 0, y: backWall.minY), to: CGPoint(x: 0, y: backWall.maxY))
    stroke(ctx, back, RGBA(0xFFFFFF, 0.10), 2)

    for (index, placement) in cardPlacements.enumerated() {
        ctx.saveGState()
        ctx.translateBy(x: placement.center.x, y: placement.center.y)
        ctx.rotate(by: placement.degrees * .pi / 180)
        let rect = CGRect(x: -cardSize.width / 2, y: -cardSize.height / 2, width: cardSize.width, height: cardSize.height)
        let card = continuous(rect, 40)
        // Shadow offsets ignore the CTM: scale them to the output size.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 26 * scale, color: CGColor(gray: 0, alpha: 0.28))
        ctx.addPath(card); ctx.setFillColor(p.cards[index].last!.cg); ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, card, p.cards[index], from: CGPoint(x: 0, y: rect.minY), to: CGPoint(x: 0, y: rect.maxY))
        // Soft sheen on the upper half.
        ctx.saveGState(); ctx.addPath(card); ctx.clip()
        ctx.drawLinearGradient(gradient([RGBA(0xFFFFFF, 0.28), RGBA(0xFFFFFF, 0)]), start: CGPoint(x: 0, y: rect.minY),
                               end: CGPoint(x: 0, y: rect.minY + rect.height * 0.55), options: [])
        ctx.restoreGState()
        stroke(ctx, card, p.cardStroke, 2.5)
        if index == 2 { drawPhotoGlyph(ctx, rect, p.glyph) }
        ctx.restoreGState()
    }
}

/// Sun and two hills: reads as "picture" even at 32 px.
func drawPhotoGlyph(_ ctx: CGContext, _ card: CGRect, _ color: RGBA) {
    ctx.setFillColor(color.cg)
    ctx.addEllipse(in: CGRect(x: card.minX + 58, y: card.minY + 56, width: 58, height: 58)); ctx.fillPath()
    let hills = CGMutablePath()
    let base = card.minY + 196
    hills.move(to: CGPoint(x: card.minX + 34, y: base))
    hills.addLine(to: CGPoint(x: card.minX + 112, y: base - 70))
    hills.addLine(to: CGPoint(x: card.minX + 160, y: base - 28))
    hills.addLine(to: CGPoint(x: card.minX + 192, y: base - 58))
    hills.addLine(to: CGPoint(x: card.maxX - 34, y: base))
    hills.closeSubpath()
    ctx.saveGState(); ctx.setLineJoin(.round); ctx.setLineWidth(14); ctx.setStrokeColor(color.cg)
    ctx.addPath(hills); ctx.drawPath(using: .fillStroke); ctx.restoreGState()
}

func render(_ px: Int) -> CGImage {
    let p = palette
    let scale = CGFloat(px) / 1024
    let ctx = makeContext(px)
    let platePath = continuous(plate, plateRadius)

    // Restrained drop shadow under the plate.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale, color: CGColor(gray: 0, alpha: 0.30))
    ctx.addPath(platePath); ctx.setFillColor(p.background.last!.cg); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, platePath, p.background, from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
    ctx.saveGState(); ctx.addPath(platePath); ctx.clip()
    let glowSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let glow = CGGradient(colorsSpace: glowSpace, colors: [p.glow.cg, RGBA(0xFFFFFF, 0).cg] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 300, y: 180), startRadius: 0, endCenter: CGPoint(x: 300, y: 180), endRadius: 620, options: [])

    // Contents, also kept as an image for the frosted front panel.
    drawContents(ctx, p, scale: scale)
    let contents = makeContext(px)
    contents.saveGState(); contents.addPath(platePath); contents.clip()
    fill(contents, platePath, p.background, from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
    drawContents(contents, p, scale: scale)
    contents.restoreGState()
    let ci = CIImage(cgImage: contents.makeImage()!).clampedToExtent()
        .applyingGaussianBlur(sigma: Double(16 * scale)).cropped(to: CGRect(x: 0, y: 0, width: px, height: px))
    let blurred = CIContext().createCGImage(ci, from: CGRect(x: 0, y: 0, width: px, height: px))!

    // Front panel: blurred contents, tint, sheen, edge highlights.
    let frontPath = continuous(front, 62)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 22 * scale, color: CGColor(gray: 0, alpha: 0.22))
    ctx.addPath(frontPath); ctx.setFillColor(RGBA(0x000000, 0.01).cg); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(frontPath); ctx.clip()
    // Undo the flip to draw the bitmap upright.
    ctx.saveGState(); ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    ctx.draw(blurred, in: CGRect(x: 0, y: 0, width: 1024, height: 1024)); ctx.restoreGState()
    ctx.restoreGState()
    fill(ctx, frontPath, p.glassTint, from: CGPoint(x: 0, y: front.minY), to: CGPoint(x: 0, y: front.maxY))
    ctx.saveGState(); ctx.addPath(frontPath); ctx.clip()
    ctx.drawLinearGradient(gradient([RGBA(0xFFFFFF, 0.30), RGBA(0xFFFFFF, 0.0)]), start: CGPoint(x: 0, y: front.minY),
                           end: CGPoint(x: 0, y: front.minY + 120), options: [])
    ctx.restoreGState()
    stroke(ctx, frontPath, p.glassStroke, 2.5)
    // Bright lip along the top edge.
    let lip = CGMutablePath()
    lip.move(to: CGPoint(x: front.minX + 70, y: front.minY + 3))
    lip.addLine(to: CGPoint(x: front.maxX - 70, y: front.minY + 3))
    ctx.saveGState(); ctx.setLineCap(.round); ctx.setLineWidth(5); ctx.setStrokeColor(p.glassEdge.cg)
    ctx.addPath(lip); ctx.strokePath(); ctx.restoreGState()

    // Label slot / handle.
    let handle = continuous(CGRect(x: 432, y: 650, width: 160, height: 34), 17)
    ctx.addPath(handle); ctx.setFillColor(p.handle.cg); ctx.fillPath()
    stroke(ctx, handle, p.handleStroke, 2)

    // Plate rim and a faint top highlight.
    ctx.restoreGState()
    // Light catches the top edge: a rim that is brightest on top and fades down the sides,
    // so the dark plate keeps a crisp outline on a dark Dock or a black wallpaper.
    ctx.saveGState()
    ctx.addPath(platePath); ctx.clip()
    ctx.addPath(platePath); ctx.setLineWidth(6); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([RGBA(0xFFFFFF, 0.42), RGBA(0xFFFFFF, 0.16), RGBA(0xFFFFFF, 0.22)]),
                           start: CGPoint(x: 0, y: plate.minY), end: CGPoint(x: 0, y: plate.maxY), options: [])
    ctx.restoreGState()
    return ctx.makeImage()!
}

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Resources/Assets.xcassets/AppIcon.appiconset")
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let rep = NSBitmapImageRep(cgImage: render(points * scale))
        rep.size = NSSize(width: points, height: points)
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: folder.appendingPathComponent("Contents.json"))
print("wrote \(images.count) images to \(folder.path)")
