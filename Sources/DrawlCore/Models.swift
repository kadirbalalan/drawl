import Foundation

public struct TrackInfo: Sendable, Equatable, Codable {
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double
    public let isPlaying: Bool

    public init(
        title: String,
        artist: String,
        album: String = "",
        durationSeconds: Double,
        isPlaying: Bool = true
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.isPlaying = isPlaying
    }

    public var cacheKey: String {
        let normTitle = TrackMatcher.normalizeForKey(title)
        let normArtist = TrackMatcher.normalizeForKey(artist)
        let roundedDuration = Int(durationSeconds.rounded())
        return "\(normTitle)__\(normArtist)__\(roundedDuration)"
    }
}

public struct ArtworkColors: Sendable, Equatable, Codable {
    public let bgColorHex: String?
    public let textColorsHex: [String]

    public init(bgColorHex: String?, textColorsHex: [String]) {
        self.bgColorHex = bgColorHex
        self.textColorsHex = textColorsHex
    }
}

public enum LyricTimingType: String, Sendable, Equatable, Codable {
    case word = "Word"
    case line = "Line"
    case none = "None"
}

public enum LyricSource: String, Sendable, Equatable, Codable {
    case appleWord
    case appleLine
    case appleNone
    case lrclib
    case none

    public var displayName: String {
        switch self {
        case .appleWord:
            return "Apple, word by word"
        case .appleLine:
            return "Apple, line by line"
        case .appleNone:
            return "The lyrics of this song have no times"
        case .lrclib:
            return "LRCLIB"
        case .none:
            return "No lyrics"
        }
    }
}

public struct LyricSyllable: Sendable, Equatable, Codable {
    public let text: String
    public let begin: Double
    public let end: Double

    public init(text: String, begin: Double, end: Double) {
        self.text = text
        self.begin = begin
        self.end = end
    }
}

public struct LyricWord: Sendable, Equatable, Codable {
    public let syllables: [LyricSyllable]
    public let trailingSeparator: String

    public init(syllables: [LyricSyllable], trailingSeparator: String = "") {
        self.syllables = syllables
        self.trailingSeparator = trailingSeparator
    }

    public var text: String {
        syllables.map(\.text).joined()
    }

    public var begin: Double {
        syllables.first?.begin ?? 0
    }

    public var end: Double {
        syllables.last?.end ?? begin
    }

    /// Returns fill fraction in [0, 1] across syllables proportional to character count.
    public func fillProgress(at time: Double) -> Double {
        guard !syllables.isEmpty else { return 0 }
        if time <= begin { return 0 }
        if time >= end { return 1 }

        let totalChars = max(1, syllables.reduce(0) { $0 + max(1, $1.text.count) })
        var completedChars = 0.0

        for syllable in syllables {
            let count = Double(max(1, syllable.text.count))
            if time >= syllable.end {
                completedChars += count
            } else if time > syllable.begin {
                let dur = max(0.001, syllable.end - syllable.begin)
                let frac = min(1.0, max(0.0, (time - syllable.begin) / dur))
                completedChars += count * frac
                break
            } else {
                break
            }
        }

        return min(1.0, max(0.0, completedChars / Double(totalChars)))
    }
}

public struct LyricBackgroundSegment: Sendable, Equatable, Codable {
    public let text: String
    public let words: [LyricWord]
    public let begin: Double
    public let end: Double

    public init(text: String, words: [LyricWord], begin: Double, end: Double) {
        self.text = text
        self.words = words
        self.begin = begin
        self.end = end
    }
}

public struct LyricLine: Sendable, Equatable, Codable {
    public let begin: Double
    public let end: Double
    public let text: String
    public let words: [LyricWord]
    public let backgroundVocals: [LyricBackgroundSegment]
    public let agentID: String?
    public let key: String?
    public let songPart: String?
    public let language: String?

    public init(
        begin: Double,
        end: Double,
        text: String,
        words: [LyricWord] = [],
        backgroundVocals: [LyricBackgroundSegment] = [],
        agentID: String? = nil,
        key: String? = nil,
        songPart: String? = nil,
        language: String? = nil
    ) {
        self.begin = begin
        self.end = end
        self.text = text
        self.words = words
        self.backgroundVocals = backgroundVocals
        self.agentID = agentID
        self.key = key
        self.songPart = songPart
        self.language = language
    }

