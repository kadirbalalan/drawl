import AppKit
import ImageIO
import UniformTypeIdentifiers
import DrawlCore

/// Offscreen modes: contact sheets to look at, and numbers over the whole lyrics cache.
/// They draw through the real overlay view inside a window that is never shown, so what is wrong
/// on screen is wrong here too. No mode prints or stores lyric text.
@MainActor
enum Workbench {
    static let canvas = CGSize(width: 1728, height: 1117)
    static let artwork = ArtworkColors(bgColorHex: "111827", textColorsHex: ["F4F7FF", "FF3B30", "38BDF8"])

    static func makeHost() -> (window: NSWindow, view: LyricOverlayView) {
        let frame = CGRect(origin: .zero, size: canvas)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        let view = LyricOverlayView(frame: frame)
        window.contentView = view
        view.superview?.wantsLayer = true
        window.layoutIfNeeded()
        return (window, view)
    }

    // MARK: - Sample lines, written for this project

    /// Each entry: word (syllables split by "·"), start, end.
    static func line(
        _ words: [(String, Double, Double)], part: String = "Verse", echo: (String, Double, Double)? = nil
    ) -> LyricLine {
        let built = words.enumerated().map { i, word -> LyricWord in
            let parts = word.0.components(separatedBy: "·")
            let step = (word.2 - word.1) / Double(parts.count)
            return LyricWord(
                syllables: parts.enumerated().map {
                    LyricSyllable(text: $1, begin: word.1 + step * Double($0), end: word.1 + step * Double($0 + 1))
                },
                trailingSeparator: i == words.count - 1 ? "" : " "
            )
        }
        return LyricLine(
            begin: words.first!.1, end: words.last!.2, text: built.map(\.text).joined(separator: " "), words: built,
            backgroundVocals: echo.map { [LyricBackgroundSegment(text: $0.0, words: [], begin: $0.1, end: $0.2)] } ?? [],
            key: "\(words.first!.1)", songPart: part, language: "en"
        )
    }

    /// Also what `--demo` and `--frames` play.
    static let sample = LyricsDocument(timing: .word, source: .appleWord, lines: [
        line([("Some·one", 0.6, 1.0), ("up·stairs", 1.05, 1.5), ("is", 1.55, 1.7), ("learn·ing", 1.75, 2.15), ("pi·a·no", 2.2, 3.9)]),
        line([("Same", 4.2, 4.45), ("four", 4.5, 4.75), ("bars", 4.8, 5.2), ("since", 5.25, 5.5), ("June", 5.55, 6.0)]),
        line([("wrong", 6.1, 6.3), ("note", 6.35, 6.55), ("wrong", 6.6, 6.8), ("note", 6.85, 7.05), ("wait", 7.1, 7.3), ("wait", 7.35, 7.55), ("right", 7.6, 7.8), ("note", 7.85, 8.6)]),
        line([("A·gain", 8.9, 9.3), ("a·gaaain", 9.4, 11.6)], part: "Chorus", echo: ("(from the top)", 10.2, 11.4)),
        line([("A·gain", 12.0, 12.4), ("a·gaaain", 12.5, 14.2)], part: "Chorus"),
        line([("Don't", 14.6, 14.85), ("you", 14.9, 15.05), ("stop", 15.1, 16.6), ("now", 16.7, 17.6)], part: "Chorus")
    ], artwork: artwork, language: "en")

    static let lineTimed = LyricsDocument(timing: .line, source: .appleLine, lines: [
        LyricLine(begin: 1, end: 4.5, text: "The neighbours have closed every window", key: "L1", songPart: "Verse", language: "en"),
        LyricLine(begin: 4.8, end: 8, text: "She is only on page two", key: "L2", songPart: "Verse", language: "en")
    ], artwork: artwork, language: "en")

    /// Comes in after three seconds of music.
    static let counted = LyricsDocument(timing: .word, source: .appleWord, lines: [
        line([("Turn", 3.0, 3.3), ("the", 3.35, 3.5), ("page", 3.55, 4.6)])
    ], artwork: artwork, language: "en")

    // MARK: - Contact sheets

