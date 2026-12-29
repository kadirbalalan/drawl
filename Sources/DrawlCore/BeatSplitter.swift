import Foundation

// Splits a lyric line into beats: a few words that share the screen, then a hard cut.

public enum LyricCasing {
    /// Choruses are set in capitals, with Turkish i/İ and ı/I handled by language.
    public static func applyCasing(_ text: String, isChorus: Bool, language: String?) -> String {
        guard isChorus else { return text }
        var lang = (language ?? "").lowercased()
        if lang.isEmpty { lang = text.contains(where: { "ğışĞİŞ".contains($0) }) ? "tr" : "en" }
        return text.uppercased(with: Locale(identifier: lang))
    }

    /// Commas, full stops, quotes and brackets around a word are noise at this size.
    public static func trimmed(_ text: String) -> String {
        let cut = text.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:\"“”„«»()[]…"))
        return cut.isEmpty ? text : cut
    }
}

public struct LyricBeat: Sendable, Equatable {
    public let beatIndex: Int
    public let wordIndices: [Int]
    public let begin: Double
    public let end: Double
    public let displayStart: Double
    public let displayEnd: Double
    public let heroWordIndex: Int?
    public let isSoloHeroBeat: Bool
}

public enum BeatSplitter {
    struct RawToken {
        let index: Int
        let text: String
        let begin: Double
        let end: Double
        let syllables: [LyricSyllable]
    }

