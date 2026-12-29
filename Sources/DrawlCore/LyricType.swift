import Foundation
import CoreGraphics
import CoreText

/// One word set in the system font's variable black, at a given size, weight and width.
public struct TypeShape: Hashable, Sendable {
    public var text: String
    public var size: Double
    public var weight: Double
    /// Width axis of the system font: 30 (condensed) ... 100 (normal) ... 150 (expanded).
    public var width: Double

    public init(text: String, size: Double, weight: Double, width: Double) {
        self.text = text
        self.size = size
        self.weight = weight
        self.width = width
    }
}

/// Glyph outlines at 100 pt, y pointing down, baseline at y = 0.
/// The optical size is pinned, so an outline scales to any size without being laid out again.
public struct TypeOutline: @unchecked Sendable {
    public let path: CGPath
    public let ink: CGRect
    /// The same letters one by one, in their places.
    let letters: [CGPath]
}

public enum LyricType {
    public static let referenceSize = 100.0
    public static let widthRange = 30.0...150.0
    private static let sampledWidths: [Double] = [30, 50, 75, 100, 125, 150]

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var fonts: [String: CTFont] = [:]
        var outlines: [TypeShape: TypeOutline] = [:]
        var edges: [TypeShape: CGPath] = [:]
        var widths: [String: [Double]] = [:]
    }
    private static let cache = Cache()

    public static func font(size: Double, weight: Double, width: Double) -> CTFont {
        let key = "\(size)|\(weight)|\(width)"
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let hit = cache.fonts[key] { return hit }
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let axes: [NSNumber: NSNumber] = [
            0x7764_7468: NSNumber(value: width),   // wdth
            0x7767_6874: NSNumber(value: weight),  // wght
            0x6F70_737A: 96                        // opsz
        ]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base),
            [kCTFontVariationAttribute: axes] as CFDictionary
        )
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        if cache.fonts.count > 400 { cache.fonts.removeAll() }
        cache.fonts[key] = font
        return font
    }

    /// Outline of `shape` at the reference size (its `size` is ignored).
    public static func outline(_ shape: TypeShape) -> TypeOutline {
        var key = shape
        key.size = 0
        cache.lock.lock()
        if let hit = cache.outlines[key] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()

        let font = font(size: referenceSize, weight: shape.weight, width: shape.width)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: shape.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTKernAttributeName as String): kern(shape.width)
        ]))
        let path = CGMutablePath()
        var letters: [CGPath] = []
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            // The run's own font: it differs from ours where the text needs another script.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            for i in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                var place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: positions[i].x, ty: -positions[i].y)
                guard let letter = glyph.copy(using: &place) else { continue }
                letters.append(letter)
                path.addPath(letter)
            }
        }
        let ink = path.isEmpty ? CGRect(x: 0, y: -70, width: 1, height: 70) : path.boundingBoxOfPath
        let result = TypeOutline(path: path.copy()!, ink: ink, letters: letters)

        cache.lock.lock()
        if cache.outlines.count > 1_500 { cache.outlines.removeAll() }
        cache.outlines[key] = result
        cache.lock.unlock()
        return result
    }

    /// Condensed black letters need air between their stems, expanded ones need closing up.
    private static func kern(_ width: Double) -> Double {
        2.6 - 4.0 * min(1, max(0, (width - 30) / 90))
    }

    /// Ink size of a word at its real size.
    public static func ink(_ shape: TypeShape) -> CGRect {
        let k = shape.size / referenceSize
        return outline(shape).ink.applying(CGAffineTransform(scaleX: k, y: k))
    }

    /// Ink width at the reference size for any width-axis value, from a small sampled table.
    static func referenceInkWidth(_ text: String, weight: Double, width: Double) -> Double {
        let key = "\(text)|\(weight)"
        cache.lock.lock()
        var table = cache.widths[key]
        cache.lock.unlock()
        if table == nil {
            table = sampledWidths.map {
                outline(TypeShape(text: text, size: 0, weight: weight, width: $0)).ink.width
            }
            cache.lock.lock()
            if cache.widths.count > 4_000 { cache.widths.removeAll() }
            cache.widths[key] = table
            cache.lock.unlock()
        }
        let w = min(widthRange.upperBound, max(widthRange.lowerBound, width))
        for i in 1..<sampledWidths.count where w <= sampledWidths[i] {
            let k = (w - sampledWidths[i - 1]) / (sampledWidths[i] - sampledWidths[i - 1])
            return table![i - 1] + (table![i] - table![i - 1]) * k
        }
        return table!.last!
    }

    /// Only the edge of the letters, for drawing them hollow: the font builds them from overlapping
    /// parts, which would show. Joining the parts is slow, so it is done ahead of time and kept.
    public static func edge(_ shape: TypeShape) -> CGPath {
        var key = shape
        key.size = 0
        cache.lock.lock()
        let hit = cache.edges[key]
        cache.lock.unlock()
        if let hit { return hit }
        let joined = outline(shape).path.normalized(using: .winding)
        cache.lock.lock()
        if cache.edges.count > 400 { cache.edges.removeAll() }
        cache.edges[key] = joined
        cache.lock.unlock()
        return joined
    }

    /// The letters of `narrow`, each in the middle of the place it has in `wide`. Blended towards
    /// `wide`, every letter swells where it stands instead of the word growing from its middle.
    public static func seated(_ narrow: TypeShape, in wide: TypeShape) -> CGPath {
        let from = outline(narrow).letters
        let to = outline(wide).letters
        guard from.count == to.count else { return outline(wide).path }
        let path = CGMutablePath()
        for (letter, seat) in zip(from, to) where !letter.isEmpty {
            path.addPath(letter, transform: CGAffineTransform(
                translationX: seat.boundingBoxOfPath.midX - letter.boundingBoxOfPath.midX, y: 0
            ))
        }
        return path
    }

    /// The outline between two widths of the same word. All widths of the system font share
    /// their points, so letters open up without their strokes being distorted.
    public static func blend(_ a: CGPath, _ b: CGPath, _ k: Double) -> CGPath {
        if k <= 0 { return a }
        if k >= 1 { return b }
        var target: [(CGPathElementType, [CGPoint])] = []
        b.applyWithBlock { e in target.append((e.pointee.type, points(e.pointee))) }
        let out = CGMutablePath()
        var index = 0
        var matches = true
        a.applyWithBlock { e in
            guard matches else { return }
            let from = points(e.pointee)
            guard index < target.count, target[index].0 == e.pointee.type else {
                matches = false
                return
            }
            let to = target[index].1
            index += 1
            func p(_ i: Int) -> CGPoint {
                CGPoint(x: from[i].x + (to[i].x - from[i].x) * k, y: from[i].y + (to[i].y - from[i].y) * k)
            }
            switch e.pointee.type {
            case .moveToPoint: out.move(to: p(0))
            case .addLineToPoint: out.addLine(to: p(0))
            case .addQuadCurveToPoint: out.addQuadCurve(to: p(1), control: p(0))
            case .addCurveToPoint: out.addCurve(to: p(2), control1: p(0), control2: p(1))
            case .closeSubpath: out.closeSubpath()
            @unknown default: break
            }
        }
        return matches && index == target.count ? out : b
    }

    private static func points(_ e: CGPathElement) -> [CGPoint] {
        let count: Int
        switch e.type {
        case .moveToPoint, .addLineToPoint: count = 1
        case .addQuadCurveToPoint: count = 2
        case .addCurveToPoint: count = 3
        default: count = 0
        }
        return (0..<count).map { e.points[$0] }
    }
}
