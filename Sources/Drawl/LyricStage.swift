import AppKit
import QuartzCore
import DrawlCore

/// Finished pictures of single words, capped by bytes. A word picture is a few megabytes at most,
/// and only the words on screen and the ones right behind them are needed.
final class WordPictures: @unchecked Sendable {
    struct Key: Hashable {
        let shape: TypeShape
        let color: DrawlCore.RGBColor
        let shadow: DrawlCore.RGBColor
        let scale: CGFloat
    }
    struct Picture {
        let image: CGImage
        let size: CGSize
    }

    private let lock = NSLock()
    private var pictures: [Key: Picture] = [:]
    private var order: [Key] = []
    private var bytes = 0
    private let limit = 48 << 20

    func picture(_ key: Key) -> Picture? {
        lock.lock()
        if let hit = pictures[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        guard let made = Self.draw(key) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if pictures[key] == nil {
            pictures[key] = made
            order.append(key)
            bytes += made.image.bytesPerRow * made.image.height
            while bytes > limit, order.count > 1 {
                if let old = pictures.removeValue(forKey: order.removeFirst()) {
                    bytes -= old.image.bytesPerRow * old.image.height
                }
            }
        }
        return made
    }

    func removeAll() {
        lock.lock()
        pictures.removeAll()
        order.removeAll()
        bytes = 0
        lock.unlock()
    }

    private static func draw(_ key: Key) -> Picture? {
        let outline = LyricType.outline(key.shape)
        let k = key.shape.size / LyricType.referenceSize
        let ink = LyricType.ink(key.shape)
        let pad = ceil(key.shape.size * 0.2 + 14)
        let size = CGSize(width: ceil(ink.width) + pad * 2, height: ceil(ink.height) + pad * 2)
        guard let context = CGContext(
            data: nil, width: Int(size.width * key.scale), height: Int(size.height * key.scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        // Outlines point down, bitmaps point up.
        context.translateBy(x: 0, y: size.height * key.scale)
        context.scaleBy(x: key.scale, y: -key.scale)
        context.translateBy(x: size.width / 2 - ink.midX, y: size.height / 2 - ink.midY)
        context.scaleBy(x: k, y: k)

        context.setFillColor(key.color.cgColor)
        for (blur, least, strength) in Self.shadows {
            context.setShadow(
                offset: CGSize(width: 0, height: -0.012 * key.shape.size * key.scale),
                blur: max(least, blur * key.shape.size) * key.scale,
                color: key.shadow.cgColor.copy(alpha: strength)
            )
            context.addPath(outline.path)
            context.fillPath()
        }
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.addPath(outline.path)
        context.fillPath()
        return context.makeImage().map { Picture(image: $0, size: size) }
    }

    /// Blur in ems, its least size in points, and strength: a wide shadow to lift the word off a bright
    /// window, a tight one for its edge. Small text needs relatively more of both.
    private static let shadows: [(CGFloat, CGFloat, CGFloat)] = [(0.17, 11, 0.6), (0.05, 3.5, 0.8)]
}

extension DrawlCore.RGBColor {
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

/// Core Animation layers that mirror a `LyricScene`. Expects a parent whose y axis points down,
/// which is what a flipped view's layer already is: nothing here may flip again.
@MainActor
final class LyricStage {
    let root = CALayer()
    let pictures = WordPictures()

    /// The part of a waiting word that has filled, from the bottom, with a bright edge on top.
    @MainActor
    private final class Fill {
        let clips: [CALayer]
        private let box: CGRect
        private let edge: CGFloat

        init(path: CGPath, box: CGRect, color: CGColor, edge: CGFloat) {
            self.box = box
            self.edge = edge
            clips = [Float(0.3), 1].map { opacity in
                let clip = CALayer()
                clip.masksToBounds = true
                clip.isHidden = true
                clip.opacity = opacity
                let letters = CAShapeLayer()
                letters.path = path
                letters.fillColor = color
                clip.addSublayer(letters)
                return clip
            }
        }

        func set(_ level: Double) {
            let top = box.maxY - box.height * level
            for (clip, height) in zip(clips, [box.maxY - top, min(edge, box.maxY - top)]) {
                clip.isHidden = level <= 0
                // Bounds in the letters' own coordinates, so that they stay where they are.
                clip.bounds = CGRect(x: box.minX, y: top, width: box.width, height: height)
                clip.position = CGPoint(x: box.midX, y: top + height / 2)
            }
        }
    }

    private final class Node {
        let container = CALayer()
        /// Trailing copies first, the word itself last.
        var copies: [CALayer] = []
        let isOutline: Bool
        let shape: TypeShape
        let color: DrawlCore.RGBColor
        var blend = -1.0
        /// Where a held word starts from.
        var start: CGPath?
        var fill: Fill?

        init(isOutline: Bool, shape: TypeShape, color: DrawlCore.RGBColor) {
            self.isOutline = isOutline
            self.shape = shape
            self.color = color
            container.allowsGroupOpacity = false
        }
    }
    private var nodes: [String: Node] = [:]

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nodes.values.forEach { $0.container.removeFromSuperlayer() }
        nodes.removeAll()
        CATransaction.commit()
        pictures.removeAll()
    }

    func apply(_ scene: LyricScene, shift: CGPoint = .zero, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var seen = Set<String>()
        for (depth, element) in scene.elements.enumerated() {
            seen.insert(element.id)
            let node = node(for: element, scale: scale)
            node.container.zPosition = CGFloat(depth)
            node.container.position = CGPoint(
                x: element.frame.midX + element.offset.x + shift.x,
                y: element.frame.midY + element.offset.y + shift.y
            )
            node.container.transform = CATransform3DMakeScale(element.scaleX, element.scaleY, 1)
            node.container.opacity = Float(element.opacity)
            if node.isOutline { reshape(node, element) }

            if element.role == .waiting {
                node.fill?.set(element.level)
                continue
            }
            for (i, copy) in node.copies.dropLast().enumerated() {
                let distance = Double(node.copies.count - 1 - i) * element.smear
                copy.isHidden = element.smear < 0.02
                copy.opacity = Float(0.34 * element.smear / Double(node.copies.count - 1 - i))
                if element.role == .hero {
                    copy.transform = CATransform3DMakeScale(1 + 0.13 * distance, 1 + 0.13 * distance, 1)
                } else {
                    copy.position.y = element.frame.height * 0.24 * distance
                }
            }
        }
        for (id, node) in nodes where !seen.contains(id) {
            node.container.removeFromSuperlayer()
            nodes[id] = nil
        }
    }

    private func node(for element: SceneElement, scale: CGFloat) -> Node {
        // The settled shape identifies the word: a new song or size may reuse an id.
        let settled = element.opened ?? element.shape
        if let node = nodes[element.id] {
            if node.shape == settled, node.color == element.color { return node }
            node.container.removeFromSuperlayer()
        }
        let node = Node(isOutline: element.role == .hero, shape: settled, color: element.color)
        let count = element.role == .echo ? 1 : 3
        if element.role == .waiting {
            // Hollow letters: a dark line under a light one, so that they show on any window.
            let k = settled.size / LyricType.referenceSize
            let ink = LyricType.ink(settled)
            var place = CGAffineTransform(translationX: -ink.midX, y: -ink.midY).scaledBy(x: k, y: k)
            let path = LyricType.edge(settled).copy(using: &place)
            let line = max(2, settled.size * 0.011)
            let letters = element.closed.map { LyricType.seated($0, in: settled) } ?? LyricType.outline(settled).path
            if let filling = letters.copy(using: &place) {
                let fill = Fill(path: filling, box: filling.boundingBoxOfPath, color: element.color.cgColor, edge: line * 2)
                node.fill = fill
                fill.clips.forEach { node.container.addSublayer($0) }
            }
            for (color, width, opacity) in [(element.shadow, line * 2.4, 0.35), (element.color, line, 1)] as [(DrawlCore.RGBColor, CGFloat, Float)] {
                let layer = CAShapeLayer()
                layer.path = path
                layer.fillColor = nil
                layer.strokeColor = color.cgColor
                layer.lineWidth = width
                layer.lineJoin = .round
                layer.opacity = opacity
                node.copies.append(layer)
            }
        } else if node.isOutline {
            for i in 0..<count {
                let layer = CAShapeLayer()
                layer.fillColor = element.color.cgColor
                if i == count - 1 {
                    layer.shadowColor = element.shadow.cgColor
                    layer.shadowOpacity = 0.6
                    layer.shadowRadius = settled.size * 0.05
                    layer.shadowOffset = CGSize(width: 0, height: settled.size * 0.015)
                }
                node.copies.append(layer)
            }
        } else if let picture = pictures.picture(.init(
            shape: element.shape, color: element.color, shadow: element.shadow, scale: scale
        )) {
            for _ in 0..<count {
                let layer = CALayer()
                layer.contents = picture.image
                layer.contentsScale = scale
                layer.bounds = CGRect(origin: .zero, size: picture.size)
                node.copies.append(layer)
            }
        }
        node.copies.forEach { node.container.addSublayer($0) }
        root.addSublayer(node.container)
        nodes[element.id] = node
        return node
    }

    /// Redraws a held word's letters at their current width, centred on the node.
    private func reshape(_ node: Node, _ element: SceneElement) {
        let blend = element.opened == nil ? 1 : element.blend
        guard blend != node.blend else { return }
        node.blend = blend
        let settled = LyricType.outline(node.shape).path
        if element.opened != nil, node.start == nil {
            node.start = element.isSeated
                ? LyricType.seated(element.shape, in: node.shape) : LyricType.outline(element.shape).path
        }
        let path = element.opened == nil ? settled : LyricType.blend(node.start ?? settled, settled, blend)
        let ink = element.isSeated ? LyricType.outline(node.shape).ink : path.boundingBoxOfPath
        let k = node.shape.size / LyricType.referenceSize
        var place = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -ink.midX, y: -ink.midY)
        let placed = path.copy(using: &place)
        for case let layer as CAShapeLayer in node.copies { layer.path = placed }
        node.copies.last?.shadowPath = placed
    }

    /// Window-independent rectangle of a word on screen, for tests.
    func box(of id: String, in layer: CALayer) -> CGRect? {
        guard let node = nodes[id] else { return nil }
        // A shape layer has no size of its own.
        let path = (node.copies.last as? CAShapeLayer)?.path?.boundingBoxOfPath
        return node.container.convert(path ?? node.copies.last?.frame ?? .zero, to: layer)
    }
}

/// The view that fills the overlay panel. Also used, in a window that is never shown, by the offscreen modes.
@MainActor
final class LyricOverlayView: NSView {
    let stage = LyricStage()
    var shift: CGPoint = .zero
    var onDrag: ((CGPoint) -> Void)?
    private(set) var block: CGRect = .zero
    private(set) var score: Score?

    private var scoreKey: (String, OverlayMode, OverlaySizePreset, CGSize, Bool)?
    private var settings = OverlaySettings()
    private var prepared = -1.0
    private let workshop = DispatchQueue(label: "com.kadirbalalan.drawl.pictures", qos: .userInitiated)

    private let outline = CAShapeLayer()
    private var isRepositioning = false
    private var grab: (mouse: CGPoint, shift: CGPoint)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(stage.root)
        outline.fillColor = NSColor.black.withAlphaComponent(0.25).cgColor
        outline.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        outline.lineWidth = 2
        outline.lineDashPattern = [8, 6]
        outline.isHidden = true
        layer?.addSublayer(outline)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func clear() {
        stage.clear()
        score = nil
        scoreKey = nil
        prepared = -1
        block = .zero
    }

    /// Shows the scene at `t`. Returns false when nothing will move until the score's next change.
    @discardableResult
    func render(at t: Double, lyrics: LyricsDocument, settings: OverlaySettings) -> Bool {
        self.settings = settings
        let score = currentScore(lyrics, settings)
        let scene = Choreography.scene(at: t, score: score, settings: settings)
        let scale = window?.backingScaleFactor ?? 2
        stage.apply(scene, shift: shift, scale: scale)
        block = scene.block.isEmpty ? .zero : scene.block.offsetBy(dx: shift.x, dy: shift.y)
        if isRepositioning { drawOutline() }
        prepareNext(after: t, score: score, scale: scale)
        return scene.isMoving
    }

    private func currentScore(_ lyrics: LyricsDocument, _ settings: OverlaySettings) -> Score {
        let key = (lyrics.documentFingerprint, settings.mode, settings.sizePreset, bounds.size, settings.showNextLine)
        if let score, let old = scoreKey, old == key { return score }
        stage.clear()
        prepared = -1
        let made = Choreography.score(for: lyrics, settings: settings, canvas: bounds.size)
        score = made
        scoreKey = key
        return made
    }

    /// Draws the next words before they are due, off the main thread, so that a cut never waits for them.
    private func prepareNext(after t: Double, score: Score, scale: CGFloat) {
        let cues = Choreography.nextCues(after: t, score: score)
        guard let first = cues.first, first.start != prepared else { return }
        prepared = first.start
        let pictures = stage.pictures
        let palette = score.palette
        let hollow = settings.showNextLine && settings.mode == .edit
        workshop.async {
            for word in cues.flatMap(\.words) {
                if hollow { _ = LyricType.edge(word.shape) }
                if word.isHero {
                    _ = LyricType.outline(word.shape)
                    if let closed = word.closed { _ = LyricType.outline(closed) }
                } else {
                    _ = pictures.picture(.init(
                        shape: word.shape, color: palette.textColor, shadow: palette.haloColor, scale: scale
                    ))
                }
            }
        }
    }

    func finishPreparing() { workshop.sync {} }

    // MARK: - Repositioning

    func setRepositioning(_ on: Bool) {
        isRepositioning = on
        outline.isHidden = !on
        if on { drawOutline() }
    }

    private func drawOutline() {
        let resting = CGRect(
            x: bounds.width * 0.2, y: bounds.height * (settings.mode == .edit ? 0.3 : 0.8),
            width: bounds.width * 0.6, height: bounds.height * (settings.mode == .edit ? 0.4 : 0.12)
        ).offsetBy(dx: shift.x, dy: shift.y)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.path = CGPath(roundedRect: resting, cornerWidth: 14, cornerHeight: 14, transform: nil)
        CATransaction.commit()
    }

    func moveShift(to proposed: CGPoint) {
        let limit = CGSize(width: bounds.width * 0.35, height: bounds.height * 0.5)
        shift = CGPoint(
            x: min(limit.width, max(-limit.width, proposed.x)),
            y: min(limit.height * (settings.mode == .edit ? 1 : 0.2), max(-limit.height, proposed.y))
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard isRepositioning else { return }
        grab = (convert(event.locationInWindow, from: nil), shift)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isRepositioning, let grab else { return }
        let now = convert(event.locationInWindow, from: nil)
        moveShift(to: CGPoint(x: grab.shift.x + now.x - grab.mouse.x, y: grab.shift.y + now.y - grab.mouse.y))
        drawOutline()
        onDrag?(shift)
    }

    override func mouseUp(with event: NSEvent) { grab = nil }
}