    public static func computeBeats(
        for line: LyricLine,
        lineIndex: Int,
        lyrics: LyricsDocument,
        nextLine: LyricLine? = nil,
        isRepeatAlternate: Bool = false
    ) -> [LyricBeat] {
        let tokens = extractTokens(from: line, lyrics: lyrics)
        guard !tokens.isEmpty else { return [] }

        let gapToNextLine = (nextLine?.begin ?? .infinity) - line.end
        let isHardCutLineExit = gapToNextLine <= 0.40
        let lineExitEnd: Double
        if isHardCutLineExit, let next = nextLine {
            lineExitEnd = next.begin - 0.06
        } else {
            lineExitEnd = line.end + Double(tokens.count) * 0.032 + 0.16
        }

        if lyrics.timing == .line || line.words.isEmpty {
            return [
                LyricBeat(
                    beatIndex: 0,
                    wordIndices: Array(0..<tokens.count),
                    begin: line.begin,
                    end: line.end,
                    displayStart: line.begin - 0.06,
                    displayEnd: max(line.end + 0.05, lineExitEnd),
                    heroWordIndex: nil,
                    isSoloHeroBeat: false
                )
            ]
        }

        // 1. Hero word identification
        let heroIdx = detectHeroWordIndex(in: tokens)
        let heroGetsOwnBeat: Bool = {
            guard let h = heroIdx else { return false }
            let dur = tokens[h].end - tokens[h].begin
            return dur > 0.90 && tokens.count >= 2
        }()

        // 2. Initial beat segmentation: 1..4 words, max ~20 chars
        var groups: [Range<Int>] = []
        if heroGetsOwnBeat, let h = heroIdx {
            if h > 0 {
                groups.append(contentsOf: splitIntoBeatRanges(0..<h, tokens: tokens, heroIdx: nil, isRepeat: isRepeatAlternate))
            }
            // The few words that lead up to a held word share its beat: small, small, huge.
            if let lead = groups.last, lead.count <= 4,
               lead.reduce(0, { $0 + tokens[$1].text.count + 1 }) <= 26 {
                groups[groups.count - 1] = lead.lowerBound..<(h + 1)
            } else {
                groups.append(h..<(h + 1))
            }
            if h + 1 < tokens.count {
                groups.append(contentsOf: splitIntoBeatRanges((h + 1)..<tokens.count, tokens: tokens, heroIdx: nil, isRepeat: isRepeatAlternate))
            }
        } else {
            groups = splitIntoBeatRanges(0..<tokens.count, tokens: tokens, heroIdx: heroIdx, isRepeat: isRepeatAlternate)
        }

        if isRepeatAlternate && groups.count == 1 && tokens.count >= 3 && !heroGetsOwnBeat {
            let splitAt = max(1, tokens.count / 2)
            groups = [0..<splitAt, splitAt..<tokens.count]
        }

        @inline(__always) func isProtectedSoloHero(_ r: Range<Int>) -> Bool {
            guard heroGetsOwnBeat, let h = heroIdx else { return false }
            return r.upperBound == h + 1
        }

        // 3. Never leave a lone short word (<= 3 letters) as its own beat unless whole line or held > 0.7s
        var changed = true
        while changed && groups.count > 1 {
            changed = false
            for i in groups.indices {
                let r = groups[i]
                if r.count == 1 && !isProtectedSoloHero(r) {
                    let tok = tokens[r.lowerBound]
                    let letters = tok.text.filter(\.isLetter).count
                    let dur = tok.end - tok.begin
                    if letters <= 3 && dur <= 0.70 {
                        let leftOK = (i > 0) && !isProtectedSoloHero(groups[i - 1])
                        let rightOK = (i + 1 < groups.count) && !isProtectedSoloHero(groups[i + 1])
                        if !leftOK && !rightOK { continue }
                        let mergeLeft: Bool
                        if leftOK && !rightOK { mergeLeft = true }
                        else if rightOK && !leftOK { mergeLeft = false }
                        else { mergeLeft = groups[i - 1].count <= groups[i + 1].count }

                        if mergeLeft {
                            groups[i - 1] = groups[i - 1].lowerBound..<r.upperBound
                            groups.remove(at: i)
                        } else {
                            groups[i + 1] = r.lowerBound..<groups[i + 1].upperBound
                            groups.remove(at: i)
                        }
                        changed = true
                        break
                    }
                }
            }
        }

        // 4. Short-beat merge:
        // - NEVER merge into or out of a protected solo hero beat (held > 0.9s)!
        // - A lone last word may follow as its own beat if held >= 0.35s!
        var merged = true
        while merged && groups.count > 1 {
            merged = false
            for i in groups.indices {
                let r = groups[i]
                if isProtectedSoloHero(r) { continue }

                let bStart = tokens[r.lowerBound].begin
                let isLastGroup = (i == groups.count - 1)
                let bEnd: Double
                if !isLastGroup {
                    bEnd = tokens[groups[i + 1].lowerBound].begin
                } else {
                    bEnd = min(lineExitEnd, max(tokens[r.upperBound - 1].end, bStart))
                }
                let dur = bEnd - bStart

                // Allow a lone trailing word held >= 0.35s after a solo hero (or at end of line)
                let minAllowedDur = (isLastGroup && r.count == 1) ? 0.35 : 0.45
                if dur < minAllowedDur {
                    let leftIsHero = (i > 0) && isProtectedSoloHero(groups[i - 1])
                    let rightIsHero = (i + 1 < groups.count) && isProtectedSoloHero(groups[i + 1])

                    let canMergeLeft = (i > 0) && !leftIsHero && (groups[i - 1].count + r.count <= 6)
                    let canMergeRight = (i + 1 < groups.count) && !rightIsHero && (groups[i + 1].count + r.count <= 6)
                    let forceMergeLeft = (dur < 0.25) && (i > 0) && !leftIsHero
                    let forceMergeRight = (dur < 0.25) && (i + 1 < groups.count) && !rightIsHero

                    if canMergeLeft || canMergeRight || forceMergeLeft || forceMergeRight {
                        let mergeLeft: Bool
                        if (canMergeLeft || forceMergeLeft) && !(canMergeRight || forceMergeRight) {
                            mergeLeft = true
                        } else if (canMergeRight || forceMergeRight) && !(canMergeLeft || forceMergeLeft) {
                            mergeLeft = false
                        } else {
                            mergeLeft = groups[i - 1].count <= groups[i + 1].count
                        }

                        if mergeLeft {
                            groups[i - 1] = groups[i - 1].lowerBound..<r.upperBound
                            groups.remove(at: i)
                        } else {
                            groups[i + 1] = r.lowerBound..<groups[i + 1].upperBound
                            groups.remove(at: i)
                        }
                        merged = true
                        break
                    }
                }
            }
        }

        // 5. Build LyricBeat list with exact non-overlapping hard-cut display windows
        var result: [LyricBeat] = []
        for (bIdx, r) in groups.enumerated() {
            let firstTok = tokens[r.lowerBound]
            let lastTok = tokens[r.upperBound - 1]
            let firstDur = max(0.05, firstTok.end - firstTok.begin)
            let leadIn = (firstDur < 0.20 && heroIdx != r.lowerBound) ? 0.01 : 0.06
            var dStart = firstTok.begin - leadIn

            if let prev = result.last, let prevLastIdx = prev.wordIndices.last {
                let prevLastBegin = tokens[prevLastIdx].begin
                if firstTok.begin > prevLastBegin {
                    dStart = max(dStart, min(firstTok.begin, prevLastBegin + 0.025))
                }
            }

            let bHero: Int? = (heroIdx != nil && r.contains(heroIdx!)) ? heroIdx : nil
            let isSoloHero = (bHero != nil && r.count == 1)

            result.append(LyricBeat(
                beatIndex: bIdx,
                wordIndices: Array(r),
                begin: firstTok.begin,
                end: lastTok.end,
                displayStart: dStart,
                displayEnd: lineExitEnd,
                heroWordIndex: bHero,
                isSoloHeroBeat: isSoloHero
            ))
        }

        for i in 0..<(result.count - 1) {
            let cur = result[i]
            let nextStart = result[i + 1].displayStart
            result[i] = LyricBeat(
                beatIndex: cur.beatIndex,
                wordIndices: cur.wordIndices,
                begin: cur.begin,
                end: cur.end,
                displayStart: cur.displayStart,
                displayEnd: max(cur.displayStart + 0.001, nextStart),
                heroWordIndex: cur.heroWordIndex,
                isSoloHeroBeat: cur.isSoloHeroBeat
            )
        }

        if let last = result.last, let lastWordIdx = last.wordIndices.last {
            let minNeededEnd = tokens[lastWordIdx].begin + 0.025
            let clampedEnd = max(last.displayStart + 0.05, max(lineExitEnd, minNeededEnd))
            result[result.count - 1] = LyricBeat(
                beatIndex: last.beatIndex,
                wordIndices: last.wordIndices,
                begin: last.begin,
                end: last.end,
                displayStart: last.displayStart,
                displayEnd: clampedEnd,
                heroWordIndex: last.heroWordIndex,
                isSoloHeroBeat: last.isSoloHeroBeat
            )
        }

        return result
    }