    static func runFilmstrips(outputDir: String) throws {
        let dir = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let host = makeHost()
        let edit = OverlaySettings()
        func steps(_ from: Double, _ to: Double, _ count: Int) -> [Double] {
            (0..<count).map { from + (to - from) * Double($0) / Double(count - 1) }
        }
        let sheets: [(String, LyricsDocument, [Double], OverlaySettings, NSColor)] = [
            ("1_verse", sample, [0.3, 0.7, 1.25, 1.6, 2.0, 2.25, 2.7, 3.3, 3.85, 4.3, 4.7, 5.7], edit, .gray),
            ("2_fast", sample, [6.15, 6.35, 6.55, 6.75, 6.95, 7.2, 7.45, 7.7, 8.0, 8.4, 8.7, 8.95], edit, .gray),
            ("3_chorus", sample, [9.0, 9.35, 9.5, 10.0, 10.6, 11.2, 11.7, 12.2, 13.0, 14.8, 15.6, 17.3], edit, .gray),
            ("4_landing", sample, steps(2.12, 2.32, 12), edit, .gray),
            ("5_cut", sample, steps(4.0, 4.24, 12), edit, .gray),
            ("9_fill", sample, steps(5.95, 6.75, 12), edit, .gray),
            ("10_count_in", counted, [0.6, 0.8, 1.0, 1.2, 1.5, 1.7, 2.1, 2.5, 2.8, 3.0, 3.2, 3.5], edit, .darkGray),
            ("6_line_timed", lineTimed, [0.95, 1.0, 1.05, 1.15, 1.3, 2.5, 4.4, 4.78, 5.2], edit, .gray),
            ("7_white", sample, [1.25, 2.0, 3.5, 5.7, 7.7, 10.6], edit, .white),
            ("8_calm", sample, [0.5, 1.2, 2.5, 4.5, 7.4, 10.6], OverlaySettings(mode: .calm), .white)
        ]
        for (name, doc, times, settings, ground) in sheets {
            try sheet(host, doc, times, settings, ground, to: dir.appendingPathComponent("\(name).png"))
        }
        print("Wrote \(sheets.count) sheets to \(dir.path)")
    }

