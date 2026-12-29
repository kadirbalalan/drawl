import Foundation
import CoreGraphics

// The scene is a pure function of song time. A `Score` is worked out once per song and size:
// what is on screen, where, and when it is hit. `scene(at:)` then only evaluates curves.
//
// The voice drives the type: a word is as large and as wide as it is long to sing. A held word
// lands condensed and opens up for as long as it is held; quick words stay small and narrow.
//
// For singing along, words that are still to come wait in their places as outlines. A held word
// opens up until it fills its outline, so the outline also shows how long the note is. The words
// after those wait below them, nearly as large, and move up when it is their turn. A ball bounces
// on the first word to count in, then touches every word at the moment it is sung.

public struct SceneElement: Sendable, Equatable {
    public enum Role: Sendable, Equatable { case word, hero, echo, waiting, ball }

    public let id: String
    public let role: Role
    public let shape: TypeShape
    /// Set while a held word opens up: the outline is `shape` blended towards this by `blend`.
    public let opened: TypeShape?
    public let blend: Double
    /// True when each letter opens up in its own place, inside the waiting outline.
    public var isSeated = false
    /// Ink box in top-down canvas points, before the transform below.
    public let frame: CGRect
    public let offset: CGPoint
    public let scaleX: Double
    public let scaleY: Double
    public let opacity: Double
    /// 1 at the start of an entrance, 0 once the word has landed. Drives the trailing copies.
    public let smear: Double
    public let color: RGBColor
    public let shadow: RGBColor
}

public struct LyricScene: Sendable, Equatable {
    public let elements: [SceneElement]
    /// Resting box of the words on screen, for the pointer and for repositioning.
    public let block: CGRect
    /// False when the next frame would look the same until `Choreography.nextChange`.
    public let isMoving: Bool

    public static let empty = LyricScene(elements: [], block: .zero, isMoving: false)
}

public final class Score: Sendable {
    public struct Word: Sendable {
        public let id: String
        public let row: Int
        public let begin: Double
        public let end: Double
        public let isHero: Bool
        public let shape: TypeShape
        /// Narrower start of a held word, which opens up from its middle.
        public let closed: TypeShape?
        public internal(set) var frame: CGRect
        public let kicks: [Double]
    }

    public struct Cue: Sendable {
        public let line: Int
        public let start: Double
        public let end: Double
        /// True when the next cue follows at once: the words are thrown out instead of fading.
        public let isCut: Bool
        public internal(set) var words: [Word]
        public internal(set) var block: CGRect
        /// When the outlines come up. After a break that is a while before the first word.
        public internal(set) var appear: Double
        /// Where the block waits, below the words before it, and its move up from there.
        public internal(set) var waiting: CGRect?
        var arrive: Move?
        /// The move of the block below, which pushes this one up and off.
        var leave: Move?
        /// How the block comes up into its waiting place.
        var rise = Move(start: 0, length: 0.25, distance: 80)

        mutating func moveUp(_ distance: Double) {
            block.origin.y -= distance
            for i in words.indices { words[i].frame.origin.y -= distance }
        }
    }

    struct Move: Sendable {
        let start: Double
        let length: Double
        let distance: Double

        /// What is still to go at `t`.
        func rest(_ t: Double) -> Double { distance * (1 - done(t)) }
        func done(_ t: Double) -> Double { Choreography.easeOut((t - start) / length) }
    }

    public struct Echo: Sendable {
        public let id: String
        public let begin: Double
        public let end: Double
        public let shape: TypeShape
        public let frame: CGRect
    }

    /// One touch of the ball, on top of a word: it rolls from `from` to `to` and leaves again.
    struct Landing: Sendable {
        let time: Double
        let cue: Int
        let from: CGPoint
        let to: CGPoint
        var leave: Double
        /// The ball drops in from above instead of coming from the landing before.
        var isFirst = false
        /// The ball fades here instead of going on.
        var isLast = false
    }

    public let cues: [Cue]
    public let echoes: [Echo]
    let landings: [Landing]
    let ballSize: Double
    public let palette: OverlayColorPalette
    public let mode: OverlayMode
    public let isWordTimed: Bool
    let changes: [Double]

    init(cues: [Cue], echoes: [Echo], landings: [Landing] = [], ballSize: Double = 0, palette: OverlayColorPalette, mode: OverlayMode, isWordTimed: Bool) {
        self.isWordTimed = isWordTimed
        self.cues = cues
        self.echoes = echoes
        self.landings = landings
        self.ballSize = ballSize
        self.palette = palette
        self.mode = mode
        var times: [Double] = []
        for cue in cues {
            times.append(cue.appear)
            times.append(cue.start)
            times.append(cue.end)
            times.append(contentsOf: [cue.arrive, cue.leave].compactMap { $0?.start })
            times.append(contentsOf: cue.words.map { $0.begin - Choreography.lead })
        }
        for echo in echoes {
            times.append(echo.begin - Choreography.lead)
            times.append(echo.end)
        }
        times.append(contentsOf: landings.filter(\.isFirst).map { $0.time - Choreography.drop })
        changes = times.sorted()
    }
}