    public var isChorusOrRefrain: Bool {
        guard let part = songPart?.lowercased() else { return false }
        return part.contains("chorus") || part.contains("refrain")
    }
}

public struct LyricAgent: Sendable, Equatable, Codable {
    public let id: String
    public let type: String

    public init(id: String, type: String) {
        self.id = id
        self.type = type
    }
}

public enum LineAlignment: Sendable, Equatable {
    case center
    case left
    case right
}

public struct ActiveLyricState: Sendable, Equatable {
    public let currentIndex: Int?
    public let currentLine: LyricLine?
    public let nextLine: LyricLine?
    public let activeBackgroundVocals: [LyricBackgroundSegment]
    public let isInInstrumentalGap: Bool
    public let isVisible: Bool

    public init(
        currentIndex: Int?,
        currentLine: LyricLine?,
        nextLine: LyricLine?,
        activeBackgroundVocals: [LyricBackgroundSegment],
        isInInstrumentalGap: Bool,
        isVisible: Bool
    ) {
        self.currentIndex = currentIndex
        self.currentLine = currentLine
        self.nextLine = nextLine
        self.activeBackgroundVocals = activeBackgroundVocals
        self.isInInstrumentalGap = isInInstrumentalGap
        self.isVisible = isVisible
    }
}

public struct LyricsDocument: Sendable, Equatable, Codable {
    public let timing: LyricTimingType
    public let source: LyricSource
    public let lines: [LyricLine]
    public let agents: [LyricAgent]
    public let artwork: ArtworkColors?
    public let language: String?
    public let documentFingerprint: String

    public init(
        timing: LyricTimingType,
        source: LyricSource,
        lines: [LyricLine],
        agents: [LyricAgent] = [],
        artwork: ArtworkColors? = nil,
        language: String? = nil
    ) {
        self.timing = timing
        self.source = source
        self.lines = lines
        self.agents = agents
        self.artwork = artwork
        self.language = language
        self.documentFingerprint = Self.computeFingerprint(
            timing: timing,
            source: source,
            lines: lines,
            artwork: artwork,
            language: language
        )
    }

    private enum CodingKeys: String, CodingKey {
        case timing, source, lines, agents, artwork, language
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let timing = try c.decode(LyricTimingType.self, forKey: .timing)
        let source = try c.decode(LyricSource.self, forKey: .source)
        let lines = try c.decode([LyricLine].self, forKey: .lines)
        let agents = try c.decodeIfPresent([LyricAgent].self, forKey: .agents) ?? []
        let artwork = try c.decodeIfPresent(ArtworkColors.self, forKey: .artwork)
        let language = try c.decodeIfPresent(String.self, forKey: .language)
        self.init(timing: timing, source: source, lines: lines, agents: agents, artwork: artwork, language: language)
    }

    private static func computeFingerprint(
        timing: LyricTimingType,
        source: LyricSource,
        lines: [LyricLine],
        artwork: ArtworkColors?,
        language: String?
    ) -> String {
        var hash: UInt64 = 14695981039346656037
        @inline(__always) func mix(_ s: String) {
            for b in s.utf8 {
                hash ^= UInt64(b)
                hash &*= 1099511628211
            }
            hash ^= 0xFF
            hash &*= 1099511628211
        }
        mix(timing.rawValue)
        mix(source.rawValue)
        if let language { mix(language) }
        if let bg = artwork?.bgColorHex { mix(bg) }
        for tc in artwork?.textColorsHex ?? [] { mix(tc) }
        mix(String(lines.count))
        for l in lines {
            mix(l.text)
            mix(String(Int((l.begin * 1000).rounded())))
            mix(String(Int((l.end * 1000).rounded())))
            if let sp = l.songPart { mix(sp) }
            if let k = l.key { mix(k) }
        }
        return String(format: "%016llx", hash)
    }

    public var personAgentIDs: [String] {
        agents.filter { $0.type.lowercased() == "person" }.map(\.id)
    }