    private static func sheet(
        _ host: (window: NSWindow, view: LyricOverlayView), _ doc: LyricsDocument, _ times: [Double],
        _ settings: OverlaySettings, _ ground: NSColor, to url: URL
    ) throws {
        // The part of the screen where the words live.
        let shown = CGRect(x: 0, y: canvas.height * 0.06, width: canvas.width, height: canvas.height * 0.88)
        let columns = 3
        let cell = CGSize(width: 640, height: 640 * shown.height / shown.width)
        let rows = (times.count + columns - 1) / columns
        let size = CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows))
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        for (i, t) in times.enumerated() {
            host.view.render(at: t, lyrics: doc, settings: settings)
            CATransaction.flush()
            let origin = CGPoint(
                x: cell.width * CGFloat(i % columns),
                y: size.height - cell.height * CGFloat(i / columns + 1)
            )
            context.saveGState()
            context.clip(to: CGRect(origin: origin, size: cell))
            context.setFillColor(ground.usingColorSpace(.sRGB)!.cgColor)
            context.fill(CGRect(origin: origin, size: cell))
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: cell.width / shown.width, y: cell.width / shown.width)
            context.translateBy(x: 0, y: -shown.minY)
            // The window's own frame layer, which is not flipped: the same way up as the screen.
            host.view.superview?.layer?.render(in: context)
            context.restoreGState()
            context.setStrokeColor(CGColor(gray: 0.25, alpha: 1))
            context.stroke(CGRect(origin: origin, size: cell))
            let label = NSAttributedString(string: String(format: "%.3f", t), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.systemTeal
            ])
            context.textPosition = CGPoint(x: origin.x + 10, y: origin.y + cell.height - 22)
            CTLineDraw(CTLineCreateWithAttributedString(label), context)
        }
        guard let image = context.makeImage(),
              let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
    }

    // MARK: - Frames of the demo, for the picture in the README

    /// 20 frames per second over a text file set as in an editor. `scripts/demo-gif.sh` joins them.
    static func runFrames(outputDir: String, groundFile: String) throws {
        let dir = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = try String(contentsOfFile: groundFile, encoding: .utf8)
        let size = CGSize(width: 960, height: 620)
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.setFillColor(CGColor(srgbRed: 0.09, green: 0.1, blue: 0.12, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for (i, row) in text.components(separatedBy: "\n").prefix(36).enumerated() {
            let y = size.height - 24 - CGFloat(i) * 17
            for (string, x, gray) in [(String(i + 1), 16.0, 0.32), (row, 48.0, 0.62)] {
                let set = NSAttributedString(string: string, attributes: [
                    .font: font, .foregroundColor: NSColor(white: gray, alpha: 1)
                ])
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(set), context)
            }
        }
        guard let ground = context.makeImage() else { return }
        let host = makeHost()
        let settings = OverlaySettings(opacity: 0.5)
        var count = 0
        for t in stride(from: 0.4, to: 11.9, by: 0.05) {
            try autoreleasepool {
                host.view.render(at: t, lyrics: sample, settings: settings)
                CATransaction.flush()
                context.draw(ground, in: CGRect(origin: .zero, size: size))
                context.saveGState()
                context.scaleBy(x: size.width / canvas.width, y: size.height / canvas.height)
                host.view.superview?.layer?.render(in: context)
                context.restoreGState()
                guard let image = context.makeImage() else { return }
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                try png?.write(to: dir.appendingPathComponent(String(format: "%04d.png", count)))
                count += 1
            }
        }
        print("Wrote \(count) frames to \(dir.path)")
    }

    // MARK: - Numbers

    private static func cachedSongs() -> [LyricsDocument] {
        switch AppleMusicCacheReader().readAllCachedDocuments() {
        case .success(let songs): return songs
        case .failure(let error):
            fputs("Cannot read Music's cache: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func runAudit() {
        let started = ProcessInfo.processInfo.systemUptime
        let settings = OverlaySettings()
        let screen = CGRect(origin: .zero, size: canvas)
        let songs = cachedSongs().filter { $0.timing != .none }
        var previews = 0, badPreviews = 0, badEchoes = 0, counts = 0, badCounts = 0
        var cues = 0, words = 0, overlaps = 0, outside = 0, unseen = 0, wrongOrder = 0, short = 0, opening = 0
        var heroSizes: [Double] = [], otherSizes: [Double] = [], blockWidths: [Double] = []
        for song in songs {
            let score = Choreography.score(for: song, settings: settings, canvas: canvas)
            counts += score.counts.count
            for echo in score.echoes {
                for cue in score.cues where cue.appear < echo.end && cue.end > echo.begin {
                    if echo.frame.intersects(cue.block) || echo.frame.intersects(cue.waiting ?? .null) { badEchoes += 1 }
                }
            }
            for count in score.counts {
                let hits = score.cues.contains { $0.appear < count.begin + 0.8 && $0.end > count.begin
                        // During a countdown the block after the first one is still waiting.
                        && ($0.waiting ?? $0.block).intersects(count.frame) }
                if hits || !screen.contains(count.frame) { badCounts += 1 }
            }
            for (i, cue) in score.cues.enumerated() {
                cues += 1
                if cue.end - cue.start < 0.25 { short += 1 }
                blockWidths.append(cue.block.width)
                if let waiting = cue.waiting {
                    previews += 1
                    let before = score.cues[i - 1].block
                    if !screen.contains(waiting) || waiting.minY < before.maxY { badPreviews += 1 }
                    if abs(before.minY + waiting.maxY - canvas.height) > 2 { badPreviews += 1 }
                }
                for (i, word) in cue.words.enumerated() {
                    words += 1
                    if word.closed != nil { opening += 1 }
                    if word.isHero { heroSizes.append(word.shape.size) } else { otherSizes.append(word.shape.size) }
                    if !screen.contains(word.frame) { outside += 1 }
                    if word.begin >= cue.end { unseen += 1 }
                    for other in cue.words[(i + 1)...] {
                        // Ink may tuck under ink by a hair; more than that is a collision.
                        let hit = word.frame.intersection(other.frame)
                        if !hit.isNull, hit.width > 2, hit.height > 2 { overlaps += 1 }
                        if other.row != word.row, other.frame.midY <= word.frame.midY { wrongOrder += 1 }
                    }
                }
            }
        }
        func spread(_ list: [Double]) -> String {
            let s = list.sorted()
            guard !s.isEmpty else { return "-" }
            return [0, s.count / 10, s.count / 2, s.count * 9 / 10, s.count - 1].map { String(Int(s[$0])) }.joined(separator: " / ")
        }
        print("Songs: \(songs.count), cues: \(cues), words: \(words), held words that open up: \(opening)")
        print("Hero size, pt (min / p10 / median / p90 / max): \(spread(heroSizes))")
        print("Other words, pt: \(spread(otherSizes))")
        print("Block width, pt: \(spread(blockWidths))")
        print("Overlapping words: \(overlaps)")
        print("Words outside the screen: \(outside)")
        print("Blocks waiting below another: \(previews), outside the screen, on the words or off centre: \(badPreviews)")
        print("Countdown numbers: \(counts), outside the screen or on the words: \(badCounts)")
        print("Echoes on the words: \(badEchoes)")
        print("Words never shown: \(unseen)")
        print("Later rows above earlier ones: \(wrongOrder)")
        print("Cues under 0.25 s: \(short)")
        let upright = isUprightOnScreen()
        print("Second row below the first on screen, block in the middle: \(upright ? "yes" : "NO")")
        print(String(format: "Elapsed: %.1f s", ProcessInfo.processInfo.systemUptime - started))
        if badCounts + badEchoes + badPreviews + overlaps + outside + unseen + wrongOrder > 0 || !upright { exit(1) }
    }

    /// Measured on the real layers against the window's own frame, whose y axis points up. The engine
    /// alone cannot tell: the words were once laid out correctly and still shown upside down.
    private static func isUprightOnScreen() -> Bool {
        let host = makeHost()
        // Before the first word everything is an outline: the first block and the one below it.
        host.view.render(at: 0.4, lyrics: sample, settings: OverlaySettings())
        guard let frame = host.view.superview?.layer, let cues = host.view.score?.cues, cues.count > 1,
              let top = cues[0].words.first(where: { $0.row == 0 }), let below = cues[0].words.first(where: { $0.row == 1 }),
              let last = cues[1].words.last,
              let highest = host.view.stage.box(of: top.id + ".waiting", in: frame),
              let lowest = host.view.stage.box(of: last.id + ".waiting", in: frame) else {
            return false
        }
        host.view.render(at: 1.3, lyrics: sample, settings: OverlaySettings())
        guard let first = host.view.stage.box(of: top.id, in: frame),
              let second = host.view.stage.box(of: below.id, in: frame),
              let waiting = host.view.stage.box(of: last.id + ".waiting", in: frame) else {
            return false
        }
        let middle = (highest.maxY + lowest.minY) / 2
        return second.midY < first.minY && waiting.midY < second.minY && abs(middle - canvas.height * 0.5) < 20
    }

    /// 60 frames per song second through the real layers, without waiting between frames.
    static func runBench() {
        let host = makeHost()
        let songs = cachedSongs().filter { $0.timing == .word && $0.lines.count >= 15 }.prefix(3)
        var frames: [Double] = []
        var seconds = 0.0
        print(String(format: "Memory at start: %.0f MB", footprint()))
        let cpu = cpuSeconds()
        var slow: [String] = []
        for song in songs {
            guard let first = song.lines.first, let last = song.lines.last else { continue }
            seconds += last.end - first.begin
            var t = first.begin - 0.5
            while t < last.end + 1 {
                autoreleasepool {
                    let began = ProcessInfo.processInfo.systemUptime
                    let moving = host.view.render(at: t, lyrics: song, settings: OverlaySettings())
                    CATransaction.flush()
                    frames.append((ProcessInfo.processInfo.systemUptime - began) * 1000)
                    if frames.last! > 16 { slow.append(String(format: "%.0f ms at %.1f s", frames.last!, t - first.begin)) }
                    t += 1.0 / 60
                    if !moving, let score = host.view.score {
                        t = max(t, Choreography.nextChange(after: t, score: score) ?? .infinity)
                    }
                }
                host.view.finishPreparing()
            }
            print(String(format: "Memory after a song: %.0f MB", footprint()))
        }
        frames.sort()
        guard !frames.isEmpty else { return }
        print(String(format: "Frames: %d over %.0f s of songs", frames.count, seconds))
        print(String(format: "Frame, ms (median / p99 / longest): %.2f / %.2f / %.2f",
                     frames[frames.count / 2], frames[frames.count * 99 / 100], frames.last!))
        print("Frames over 16 ms, by time from the first word: \(slow.isEmpty ? "none" : slow.joined(separator: ", "))")
        print(String(format: "CPU: %.1f%% of one core", (cpuSeconds() - cpu) / seconds * 100))
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// The number Activity Monitor shows.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