public enum Choreography {
    /// Entrances start this long before the word is sung, so that they land on it.
    public static let lead = 0.07
    static let cutExit = 0.06
    static let restExit = 0.32
    /// How long the outlines stand there before the first word after a break.
    static let countIn = 2.7
    /// Time between two bounces of the ball while it counts in, and how long it takes to drop in.
    static let bounce = 0.75
    static let drop = 0.35
    static let ballSize = 54.0

    /// Size of the next words while they wait.
    static let waitingScale = 0.85

    /// Outlines have little ink, so they need more opacity than the large words to be read.
    static func thin(_ opacity: Double) -> Double { min(0.9, opacity * 1.9) }

    // MARK: - Evaluation

    public static func scene(at t: Double, score: Score, settings: OverlaySettings) -> LyricScene {
        let cues = score.cues
        var lo = 0
        var hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].appear <= t { lo = mid + 1 } else { hi = mid }
        }
        var elements: [SceneElement] = []
        var block = CGRect.zero
        var moving = false

        // The cue being thrown out goes first, so that the new one lands on top of it. The last one waits.
        for index in max(0, lo - 4)..<max(0, lo) {
            let cue = cues[index]
            let exit = cue.isCut ? cutExit : restExit
            guard t < cue.end + exit else { continue }
            if t < cue.end {
                let place = cue.waiting.flatMap { t < cue.arrive?.start ?? 0 ? $0 : nil } ?? cue.block
                block = block.isEmpty ? place : block.union(place)
            }
            let drawn = score.mode == .edit
                ? edit(cue, at: t, exit: exit, score: score, settings: settings)
                : calm(cue, at: t, exit: exit, score: score, settings: settings)
            elements += drawn.0
            moving = moving || drawn.1
        }

        if let echo = score.echoes.last(where: { $0.begin - lead <= t && t < $0.end + restExit }) {
            let p = unit((t - echo.begin + lead) / 0.14)
            let q = unit((t - echo.end) / restExit)
            elements.append(SceneElement(
                id: echo.id, role: .echo, shape: echo.shape, opened: nil, blend: 0, frame: echo.frame,
                offset: CGPoint(x: 0, y: settings.reduceMotion ? 0 : (1 - easeOut(p)) * 18 - q * 10),
                scaleX: 1, scaleY: 1, opacity: p * (1 - q) * 0.68 * settings.opacity, smear: 0,
                color: score.palette.textColor, shadow: score.palette.haloColor
            ))
            moving = moving || p < 1 || q > 0
        }
        if settings.showBall, let ball = ball(at: t, score: score, settings: settings) {
            elements.append(ball)
            moving = true
        }
        return LyricScene(elements: elements, block: block, isMoving: moving)
    }

    /// The next time something starts to change, for sleeping through still stretches.
    public static func nextChange(after t: Double, score: Score) -> Double? {
        let times = score.changes
        var lo = 0
        var hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] <= t + 0.002 { lo = mid + 1 } else { hi = mid }
        }
        return lo < times.count ? times[lo] : nil
    }

    /// The next two cues that are not on screen yet.
    public static func nextCues(after t: Double, score: Score) -> ArraySlice<Score.Cue> {
        guard let i = score.cues.firstIndex(where: { $0.appear > t }) else { return [] }
        return score.cues[i...].prefix(2)
    }

    private static func edit(
        _ cue: Score.Cue, at t: Double, exit: Double, score: Score, settings: OverlaySettings
    ) -> ([SceneElement], Bool) {
        let still = settings.reduceMotion
        let hero = cue.words.first(where: \.isHero)
        // The hero's landing knocks everything around it away from it for a moment.
        let knock = still ? 0 : hero.map { bump(t - $0.begin, 0.26) } ?? 0
        let q = unit((t - cue.end) / exit)
        let (size, lift, here) = pose(cue, at: t, still: still)

        let center = CGPoint(x: cue.block.midX, y: cue.block.midY)
        func pushed(_ frame: CGRect) -> CGPoint {
            CGPoint(x: (frame.midX - center.x) * (size - 1), y: (frame.midY - center.y) * (size - 1) + lift)
        }

        var out: [SceneElement] = []
        var landed: [SceneElement] = []
        let shown = unit((t - cue.appear) / (cue.waiting != nil ? 0.2 : cue.appear < cue.start ? 0.3 : 0.1))
        for (index, word) in cue.words.enumerated() {
            let entrance = still ? 0.12 : lead
            let p = unit((t - word.begin + lead) / entrance)
            if settings.showNextLine {
                // Gone once the word has landed, or, if it is held, once it has filled the outline.
                let filled = word.closed == nil || still ? p : pow(opening(word, at: t), 3)
                if filled < 1 {
                    var place = pushed(word.frame)
                    if let hero, knock > 0, !word.isHero { place.y += (word.row < hero.row ? -1 : 1) * 16 * knock }
                    out.append(SceneElement(
                        id: word.id + ".waiting", role: .waiting, shape: word.shape, opened: nil, blend: 0,
                        frame: word.frame, offset: place, scaleX: size, scaleY: size,
                        opacity: shown * (0.85 + 0.15 * here) * (1 - filled) * (1 - q) * (1 - q) * thin(settings.opacity), smear: 0,
                        color: word.isHero ? score.palette.heroColor : score.palette.textColor,
                        shadow: score.palette.haloColor
                    ))
                }
            }
            guard t >= word.begin - lead else { continue }
            let after = t - word.begin
            var dx = 0.0, dy = 0.0, sx = 1.0, sy = 1.0, smear = 0.0
            var alpha = still ? p : min(1, p * 2.4)

            if !still {
                if word.isHero {
                    // Slams in from the front, gives on impact, and answers every sung syllable.
                    let s = 1 + 0.75 * pow(1 - p, 1.4) - 0.05 * bump(after, 0.24)
                    sx = s
                    sy = s
                    for kick in word.kicks {
                        let k = 0.045 * bump(t - kick, 0.22)
                        sx += k
                        sy += k
                    }
                } else {
                    // Thrown up from below, stretched by its own speed, and a touch past its place.
                    dy = word.frame.height * (0.62 * pow(1 - p, 1.6) - 0.05 * bump(after, 0.2))
                    sy = 1 + 0.3 * (1 - p)
                    sx = 1 - 0.1 * (1 - p)
                    if let hero, knock > 0 {
                        dy += (word.row < hero.row ? -1 : 1) * 16 * knock
                    }
                }
                smear = 1 - p
            }

            // A sung word steps back once the next one lands. The hero does not.
            if !word.isHero, score.isWordTimed, let next = cue.words[(index + 1)...].first(where: { $0.begin > word.begin + 0.05 }) {
                alpha *= 1 - 0.2 * unit((t - next.begin) / 0.16)
            }

            var shape = word.shape
            var opened: TypeShape?
            var blend = 0.0
            var frame = word.frame
            if let closed = word.closed, !still {
                blend = opening(word, at: t)
                if blend < 1 {
                    shape = closed
                    opened = word.shape
                    if !settings.showNextLine {
                        let from = LyricType.ink(closed)
                        let width = from.width + (frame.width - from.width) * blend
                        frame.origin.x += (frame.width - width) / 2
                        frame.size.width = width
                    }
                } else {
                    blend = 0
                }
            }

            let place = pushed(frame)
            dx += place.x
            dy += place.y
            landed.append(SceneElement(
                id: word.id, role: word.isHero ? .hero : .word, shape: shape, opened: opened, blend: blend,
                isSeated: opened != nil && settings.showNextLine,
                frame: frame, offset: CGPoint(x: dx, y: dy), scaleX: sx * size, scaleY: sy * size,
                opacity: alpha * (1 - q) * (1 - q) * settings.opacity, smear: smear,
                color: word.isHero ? score.palette.heroColor : score.palette.textColor,
                shadow: score.palette.haloColor
            ))
        }
        let arrive = cue.arrive?.start ?? .infinity
        let waits = t < cue.start && (t < arrive ? t > cue.appear + 0.4 : t > arrive + 0.4)
        return (out + landed, !waits && (!still || t < cue.words.last!.begin + 0.2 || q > 0))
    }

    /// Where a block is at `t`: its size, how far it is from its place, and how much of the way up from
    /// the waiting place it has done.
    private static func pose(
        _ cue: Score.Cue, at t: Double, still: Bool, leaves: Bool = true
    ) -> (size: Double, lift: Double, here: Double) {
        // The camera keeps moving in a little, so that a held frame is never dead.
        var size = still ? 1 : 1 + 0.03 * unit((t - cue.start) / 3.2)
        var lift = 0.0
        if leaves, !still {
            if let leave = cue.leave {
                lift = -leave.distance * leave.done(t)
            } else {
                lift = -(cue.isCut ? 90 : 26) * unit((t - cue.end) / (cue.isCut ? cutExit : restExit))
            }
        }
        // From the place below, where the block waits, to its own.
        var here = 1.0
        if let arrive = cue.arrive {
            here = still ? (t < arrive.start ? 0 : 1) : arrive.done(t)
            size *= waitingScale + (1 - waitingScale) * here
            lift += arrive.distance * (1 - here)
            if !still { lift += cue.rise.rest(t) }
        }
        return (size, lift, here)
    }

    /// The ball of a karaoke film: it touches every word at the moment it is sung.
    private static func ball(at t: Double, score: Score, settings: OverlaySettings) -> SceneElement? {
        let landings = score.landings
        var lo = 0
        var hi = landings.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if landings[mid].time <= t { lo = mid + 1 } else { hi = mid }
        }
        let still = settings.reduceMotion
        // Blocks move, and the ball with them. It does not follow one that is thrown out.
        func place(_ point: CGPoint, _ cue: Score.Cue) -> CGPoint {
            let (size, lift, _) = pose(cue, at: t, still: still, leaves: false)
            return CGPoint(
                x: cue.block.midX + (point.x - cue.block.midX) * size,
                y: cue.block.midY + (point.y - cue.block.midY) * size + lift
            )
        }
        let k = score.ballSize / ballSize
        var at: CGPoint
        var alpha = 1.0
        var squash = 0.0
        if lo < landings.count, landings[lo].isFirst, t > landings[lo].time - drop {
            let p = unit((t - landings[lo].time + drop) / drop)
            at = place(landings[lo].from, score.cues[landings[lo].cue])
            if !still { at.y -= 150 * k * (1 - p * p) }
            alpha = min(1, p * 2)
        } else if lo > 0 {
            let last = landings[lo - 1]
            let next = !last.isLast && lo < landings.count ? landings[lo] : nil
            let roll = unit((t - last.time) / max(0.001, last.leave - last.time))
            at = place(CGPoint(
                x: last.from.x + (last.to.x - last.from.x) * roll, y: last.from.y + (last.to.y - last.from.y) * roll
            ), score.cues[last.cue])
            squash = still ? 0 : bump(t - last.time, 0.16)
            if let next {
                let off = max(last.leave, next.time - bounce)
                let p = unit((t - off) / max(0.001, next.time - off))
                if p > 0, !still {
                    let to = place(next.from, score.cues[next.cue])
                    let hop = next.time - off
                    let high = min(at.y, to.y)
                    let height = min(min(130, max(26, 560 * hop * hop)) * k, max(20, high - score.ballSize - 30))
                    // Thrown up over the higher of the two words, then falling onto the next.
                    let top = high - height
                    let up = (at.y - top).squareRoot()
                    let down = (to.y - top).squareRoot()
                    at.x += (to.x - at.x) * p
                    at.y = top + pow(p * (up + down) - up, 2)
                    if p > 0.3 { squash = 0 }
                }
            } else {
                alpha = 1 - unit((t - last.leave) / 0.25)
                if !still { at.y -= 40 * k * (1 - alpha) }
            }
        } else {
            return nil
        }
        guard alpha > 0 else { return nil }
        let side = score.ballSize
        return SceneElement(
            id: "ball", role: .ball, shape: TypeShape(text: "", size: side, weight: 0, width: 0), opened: nil, blend: 0,
            frame: CGRect(x: at.x - side / 2, y: at.y - side * (1 - 0.15 * squash), width: side, height: side),
            offset: .zero, scaleX: 1 + 0.22 * squash, scaleY: 1 - 0.3 * squash,
            opacity: alpha * min(0.75, thin(settings.opacity) * 1.25), smear: 0,
            color: score.palette.heroColor, shadow: score.palette.haloColor
        )
    }

    /// How far a held word has opened up: 0 when it lands, 1 when the singer lets go.
    private static func opening(_ word: Score.Word, at t: Double) -> Double {
        1 - pow(1 - unit((t - word.begin) / max(0.2, word.end - word.begin)), 1.8)
    }

    /// Small, quiet line at the bottom: every word is there from the start and lights up when sung.
    private static func calm(
        _ cue: Score.Cue, at t: Double, exit: Double, score: Score, settings: OverlaySettings
    ) -> ([SceneElement], Bool) {
        let p = unit((t - cue.start) / 0.24)
        let q = unit((t - cue.end) / exit)
        let dy = settings.reduceMotion ? 0 : (1 - easeOut(p)) * 14 - q * 14
        var moving = p < 1 || q > 0
        let out = cue.words.map { word -> SceneElement in
            let lit = unit((t - word.begin + 0.04) / 0.14)
            if lit > 0 && lit < 1 { moving = true }
            let level = word.row < 0 ? 0.5 : 0.5 + 0.5 * lit
            return SceneElement(
                id: word.id, role: .word, shape: word.shape, opened: nil, blend: 0, frame: word.frame,
                offset: CGPoint(x: 0, y: dy), scaleX: 1, scaleY: 1,
                opacity: level * p * (1 - q) * settings.opacity, smear: 0,
                color: score.palette.textColor, shadow: score.palette.haloColor
            )
        }
        return (out, moving)
    }

    // MARK: - Score

    public static func score(for lyrics: LyricsDocument, settings: OverlaySettings, canvas: CGSize) -> Score {
        let palette = OverlayColorPalette.from(artwork: lyrics.artwork)
        guard lyrics.timing != .none, canvas.width > 100 else {
            return Score(cues: [], echoes: [], palette: palette, mode: settings.mode, isWordTimed: false)
        }
        let lines = lyrics.lines
        let unitSize = min(canvas.width / 1728, canvas.height / 1117)
        var drafts: [(line: Int, start: Double, sungUntil: Double, make: (Double, Bool) -> Score.Cue)] = []
        var echoes: [(text: String, begin: Double, end: Double)] = []

        for (index, line) in lines.enumerated() {
            for vocal in line.backgroundVocals {
                echoes.append((LyricCasing.trimmed(vocal.text), vocal.begin, vocal.end))
            }
            let next = index + 1 < lines.count ? lines[index + 1] : nil

            if settings.mode == .calm {
                let words = calmWords(line, index, lyrics, settings, next, canvas)
                guard !words.isEmpty else { continue }
                let block = words.filter { $0.row >= 0 }.reduce(CGRect.null) { $0.union($1.frame) }
                let start = max(line.begin - 0.3, index > 0 ? min(line.begin, lines[index - 1].end) : -1)
                drafts.append((index, start, line.end, { end, cut in
                    Score.Cue(line: index, start: start, end: end, isCut: cut, words: words, block: block, appear: start)
                }))
                continue
            }

            let tokens = BeatSplitter.extractTokens(from: line, lyrics: lyrics)
            guard !tokens.isEmpty else { continue }
            let repeats = index > 0 && lines[index - 1].text.caseInsensitiveCompare(line.text) == .orderedSame
            // Two voices: once the next line starts, what is left of this one goes on as an echo.
            let cutoff = lyrics.timing == .word ? (next?.begin ?? .infinity) - lead : .infinity
            let late = tokens.filter { $0.begin >= cutoff }
            if let first = late.first, let last = late.last, first.index > 0 {
                echoes.append((late.map { LyricCasing.trimmed($0.text) }.joined(separator: " "), first.begin, last.end))
            }

            let beats = BeatSplitter.computeBeats(
                for: line, lineIndex: index, lyrics: lyrics, nextLine: next, isRepeatAlternate: repeats
            )
            for beat in beats {
                var words = beat.wordIndices.filter { $0 < tokens.count }.map { tokens[$0] }
                if first(late)?.index ?? 0 > 0 { words.removeAll { $0.begin >= cutoff } }
                guard let first = words.first, let last = words.last else { continue }
                let placed = compose(
                    words, heroIndex: beat.heroWordIndex, line: line, lineIndex: index, beat: beat.beatIndex,
                    lyrics: lyrics, settings: settings, canvas: canvas, unitSize: unitSize
                )
                let block = placed.reduce(CGRect.null) { $0.union($1.frame) }
                let start = first.begin - lead
                let until = lyrics.timing == .line ? line.end : last.end
                drafts.append((index, start, until, { end, cut in
                    Score.Cue(line: index, start: start, end: end, isCut: cut, words: placed, block: block, appear: start)
                }))
            }
        }

        drafts.sort { $0.start < $1.start }
        var cues: [Score.Cue] = []
        for (i, draft) in drafts.enumerated() {
            let next = i + 1 < drafts.count ? drafts[i + 1].start : .infinity
            // A short breath is not worth an empty screen: hold the words until the next ones come.
            let holds = next - draft.sungUntil < 1.1
            let end = holds ? next : min(next, max(draft.sungUntil, draft.start + 0.6) + 0.35)
            cues.append(draft.make(end, holds))
        }
        if settings.mode == .edit, settings.showNextLine { lookAhead(&cues, canvas: canvas) }
        let echoSize = (settings.mode == .edit ? 54 : settings.sizePreset.calmFontSize * 0.68) * unitSize
        let placedEchoes = echoes.enumerated().map { i, echo -> Score.Echo in
            var shape = TypeShape(text: echo.text, size: echoSize, weight: 600, width: 100)
            shape.size *= min(1, canvas.width * 0.7 / LyricType.ink(shape).width)
            let ink = LyricType.ink(shape)
            var baseline = canvas.height * (settings.mode == .edit ? 0.84 : 0.95)
            if settings.mode == .edit {
                // Below everything that is on screen with it.
                let low = cues.filter { $0.appear < echo.end + restExit && $0.end > echo.begin - lead }
                    .map { max($0.block.maxY, $0.waiting?.maxY ?? 0) }.max() ?? 0
                baseline = min(canvas.height * 0.96, max(baseline, low + 24 * unitSize - ink.minY))
            }
            return Score.Echo(
                id: "echo\(i)", begin: echo.begin, end: max(echo.end, echo.begin + 0.4), shape: shape,
                frame: CGRect(
                    x: (canvas.width - ink.width) / 2, y: baseline + ink.minY,
                    width: ink.width, height: ink.height
                )
            )
        }
        let isPaired = settings.mode == .edit && settings.showNextLine
        return Score(
            cues: cues, echoes: placedEchoes.sorted { $0.begin < $1.begin },
            landings: isPaired ? landings(cues, isWordTimed: lyrics.timing == .word) : [],
            ballSize: ballSize * unitSize, palette: palette,
            mode: settings.mode, isWordTimed: lyrics.timing == .word
        )
    }

    /// Puts every cue in a pair with the one after it, the pair in the middle of the screen, and lets
    /// the outlines come up early after a break.
    private static func lookAhead(_ cues: inout [Score.Cue], canvas: CGSize) {
        let gap = canvas.height * 0.06
        let heights = cues.map { $0.block.height }
        for i in cues.indices {
            let isLast = i + 1 == cues.count || cues[i + 1].start - cues[i].end >= 2.5
            let height = heights[i] + (isLast ? 0 : gap + heights[i + 1] * waitingScale)
            cues[i].moveUp(cues[i].block.minY - (canvas.height - height) / 2)

            if i > 0, cues[i].start - cues[i - 1].end < 2.5 {
                // The next words are on screen from the moment the ones before them are the current ones.
                let width = cues[i].block.width * waitingScale
                let place = CGRect(
                    x: (canvas.width - width) / 2, y: cues[i - 1].block.maxY + gap,
                    width: width, height: heights[i] * waitingScale
                )
                cues[i].waiting = place
                // All blocks move as one strip. In a cut the move starts early enough to be over when
                // the first word is hit.
                let cut = cues[i - 1].isCut
                func move(_ distance: Double) -> Score.Move {
                    Score.Move(start: cues[i - 1].end - (cut ? 0.1 : 0), length: cut ? 0.22 : 0.4, distance: distance)
                }
                cues[i].arrive = move(place.midY - cues[i].block.midY)
                cues[i - 1].leave = move(place.minY - cues[i].block.minY)
                if let before = cues[i - 1].arrive, let from = cues[i - 1].waiting {
                    cues[i].rise = Score.Move(
                        start: before.start, length: before.length, distance: from.maxY - cues[i - 1].block.maxY
                    )
                    cues[i].appear = before.start
                } else {
                    cues[i].appear = cues[i - 1].appear
                    cues[i].rise = Score.Move(start: cues[i].appear, length: 0.25, distance: 80)
                }
            } else {
                let free = i > 0 ? cues[i - 1].end + 0.25 : -10
                cues[i].appear = min(cues[i].start, max(free, cues[i].start - countIn))
            }
        }
    }

    /// The way of the ball through the song.
    private static func landings(_ cues: [Score.Cue], isWordTimed: Bool) -> [Score.Landing] {
        var out: [Score.Landing] = []
        func add(_ new: Score.Landing) {
            var new = new
            let cue = cues[new.cue]
            var free = cue.appear
            if let last = out.last {
                // Too close to the one before to be a hop of its own.
                guard new.time > last.time + 0.1 else { return }
                let isLinked = last.cue == new.cue || (cue.waiting != nil && last.cue == new.cue - 1)
                new.isFirst = !isWordTimed || !isLinked
                out[out.count - 1].isLast = new.isFirst
                out[out.count - 1].leave = min(last.leave, max(last.time, new.time - 0.2))
                free = max(free, out[out.count - 1].leave)
            } else {
                new.isFirst = true
            }
            // Room before the word: count in on the spot.
            let room = new.time - free - 0.3
            let count = min(3, Int(room / bounce))
            for k in stride(from: count, to: 0, by: -1) {
                let time = new.time - Double(k) * bounce
                out.append(Score.Landing(time: time, cue: new.cue, from: new.from, to: new.from, leave: time, isFirst: new.isFirst))
                new.isFirst = false
            }
            out.append(new)
        }
        for (i, cue) in cues.enumerated() {
            for word in isWordTimed ? cue.words : Array(cue.words.prefix(1)) {
                func point(_ x: Double) -> CGPoint { CGPoint(x: word.frame.minX + word.frame.width * x, y: word.frame.minY) }
                // A held word: one touch per syllable, and a roll for as long as the last one is held.
                var touches = [word.begin]
                for kick in word.kicks where kick > touches.last! + 0.18 { touches.append(kick) }
                for (n, touch) in touches.enumerated() {
                    let isHeld = isWordTimed && n == touches.count - 1 && word.end - touch >= 0.5
                    let x = touches.count == 1 && isHeld ? 0.14 : (Double(n) + 0.5) / Double(touches.count)
                    add(Score.Landing(
                        time: touch, cue: i, from: point(x), to: point(isHeld ? 0.86 : x),
                        leave: isHeld ? min(word.end, cue.end) : touch
                    ))
                }
            }
        }
        if !out.isEmpty { out[out.count - 1].isLast = true }
        return out
    }

    private static func first<T>(_ list: [T]) -> T? { list.first }

    // MARK: - Composition

    private struct Row {
        var tokens: [BeatSplitter.RawToken]
        var size: Double
        var weight: Double
        var width: Double
        var isHero = false

        /// Space between words, wider where the letters themselves are wider.
        func gap(_ width: Double? = nil) -> Double { size * (0.24 + 0.15 * (width ?? self.width) / 100) }
        func shape(_ token: BeatSplitter.RawToken) -> TypeShape {
            TypeShape(text: LyricCasing.trimmed(token.text), size: size, weight: weight, width: width)
        }
        func inkWidth() -> Double {
            tokens.reduce(0) { $0 + LyricType.ink(shape($1)).width } + gap() * Double(tokens.count - 1)
        }
        func inkTop() -> Double { tokens.map { -LyricType.ink(shape($0)).minY }.max() ?? 0 }
        func inkBottom() -> Double { max(0, tokens.map { LyricType.ink(shape($0)).maxY }.max() ?? 0) }

        /// Opens or closes the letters until the row is `target` wide at its size.
        mutating func fit(_ target: Double, _ range: ClosedRange<Double>) {
            let k = size / LyricType.referenceSize
            func measure(_ w: Double) -> Double {
                tokens.reduce(0) {
                    $0 + LyricType.referenceInkWidth(LyricCasing.trimmed($1.text), weight: weight, width: w) * k
                } + gap(w) * Double(tokens.count - 1)
            }
            var lo = range.lowerBound
            var hi = range.upperBound
            if measure(hi) <= target {
                width = hi
            } else {
                for _ in 0..<12 {
                    let mid = (lo + hi) / 2
                    if measure(mid) <= target { lo = mid } else { hi = mid }
                }
                width = lo.rounded()
            }
            let real = inkWidth()
            if real > target { size *= target / real }
        }
    }

    private static func compose(
        _ tokens: [BeatSplitter.RawToken], heroIndex: Int?, line: LyricLine, lineIndex: Int, beat: Int,
        lyrics: LyricsDocument, settings: OverlaySettings, canvas: CGSize, unitSize: Double
    ) -> [Score.Word] {
        let loud = line.isChorusOrRefrain ? 1.12 : 1.0
        let preset = settings.sizePreset.editScaleMultiplier
        let maxWidth = min(canvas.width * 0.9, canvas.width * 0.6 * preset * loud)
        // With the next words below, two blocks share the screen.
        let maxHeight = settings.showNextLine
            ? min(canvas.height * 0.41, canvas.height * 0.36 * preset * loud)
            : min(canvas.height * 0.56, canvas.height * 0.4 * preset * loud)
        let cap = 470 * unitSize * preset
        var rows: [Row] = []

        if let h = tokens.firstIndex(where: { $0.index == heroIndex }), lyrics.timing == .word {
            let hero = tokens[h]
            let held = unit((hero.end - hero.begin - 0.3) / 1.0)
            let before = Array(tokens[..<h])
            let after = Array(tokens[(h + 1)...])
            // The longer it is sung, the more of the frame it takes.
            let room = maxHeight * (before.isEmpty && after.isEmpty ? 0.86 : before.isEmpty || after.isEmpty ? 0.68 : 0.54)
            var big = Row(tokens: [hero], size: 100, weight: 900, width: 100, isHero: true)
            big.size = min(cap, 100 * room / max(1, big.inkTop() + big.inkBottom()))
            big.fit(maxWidth * (0.74 + 0.26 * held), (46 + 24 * held)...150)
            let width = big.inkWidth()

            func support(_ words: [BeatSplitter.RawToken]) {
                guard !words.isEmpty else { return }
                for part in rowsOf(words, count: textLength(words) > 26 ? 2 : 1) {
                    var row = Row(tokens: part, size: 0, weight: 760, width: 100)
                    row.size = min(220, max(120, big.size / unitSize * 0.5)) * unitSize * min(1.2, preset)
                    row.fit(max(width, maxWidth * 0.62), 62...100)
                    rows.append(row)
                }
            }
            support(before)
            rows.append(big)
            support(after)
        } else {
            // No word stands out: a slab whose rows share one width, letters opened or closed to fill it.
            let length = textLength(tokens)
            let wanted = length <= 9 ? 1 : length <= 22 ? 2 : length <= 40 ? 3 : 4
            let parts = rowsOf(tokens, count: min(wanted, tokens.count))
            let target = maxWidth * (parts.count == 1 ? 0.8 : 0.88)
            var size = min(cap * 0.62, maxHeight * 0.92 / (Double(parts.count) * 0.92))
            for part in parts {
                var probe = Row(tokens: part, size: size, weight: 860, width: 58)
                probe.width = 58
                size = min(size, size * target / max(1, probe.inkWidth()))
            }
            rows = parts.map { part in
                var row = Row(tokens: part, size: size, weight: 860, width: 100)
                row.fit(target, 58...150)
                // Too short to fill the slab even fully open: let it grow instead.
                row.size *= min(1.3, max(1, target / row.inkWidth()))
                return row
            }
        }

        let gap = 0.075 * (rows.map(\.size).min() ?? 0) + 0.04 * (rows.map(\.size).max() ?? 0)
        func height() -> Double { rows.reduce(0) { $0 + $1.inkTop() + $1.inkBottom() } + gap * Double(rows.count - 1) }
        let tall = height()
        if tall > maxHeight { for i in rows.indices { rows[i].size *= maxHeight / tall } }

        let blockWidth = rows.map { $0.inkWidth() }.max() ?? 0
        let blockHeight = height()
        let left = (canvas.width - blockWidth) / 2
        var y = (canvas.height - blockHeight) / 2

        var out: [Score.Word] = []
        for (r, row) in rows.enumerated() {
            let baseline = y + row.inkTop()
            var x = left + (blockWidth - row.inkWidth()) / 2
            for token in row.tokens {
                let shape = row.shape(token)
                let ink = LyricType.ink(shape)
                let duration = token.end - token.begin
                var closed: TypeShape?
                if row.isHero, duration >= 0.5 {
                    var start = shape
                    start.width = max(30, (shape.width - 30 - 35 * unit((duration - 0.5) / 1.2)).rounded())
                    if start.width < shape.width - 8 { closed = start }
                }
                // Line-timed songs have no word times: the line is dealt out quickly instead.
                let begin = lyrics.timing == .word ? token.begin : token.begin + Double(out.count) * 0.05
                out.append(Score.Word(
                    id: "\(lineIndex).\(beat).\(token.index)", row: r, begin: begin, end: token.end,
                    isHero: row.isHero, shape: shape, closed: closed,
                    frame: CGRect(x: x, y: baseline + ink.minY, width: ink.width, height: ink.height),
                    kicks: row.isHero ? token.syllables.dropFirst().map(\.begin) : []
                ))
                x += ink.width + row.gap()
            }
            y = baseline + row.inkBottom() + gap
        }
        return out
    }

    private static func calmWords(
        _ line: LyricLine, _ index: Int, _ lyrics: LyricsDocument, _ settings: OverlaySettings,
        _ next: LyricLine?, _ canvas: CGSize
    ) -> [Score.Word] {
        var out: [Score.Word] = []
        var baseline = canvas.height * 0.86
        func add(_ source: LyricLine, size: Double, ghost: Bool) {
            let tokens = BeatSplitter.extractTokens(from: source, lyrics: lyrics)
            guard !tokens.isEmpty else { return }
            var rows = [Row(tokens: tokens, size: size, weight: 620, width: 100)]
            if rows[0].inkWidth() > canvas.width * 0.72, !ghost {
                rows = rowsOf(tokens, count: 2).map { Row(tokens: $0, size: size, weight: 620, width: 100) }
            }
            for (r, original) in rows.enumerated() {
                var row = original
                row.size *= min(1, canvas.width * 0.8 / row.inkWidth())
                var x = (canvas.width - row.inkWidth()) / 2
                for token in row.tokens {
                    let shape = row.shape(token)
                    let ink = LyricType.ink(shape)
                    out.append(Score.Word(
                        id: "\(index).\(ghost ? "next" : "now").\(token.index)", row: ghost ? -1 : r,
                        begin: token.begin, end: token.end, isHero: false, shape: shape, closed: nil,
                        frame: CGRect(x: x, y: baseline + ink.minY, width: ink.width, height: ink.height), kicks: []
                    ))
                    x += ink.width + row.gap()
                }
                baseline += size * 1.2
            }
        }
        add(line, size: settings.sizePreset.calmFontSize, ghost: false)
        if settings.showNextLine, let next, next.begin - line.end < 5, line.backgroundVocals.isEmpty {
            add(next, size: settings.sizePreset.calmFontSize * 0.62, ghost: true)
        }
        return out
    }

    private static func textLength(_ tokens: [BeatSplitter.RawToken]) -> Int {
        tokens.reduce(-1) { $0 + $1.text.count + 1 }
    }

    /// Splits words into `count` rows, in order, with the longest row as short as possible.
    private static func rowsOf(_ tokens: [BeatSplitter.RawToken], count: Int) -> [[BeatSplitter.RawToken]] {
        guard count > 1, tokens.count > 1 else { return [tokens] }
        var best: (Int, [[BeatSplitter.RawToken]])?
        for split in 1..<tokens.count {
            let rest = rowsOf(Array(tokens[split...]), count: count - 1)
            let rows = [Array(tokens[..<split])] + rest
            let longest = rows.map(textLength).max() ?? 0
            if best == nil || longest < best!.0 { best = (longest, rows) }
        }
        return best!.1
    }

    // MARK: - Curves

    static func unit(_ x: Double) -> Double { min(1, max(0, x)) }
    static func easeOut(_ x: Double) -> Double { 1 - pow(1 - unit(x), 3) }
    /// One push that dies away: 0 at both ends of `length`, 1 at its early peak.
    static func bump(_ t: Double, _ length: Double) -> Double {
        guard t > 0, t < length else { return 0 }
        let x = t / length
        return sin(.pi * pow(x, 0.6)) * (1 - x) * 1.6
    }
}
