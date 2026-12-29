import Foundation

public struct CandidateTrackMetadata: Sendable, Equatable {
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double

    public init(title: String, artist: String, album: String = "", durationSeconds: Double) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
    }
}

public enum TrackMatcher {
    public static let maxDurationDifferenceSeconds: Double = 1.5

    /// Normalizes text for title/artist comparison: case, diacritics, Turkish dotless i, punctuation, whitespace.
    public static func normalize(_ input: String) -> String {
        // Normalize Turkish dotless i and dotted I before diacritic folding
        var s = input
            .replacingOccurrences(of: "İ", with: "I")
            .replacingOccurrences(of: "ı", with: "i")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")

        s = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        // Collapse whitespace
        let tokens = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return tokens.joined(separator: " ")
    }

    /// Produces a filesystem-safe normalized key component.
    public static func normalizeForKey(_ input: String) -> String {
        let stripped = stripCommonSuffixes(normalize(input))
        let allowed = CharacterSet.alphanumerics
        let scalars = stripped.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let collapsed = String(scalars)
            .components(separatedBy: "_")
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        return collapsed.isEmpty ? "unknown" : collapsed
    }

    /// Strips common release/edition/feature suffixes like "(Remastered)", "(feat. X)", "- 2011 Remaster".
    public static func stripCommonSuffixes(_ normalized: String) -> String {
        var result = normalized

        // Repeatedly strip trailing parenthetical or bracketed suffix if it looks like a metadata suffix
        let suffixKeywords = [
            "remaster", "feat", "ft.", "ft ", "featuring", "with ",
            "deluxe", "edition", "version", "mix", "edit", "live",
            "acoustic", "bonus", "explicit", "clean", "mono", "stereo",
            "single", "album", "demo", "instrumental", "soundtrack",
            "from ", "original", "anniversary", "extended", "radio"
        ]

        let parenPattern = #"\s*[\(\[]([^\)\]]+)[\)\]]\s*$"#
        if let regex = try? NSRegularExpression(pattern: parenPattern, options: .caseInsensitive) {
            while true {
                let ns = result as NSString
                let range = NSRange(location: 0, length: ns.length)
                guard let match = regex.firstMatch(in: result, range: range),
                      match.numberOfRanges >= 2 else { break }
                let inside = ns.substring(with: match.range(at: 1)).lowercased()
                let isYear = inside.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil
                let matchesKeyword = suffixKeywords.contains { inside.contains($0) }
                if isYear || matchesKeyword {
                    result = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    break
                }
            }
        }

        // Strip trailing dash suffixes like " - Remastered 2011", " - Single", " - Live"
        let dashPattern = #"\s+-\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: dashPattern, options: .caseInsensitive) {
            let ns = result as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: result, range: range),
               match.numberOfRanges >= 2 {
                let tail = ns.substring(with: match.range(at: 1)).lowercased()
                let isYear = tail.range(of: #"(19|20)\d{2}"#, options: .regularExpression) != nil
                let matchesKeyword = suffixKeywords.contains { tail.contains($0) }
                if isYear || matchesKeyword {
                    result = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public struct MatchScore: Comparable, Sendable {
        public let artistRank: Int      // 2 = exact, 1 = overlap/contains, 0 = none
        public let exactTitle: Bool     // true if full normalized title matched before suffix stripping
        public let durationDelta: Double

        public static func < (lhs: MatchScore, rhs: MatchScore) -> Bool {
            if lhs.artistRank != rhs.artistRank { return lhs.artistRank < rhs.artistRank }
            if lhs.exactTitle != rhs.exactTitle { return !lhs.exactTitle && rhs.exactTitle }
            return lhs.durationDelta > rhs.durationDelta
        }
    }

    /// Evaluates whether `candidate` matches `target`:
    /// duration within 1.5s AND normalized title equal (tolerating suffixes on one side),
    /// artist used as tie-breaker.
    public static func score(target: TrackInfo, candidate: CandidateTrackMetadata) -> MatchScore? {
        guard target.durationSeconds > 0, candidate.durationSeconds > 0 else { return nil }
        let delta = abs(target.durationSeconds - candidate.durationSeconds)
        guard delta <= maxDurationDifferenceSeconds else { return nil }

        let targetNorm = normalize(target.title)
        let candNorm = normalize(candidate.title)
        guard !targetNorm.isEmpty, !candNorm.isEmpty else { return nil }

        let exactTitle = (targetNorm == candNorm)
        if !exactTitle {
            let targetStripped = stripCommonSuffixes(targetNorm)
            let candStripped = stripCommonSuffixes(candNorm)
            guard !targetStripped.isEmpty, targetStripped == candStripped else {
                return nil
            }
        }

        let artistRank = artistMatchRank(targetArtist: target.artist, candidateArtist: candidate.artist)
        return MatchScore(artistRank: artistRank, exactTitle: exactTitle, durationDelta: delta)
    }

    /// Picks the best matching index from `candidates`, returning nil on no match or doubtful tie.
    public static func bestMatchIndex(
        for target: TrackInfo,
        in candidates: [CandidateTrackMetadata]
    ) -> Int? {
        var scored: [(index: Int, score: MatchScore)] = []
        for (idx, cand) in candidates.enumerated() {
            if let s = score(target: target, candidate: cand) {
                scored.append((idx, s))
            }
        }
        guard !scored.isEmpty else { return nil }
        scored.sort { $0.score > $1.score }

        let best = scored[0]
        // Doubtful match guard: if top two candidates have different artists, neither matches target artist,
        // and they tie on artistRank == 0, do not show lyrics on a doubtful match.
        if scored.count >= 2 && best.score.artistRank == 0 && scored[1].score.artistRank == 0 {
            let a0 = normalize(candidates[best.index].artist)
            let a1 = normalize(candidates[scored[1].index].artist)
            if a0 != a1 {
                return nil
            }
        }

        return best.index
    }

    private static func artistMatchRank(targetArtist: String, candidateArtist: String) -> Int {
        let a = normalize(targetArtist)
        let b = normalize(candidateArtist)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 2 }
        if a.contains(b) || b.contains(a) { return 1 }

        let tokensA = Set(a.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })
        let tokensB = Set(b.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })
        if !tokensA.isEmpty && !tokensB.isEmpty && !tokensA.isDisjoint(with: tokensB) {
            return 1
        }
        return 0
    }
}
