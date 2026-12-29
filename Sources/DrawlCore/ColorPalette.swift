import Foundation

public struct RGBColor: Sendable, Hashable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(1.0, max(0.0, r))
        self.g = min(1.0, max(0.0, g))
        self.b = min(1.0, max(0.0, b))
    }

    public init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else {
            return nil
        }
        self.r = Double((val >> 16) & 0xFF) / 255.0
        self.g = Double((val >> 8) & 0xFF) / 255.0
        self.b = Double(val & 0xFF) / 255.0
    }

    /// WCAG 2.1 relative luminance in [0, 1].
    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// Contrast ratio against pure black (L = 0).
    public var contrastAgainstBlack: Double {
        (relativeLuminance + 0.05) / 0.05
    }

    /// Converts RGB to HSL (h in 0...1, s in 0...1, l in 0...1).
    public func toHSL() -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let l = (maxC + minC) / 2.0
        let d = maxC - minC
        if d < 1e-6 {
            return (0, 0, l)
        }
        let s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC)
        var h: Double
        if maxC == r {
            h = (g - b) / d + (g < b ? 6.0 : 0.0)
        } else if maxC == g {
            h = (b - r) / d + 2.0
        } else {
            h = (r - g) / d + 4.0
        }
        h /= 6.0
        return (h, s, l)
    }

    public static func fromHSL(h: Double, s: Double, l: Double) -> RGBColor {
        if s < 1e-6 {
            return RGBColor(r: l, g: l, b: l)
        }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        func hueToRGB(_ tRaw: Double) -> Double {
            var t = tRaw
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        return RGBColor(
            r: hueToRGB(h + 1.0 / 3.0),
            g: hueToRGB(h),
            b: hueToRGB(h - 1.0 / 3.0)
        )
    }
}

public struct OverlayColorPalette: Sendable, Equatable {
    public let textColor: RGBColor
    public let heroColor: RGBColor
    public let haloColor: RGBColor

    public init(textColor: RGBColor, heroColor: RGBColor, haloColor: RGBColor) {
        self.textColor = textColor
        self.heroColor = heroColor
        self.haloColor = haloColor
    }

    /// Default warm white text and hero with pure black halo when artwork colors are unavailable.
    public static let defaultPalette = OverlayColorPalette(
        textColor: RGBColor(r: 1.0, g: 0.985, b: 0.95),
        heroColor: RGBColor(r: 1.0, g: 0.985, b: 0.95),
        haloColor: RGBColor(r: 0.0, g: 0.0, b: 0.0)
    )

    /// Derives:
    /// - textColor: a light version of heroColor, or near white when the cover is grey.
    /// - heroColor: the most vivid cover colour, or textColor when the cover is grey.
    /// - haloColor: very dark version of bgColor (or pure black if bgColor is missing).
    public static func from(artwork: ArtworkColors?) -> OverlayColorPalette {
        guard let artwork else { return .defaultPalette }

        var allHex: [String] = []
        if let bg = artwork.bgColorHex { allHex.append(bg) }
        allHex.append(contentsOf: artwork.textColorsHex)

        let parsed = allHex.compactMap { RGBColor(hex: $0) }
        guard !parsed.isEmpty else { return .defaultPalette }

        // Lightest color among bgColor and textColor1..4 -> contrast >= 7:1 against black
        let lightest = parsed.max(by: { $0.relativeLuminance < $1.relativeLuminance })!
        // For a grey cover: only a breath of its tint.
        let tint = lightest.toHSL()
        var boostedText = boostContrastAgainstBlack(
            RGBColor.fromHSL(h: tint.h, s: min(tint.s, 0.5), l: max(tint.l, 0.94)), minimumContrast: 7.5
        )

        // The cover's most vivid colour. Vividness is the distance between the strongest and weakest
        // channel: HSL saturation calls a near-white tint fully saturated.
        func vividness(_ c: RGBColor) -> Double { max(c.r, c.g, c.b) - min(c.r, c.g, c.b) }
        let vivid = parsed.max(by: { vividness($0) < vividness($1) })!
        var boostedHero = boostedText
        if vividness(vivid) >= 0.22 {
            let hsl = vivid.toHSL()
            let rich = RGBColor.fromHSL(h: hsl.h, s: max(hsl.s, 0.72), l: min(0.7, max(hsl.l, 0.52)))
            boostedHero = boostContrastAgainstBlack(rich, minimumContrast: 5.5)
            // Text in windows is mostly white, grey or black. A colour of their own keeps the words apart from it.
            boostedText = boostContrastAgainstBlack(RGBColor.fromHSL(h: hsl.h, s: 0.85, l: 0.76), minimumContrast: 7.5)
        }

        // Halo is a very dark version of bgColor (or pure black if bgColor is missing)
        let halo: RGBColor
        if let bgHex = artwork.bgColorHex, let bg = RGBColor(hex: bgHex) {
            let hsl = bg.toHSL()
            halo = RGBColor.fromHSL(h: hsl.h, s: min(hsl.s, 0.55), l: min(hsl.l, 0.07))
        } else {
            halo = RGBColor(r: 0.0, g: 0.0, b: 0.0)
        }

        return OverlayColorPalette(textColor: boostedText, heroColor: boostedHero, haloColor: halo)
    }

    private static func boostContrastAgainstBlack(_ color: RGBColor, minimumContrast: Double) -> RGBColor {
        if color.contrastAgainstBlack >= minimumContrast {
            return color
        }
        let hsl = color.toHSL()
        var low = hsl.l
        var high = 0.98
        var best = RGBColor.fromHSL(h: hsl.h, s: hsl.s, l: high)

        for _ in 0..<24 {
            let mid = (low + high) / 2.0
            let candidate = RGBColor.fromHSL(h: hsl.h, s: hsl.s, l: mid)
            if candidate.contrastAgainstBlack >= minimumContrast {
                best = candidate
                high = mid
            } else {
                low = mid
            }
        }
        return best
    }
}
