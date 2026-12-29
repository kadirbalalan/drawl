import Foundation

public enum LRCParser {
    private struct RawEntry {
        let time: Double
        let text: String
    }

    /// Parses standard LRC syncedLyrics into a line-timed LyricsDocument.
    public static func parse(
        _ lrc: String,
        trackDuration: Double? = nil,
        artwork: ArtworkColors? = nil
    ) -> LyricsDocument? {
        var entries: [RawEntry] = []

        let pattern = #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else { continue }

            var timestamps: [Double] = []
            var lastMatchEnd = 0
            for match in matches {
                guard match.numberOfRanges >= 3 else { continue }
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                guard let minutes = Double(minStr), let seconds = Double(secStr) else { continue }

                var fraction = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    if let fracVal = Double(fracStr) {
                        switch fracStr.count {
                        case 1: fraction = fracVal / 10.0
                        case 2: fraction = fracVal / 100.0
                        default: fraction = fracVal / 1000.0
                        }
                    }
                }
                timestamps.append(minutes * 60.0 + seconds + fraction)
                lastMatchEnd = max(lastMatchEnd, match.range.location + match.range.length)
            }

            let text = nsLine.substring(from: lastMatchEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            for ts in timestamps {
                entries.append(RawEntry(time: ts, text: text))
            }
        }

        guard !entries.isEmpty else { return nil }
        entries.sort { $0.time < $1.time }

        var lines: [LyricLine] = []
        for i in entries.indices {
            let entry = entries[i]
            // Empty LRC lines act as instrumental break / end-of-previous-line markers
            guard !entry.text.isEmpty else { continue }

            let nextTime: Double
            if i + 1 < entries.count {
                nextTime = max(entry.time + 0.2, entries[i + 1].time)
            } else if let dur = trackDuration, dur > entry.time {
                nextTime = min(entry.time + 6.0, dur)
            } else {
                nextTime = entry.time + 5.0
            }

            lines.append(
                LyricLine(
                    begin: entry.time,
                    end: nextTime,
                    text: entry.text,
                    words: [],
                    backgroundVocals: [],
                    agentID: nil,
                    key: nil,
                    songPart: nil
                )
            )
        }

        guard !lines.isEmpty else { return nil }
        return LyricsDocument(
            timing: .line,
            source: .lrclib,
            lines: lines,
            agents: [],
            artwork: artwork
        )
    }
}