    private static func splitIntoBeatRanges(
        _ range: Range<Int>,
        tokens: [RawToken],
        heroIdx: Int?,
        isRepeat: Bool
    ) -> [Range<Int>] {
        let count = range.count
        guard count > 0 else { return [] }
        let charCount = range.reduce(0) { $0 + tokens[$1].text.count + 1 } - 1
        if (count <= 4 && charCount <= 20) || count == 1 {
            return [range]
        }

        let punctSet = CharacterSet(charactersIn: ",.;:!?—-")
        var maxSilence = 0.01
        for i in (range.lowerBound + 1)..<range.upperBound {
            maxSilence = max(maxSilence, max(0, tokens[i].begin - tokens[i - 1].end))
        }

        let totalChars = Double(max(1, charCount))
        var bestSplit = range.lowerBound + count / 2
        var bestScore = -Double.infinity

        for split in (range.lowerBound + 1)..<range.upperBound {
            let prevText = tokens[split - 1].text
            let hasPunct = prevText.unicodeScalars.last.map { punctSet.contains($0) } ?? false
            let silence = max(0, tokens[split].begin - tokens[split - 1].end)
            let beforeHero = (heroIdx == split)

            let leftChars = Double((range.lowerBound..<split).reduce(0) { $0 + tokens[$1].text.count + 1 })
            let targetFrac = isRepeat ? 0.38 : 0.50
            let balanceErr = abs((leftChars / totalChars) - targetFrac)

            var score = 0.0
            if hasPunct { score += 4.0 }
            score += (silence / maxSilence) * 2.2
            if beforeHero { score += 3.0 }
            score -= balanceErr * 2.6

            if split == range.lowerBound + 1 {
                let t0 = tokens[range.lowerBound]
                if t0.text.filter(\.isLetter).count <= 3 && (t0.end - t0.begin) <= 0.70 {
                    score -= 3.5
                }
            }
            if split == range.upperBound - 1 {
                let tLast = tokens[range.upperBound - 1]
                if tLast.text.filter(\.isLetter).count <= 3 && (tLast.end - tLast.begin) <= 0.70 {
                    score -= 3.5
                }
            }

            if score > bestScore {
                bestScore = score
                bestSplit = split
            }
        }

        return splitIntoBeatRanges(range.lowerBound..<bestSplit, tokens: tokens, heroIdx: heroIdx, isRepeat: isRepeat)
            + splitIntoBeatRanges(bestSplit..<range.upperBound, tokens: tokens, heroIdx: heroIdx, isRepeat: isRepeat)
    }

    static func extractTokens(from line: LyricLine, lyrics: LyricsDocument) -> [RawToken] {
        let isChorus = line.isChorusOrRefrain
        let lang = line.language ?? lyrics.language
        var tokens: [RawToken] = []
        if !line.words.isEmpty && lyrics.timing == .word {
            for (i, w) in line.words.enumerated() {
                let cased = LyricCasing.applyCasing(w.text, isChorus: isChorus, language: lang)
                guard !cased.isEmpty else { continue }
                tokens.append(RawToken(index: i, text: cased, begin: w.begin, end: w.end, syllables: w.syllables))
            }
        } else {
            let parts = line.text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            for (i, part) in parts.enumerated() {
                let cased = LyricCasing.applyCasing(part, isChorus: isChorus, language: lang)
                tokens.append(RawToken(index: i, text: cased, begin: line.begin, end: line.end, syllables: []))
            }
        }
        return tokens
    }

    static func detectHeroWordIndex(in tokens: [RawToken]) -> Int? {
        guard !tokens.isEmpty else { return nil }
        if tokens.count == 1 {
            let dur = tokens[0].end - tokens[0].begin
            return dur >= 0.70 ? tokens[0].index : nil
        }
        var scores: [(idx: Int, score: Double, dur: Double)] = []
        for tok in tokens {
            let dur = max(0, tok.end - tok.begin)
            let letters = max(1, tok.text.filter(\.isLetter).count)
            scores.append((tok.index, dur / Double(letters), dur))
        }
        let sorted = scores.map(\.score).sorted()
        let median = sorted[sorted.count / 2]
        guard let best = scores.filter({ $0.dur >= 0.35 }).max(by: { $0.score < $1.score }) else {
            return nil
        }
        if best.score >= max(0.05, median * 1.35) || best.dur >= 0.70 {
            return best.idx
        }
        return nil
    }
}