    public var hasTwoOrMorePersonAgents: Bool {
        personAgentIDs.count >= 2
    }

    public var primaryPersonAgentID: String? {
        personAgentIDs.first
    }

    public func alignment(for line: LyricLine) -> LineAlignment {
        guard hasTwoOrMorePersonAgents, let agentID = line.agentID else {
            return .center
        }
        if agentID == primaryPersonAgentID {
            return .left
        }
        return .right
    }

    /// Evaluates which line, next line, and background vocals are active at `time`.
    /// Long instrumental gaps (> 5s) fade out and come back 1s before the next line.
    public func activeState(at time: Double) -> ActiveLyricState {
        guard timing != .none, !lines.isEmpty else {
            return ActiveLyricState(
                currentIndex: nil,
                currentLine: nil,
                nextLine: nil,
                activeBackgroundVocals: [],
                isInInstrumentalGap: false,
                isVisible: false
            )
        }

        // Before first line
        let first = lines[0]
        if time < first.begin {
            if first.begin > 5.0 && time < first.begin - 1.0 {
                return ActiveLyricState(
                    currentIndex: nil,
                    currentLine: nil,
                    nextLine: first,
                    activeBackgroundVocals: [],
                    isInInstrumentalGap: true,
                    isVisible: false
                )
            }
            // Within 1s of first line (or short intro <= 5s): show upcoming first line as ghost
            return ActiveLyricState(
                currentIndex: 0,
                currentLine: first,
                nextLine: lines.count > 1 ? lines[1] : nil,
                activeBackgroundVocals: [],
                isInInstrumentalGap: false,
                isVisible: true
            )
        }

        // Find active or most recently finished line
        var lastStartedIndex: Int? = nil
        for i in lines.indices {
            if time >= lines[i].begin {
                lastStartedIndex = i
            } else {
                break
            }
        }

        guard let idx = lastStartedIndex else {
            return ActiveLyricState(
                currentIndex: nil,
                currentLine: nil,
                nextLine: first,
                activeBackgroundVocals: [],
                isInInstrumentalGap: false,
                isVisible: false
            )
        }

        let current = lines[idx]
        let next = (idx + 1 < lines.count) ? lines[idx + 1] : nil

        // Check if currently inside `current` line
        if time <= current.end {
            let activeBG = current.backgroundVocals.filter { time >= $0.begin && time <= $0.end }
            return ActiveLyricState(
                currentIndex: idx,
                currentLine: current,
                nextLine: next,
                activeBackgroundVocals: activeBG,
                isInInstrumentalGap: false,
                isVisible: true
            )
        }

        // Past current.end: check gap to next line
        if let nextLine = next {
            let gap = nextLine.begin - current.end
            if gap > 5.0 {
                if time < nextLine.begin - 1.0 {
                    return ActiveLyricState(
                        currentIndex: nil,
                        currentLine: nil,
                        nextLine: nextLine,
                        activeBackgroundVocals: [],
                        isInInstrumentalGap: true,
                        isVisible: false
                    )
                } else {
                    // Come back 1s before next line
                    let afterNext = (idx + 2 < lines.count) ? lines[idx + 2] : nil
                    return ActiveLyricState(
                        currentIndex: idx + 1,
                        currentLine: nextLine,
                        nextLine: afterNext,
                        activeBackgroundVocals: [],
                        isInInstrumentalGap: false,
                        isVisible: true
                    )
                }
            } else {
                // Short gap <= 5s: hold current line until next starts
                return ActiveLyricState(
                    currentIndex: idx,
                    currentLine: current,
                    nextLine: nextLine,
                    activeBackgroundVocals: [],
                    isInInstrumentalGap: false,
                    isVisible: true
                )
            }
        }

        // After the final line ends
        if time > current.end + 1.5 {
            return ActiveLyricState(
                currentIndex: nil,
                currentLine: nil,
                nextLine: nil,
                activeBackgroundVocals: [],
                isInInstrumentalGap: true,
                isVisible: false
            )
        }

        return ActiveLyricState(
            currentIndex: idx,
            currentLine: current,
            nextLine: nil,
            activeBackgroundVocals: [],
            isInInstrumentalGap: false,
            isVisible: true
        )
    }
}
