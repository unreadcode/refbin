import CoreGraphics
import Foundation

/// A colour in CIELAB (D65), the space Refbin stores dominant colours in and compares them with.
public struct LabColor: Codable, Sendable, Hashable {
    public var l: Double
    public var a: Double
    public var b: Double

    public init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    // MARK: sRGB <-> Lab

    /// From gamma-encoded sRGB components in 0...1.
    public init(red: Double, green: Double, blue: Double) {
        let r = Self.linearize(red), g = Self.linearize(green), bl = Self.linearize(blue)
        // sRGB -> XYZ (D65), normalised by the D65 white point.
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * bl) / 0.95047
        let y = (0.2126729 * r + 0.7151522 * g + 0.0721750 * bl) / 1.0
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * bl) / 1.08883
        let fx = Self.f(x), fy = Self.f(y), fz = Self.f(z)
        self.init(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// Parses `#RRGGBB` / `RRGGBB`.
    public init?(hex: String) {
        var string = hex.trimmingCharacters(in: .whitespaces)
        if string.hasPrefix("#") { string.removeFirst() }
        guard string.count == 6, let value = UInt32(string, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Gamma-encoded sRGB components, clamped to 0...1.
    public var rgb: (red: Double, green: Double, blue: Double) {
        let fy = (l + 16) / 116
        let fx = fy + a / 500
        let fz = fy - b / 200
        let x = Self.fInverse(fx) * 0.95047
        let y = Self.fInverse(fy)
        let z = Self.fInverse(fz) * 1.08883
        let r = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z
        let g = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z
        let bl = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z
        return (Self.encode(r), Self.encode(g), Self.encode(bl))
    }

    public var hex: String {
        let (r, g, b) = rgb
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    public var cgColor: CGColor {
        let (r, g, b) = rgb
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    public var chroma: Double { (a * a + b * b).squareRoot() }

    /// Plain Euclidean (CIE76) distance; used for clustering and the bucket pre-filter.
    public func distance76(to other: LabColor) -> Double {
        let dl = l - other.l, da = a - other.a, db = b - other.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    // MARK: CIEDE2000

    /// Perceptual colour difference ΔE₀₀ (Sharma, Wu & Dalal 2005).
    public func deltaE2000(to other: LabColor) -> Double {
        let (l1, a1, b1) = (l, a, b)
        let (l2, a2, b2) = (other.l, other.a, other.b)

        let c1 = (a1 * a1 + b1 * b1).squareRoot()
        let c2 = (a2 * a2 + b2 * b2).squareRoot()
        let cBar = (c1 + c2) / 2
        let cBar7 = pow(cBar, 7)
        let g = 0.5 * (1 - (cBar7 / (cBar7 + pow(25, 7))).squareRoot())
        let a1p = (1 + g) * a1
        let a2p = (1 + g) * a2
        let c1p = (a1p * a1p + b1 * b1).squareRoot()
        let c2p = (a2p * a2p + b2 * b2).squareRoot()
        let h1p = Self.hueDegrees(b1, a1p)
        let h2p = Self.hueDegrees(b2, a2p)

        let dLp = l2 - l1
        let dCp = c2p - c1p
        var dhp = 0.0
        if c1p * c2p != 0 {
            dhp = h2p - h1p
            if dhp > 180 { dhp -= 360 } else if dhp < -180 { dhp += 360 }
        }
        let dHp = 2 * (c1p * c2p).squareRoot() * sin(Self.radians(dhp / 2))

        let lBarp = (l1 + l2) / 2
        let cBarp = (c1p + c2p) / 2
        var hBarp = h1p + h2p
        if c1p * c2p != 0 {
            if abs(h1p - h2p) <= 180 {
                hBarp /= 2
            } else {
                hBarp = (h1p + h2p < 360) ? (h1p + h2p + 360) / 2 : (h1p + h2p - 360) / 2
            }
        }
        let t = 1
            - 0.17 * cos(Self.radians(hBarp - 30))
            + 0.24 * cos(Self.radians(2 * hBarp))
            + 0.32 * cos(Self.radians(3 * hBarp + 6))
            - 0.20 * cos(Self.radians(4 * hBarp - 63))
        let dTheta = 30 * exp(-pow((hBarp - 275) / 25, 2))
        let cBarp7 = pow(cBarp, 7)
        let rc = 2 * (cBarp7 / (cBarp7 + pow(25, 7))).squareRoot()
        let lMinus50Sq = (lBarp - 50) * (lBarp - 50)
        let sl = 1 + 0.015 * lMinus50Sq / (20 + lMinus50Sq).squareRoot()
        let sc = 1 + 0.045 * cBarp
        let sh = 1 + 0.015 * cBarp * t
        let rt = -sin(Self.radians(2 * dTheta)) * rc

        let tl = dLp / sl, tc = dCp / sc, th = dHp / sh
        return (tl * tl + tc * tc + th * th + rt * tc * th).squareRoot()
    }

    // MARK: Helpers

    private static func linearize(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ c: Double) -> Double {
        let v = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        return min(max(v, 0), 1)
    }

    private static let epsilon = 216.0 / 24389.0
    private static let kappa = 24389.0 / 27.0

    private static func f(_ t: Double) -> Double {
        t > epsilon ? cbrt(t) : (kappa * t + 16) / 116
    }

    private static func fInverse(_ t: Double) -> Double {
        let t3 = t * t * t
        return t3 > epsilon ? t3 : (116 * t - 16) / kappa
    }

    private static func hueDegrees(_ y: Double, _ x: Double) -> Double {
        if x == 0 && y == 0 { return 0 }
        let h = atan2(y, x) * 180 / .pi
        return h >= 0 ? h : h + 360
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
}

/// Coarse Lab grid used as the database pre-filter for colour search.
///
/// Stage 1 (SQL): only `assetColor` rows whose bucket cell lies within `prefilterRadius`
/// (Euclidean, generous) of the query are read. Stage 2 (memory): exact ΔE₀₀ ≤ tolerance.
/// ΔE₀₀ shrinks chroma differences, so a ΔE₀₀ match can sit much further away in plain
/// Lab distance; the pre-filter radius is therefore a multiple of the tolerance.
public enum ColorBucket {
    static let lightnessStep = 10.0
    static let chromaStep = 16.0
    static let lightnessBins = 10
    static let chromaBins = 16
    /// a/b are clamped to this range before bucketing.
    static let chromaRange = -128.0...127.999

    public static func id(for color: LabColor) -> Int {
        let li = bin(color.l, lower: 0, step: lightnessStep, count: lightnessBins)
        let ai = bin(color.a, lower: chromaRange.lowerBound, step: chromaStep, count: chromaBins)
        let bi = bin(color.b, lower: chromaRange.lowerBound, step: chromaStep, count: chromaBins)
        return (li * chromaBins + ai) * chromaBins + bi
    }

    /// Pre-filter radius in plain Lab distance for a ΔE₀₀ tolerance.
    public static func prefilterRadius(forTolerance tolerance: Double) -> Double {
        tolerance * 3 + 4
    }

    /// Every bucket whose cell comes within `radius` of `color`.
    public static func candidates(near color: LabColor, radius: Double) -> [Int] {
        var result: [Int] = []
        for li in 0..<lightnessBins {
            let dl = gap(color.l, cellLower: Double(li) * lightnessStep, step: lightnessStep, first: li == 0, last: li == lightnessBins - 1)
            if dl > radius { continue }
            for ai in 0..<chromaBins {
                let da = gap(color.a, cellLower: chromaRange.lowerBound + Double(ai) * chromaStep, step: chromaStep, first: ai == 0, last: ai == chromaBins - 1)
                if (dl * dl + da * da).squareRoot() > radius { continue }
                for bi in 0..<chromaBins {
                    let db = gap(color.b, cellLower: chromaRange.lowerBound + Double(bi) * chromaStep, step: chromaStep, first: bi == 0, last: bi == chromaBins - 1)
                    if (dl * dl + da * da + db * db).squareRoot() <= radius {
                        result.append((li * chromaBins + ai) * chromaBins + bi)
                    }
                }
            }
        }
        return result
    }

    private static func bin(_ value: Double, lower: Double, step: Double, count: Int) -> Int {
        min(max(Int(((value - lower) / step).rounded(.down)), 0), count - 1)
    }

    /// Distance from `value` to the cell; edge cells extend to infinity (values are clamped into them).
    private static func gap(_ value: Double, cellLower: Double, step: Double, first: Bool, last: Bool) -> Double {
        let upper = cellLower + step
        if value < cellLower { return first ? 0 : cellLower - value }
        if value > upper { return last ? 0 : value - upper }
        return 0
    }
}
