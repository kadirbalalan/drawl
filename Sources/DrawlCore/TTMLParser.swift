import Foundation

public enum TTMLTimeParser {
    /// Parses TTML timestamps: "22.038", "1:04.383", "1:02:03.456" (also optional "s" suffix).
    public static func parse(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("s") {
            s.removeLast()
        }
        let parts = s.split(separator: ":")
        switch parts.count {
        case 1:
            return Double(parts[0])
        case 2:
            guard let m = Double(parts[0]), let sec = Double(parts[1]) else { return nil }
            return m * 60.0 + sec
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + sec
        default:
            return nil
        }
    }
}

public enum TTMLParser {
    public static func parse(
        _ ttml: String,
        artwork: ArtworkColors? = nil
    ) -> LyricsDocument? {
        guard let data = ttml.data(using: .utf8) else { return nil }
        let delegate = TTMLXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse() else { return nil }

        let timing = delegate.timing
        let source: LyricSource
        switch timing {
        case .word:
            source = .appleWord
        case .line:
            source = .appleLine
        case .none:
            source = .appleNone
        }

        if timing == .none {
            return LyricsDocument(
                timing: .none,
                source: .appleNone,
                lines: [],
                agents: delegate.agents,
                artwork: artwork,
                language: delegate.documentLanguage
            )
        }

        let sortedLines = delegate.lines.sorted {
            if $0.begin != $1.begin { return $0.begin < $1.begin }
            return $0.end < $1.end
        }

        return LyricsDocument(
            timing: timing,
            source: source,
            lines: sortedLines,
            agents: delegate.agents,
            artwork: artwork,
            language: delegate.documentLanguage
        )
    }
}

private final class TTMLXMLDelegate: NSObject, XMLParserDelegate {
    var timing: LyricTimingType = .line
    var agents: [LyricAgent] = []
    var lines: [LyricLine] = []
    var documentLanguage: String?

    private var currentSongPart: String?

    // Active <p> state
    private var inParagraph = false
    private var pBegin: Double?
    private var pEnd: Double?
    private var pAgent: String?
    private var pKey: String?
    private var pLanguage: String?
    private var pPlainText = ""
    private var pWords: [LyricWord] = []
    private var pCurrentSyllables: [LyricSyllable] = []
    private var pPendingSeparator = ""
    private var pHasSeenTimedSpan = false
    private var pBackgroundVocals: [LyricBackgroundSegment] = []

    // Active <span ttm:role="x-bg"> state
    private var inBackgroundSpan = false
    private var bgBegin: Double?
    private var bgEnd: Double?
    private var bgPlainText = ""
    private var bgWords: [LyricWord] = []
    private var bgCurrentSyllables: [LyricSyllable] = []
    private var bgPendingSeparator = ""
    private var bgHasSeenTimedSpan = false

    // Active timed <span> state
    private var inTimedSpan = false
    private var spanBegin: Double?
    private var spanEnd: Double?
    private var spanText = ""

    // Track nesting depth of non-timed/unknown spans inside <p> or x-bg
    private enum SpanKind {
        case background
        case timed
        case other
    }
    private var spanStack: [SpanKind] = []

    private func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    private func attribute(_ attrs: [String: String], localName target: String) -> String? {
        if let direct = attrs[target] { return direct }
        for (k, v) in attrs {
            if localName(k) == target {
                return v
            }
        }
        return nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)

        switch name {
        case "tt":
            if let lang = attribute(attributeDict, localName: "lang") {
                documentLanguage = lang
            }
            if let timingAttr = attribute(attributeDict, localName: "timing") {
                switch timingAttr.lowercased() {
                case "word": timing = .word
                case "line": timing = .line
                case "none": timing = .none
                default: timing = .line
                }
            }

        case "body":
            if documentLanguage == nil, let lang = attribute(attributeDict, localName: "lang") {
                documentLanguage = lang
            }

        case "agent":
            let id = attribute(attributeDict, localName: "id") ?? ""
            let type = attribute(attributeDict, localName: "type") ?? "other"
            if !id.isEmpty {
                agents.append(LyricAgent(id: id, type: type))
            }

        case "div":
            currentSongPart = attribute(attributeDict, localName: "songPart")

        case "p":
            inParagraph = true
            pBegin = TTMLTimeParser.parse(attribute(attributeDict, localName: "begin"))
            pEnd = TTMLTimeParser.parse(attribute(attributeDict, localName: "end"))
            pAgent = attribute(attributeDict, localName: "agent")
            pKey = attribute(attributeDict, localName: "key")
            pLanguage = attribute(attributeDict, localName: "lang") ?? documentLanguage
            pPlainText = ""
            pWords = []
            pCurrentSyllables = []
            pPendingSeparator = ""
            pHasSeenTimedSpan = false
            pBackgroundVocals = []
            spanStack = []

        case "span":
            guard inParagraph else { return }
            let role = attribute(attributeDict, localName: "role")
            let begin = TTMLTimeParser.parse(attribute(attributeDict, localName: "begin"))
            let end = TTMLTimeParser.parse(attribute(attributeDict, localName: "end"))

            if role == "x-bg" {
                // Flush any pending main-line syllables before background span
                flushMainWord(separator: "")
                inBackgroundSpan = true
                bgBegin = begin
                bgEnd = end
                bgPlainText = ""
                bgWords = []
                bgCurrentSyllables = []
                bgPendingSeparator = ""
                bgHasSeenTimedSpan = false
                spanStack.append(.background)
            } else if let b = begin, let e = end {
                inTimedSpan = true
                spanBegin = b
                spanEnd = e
                spanText = ""
                spanStack.append(.timed)
            } else {
                spanStack.append(.other)
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }

        if inTimedSpan {
            spanText += string
            return
        }

        if inBackgroundSpan {
            if bgHasSeenTimedSpan {
                if string.contains(where: { $0.isWhitespace }) {
                    bgPendingSeparator = " "
                }
            } else {
                bgPlainText += string
            }
            return
        }

        // Direct text inside <p>
        if pHasSeenTimedSpan {
            if string.contains(where: { $0.isWhitespace }) {
                pPendingSeparator = " "
            }
        } else {
            pPlainText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)

        switch name {
        case "div":
            currentSongPart = nil

        case "span":
            guard inParagraph, let kind = spanStack.popLast() else { return }
            switch kind {
            case .timed:
                finishTimedSpan()
            case .background:
                finishBackgroundSpan()
            case .other:
                break
            }

        case "p":
            finishParagraph()

        default:
            break
        }
    }

    private func finishTimedSpan() {
        defer {
            inTimedSpan = false
            spanBegin = nil
            spanEnd = nil
            spanText = ""
        }
        guard let b = spanBegin, let e = spanEnd else { return }

        let raw = spanText
        let hasLeadingSpace = raw.first?.isWhitespace == true
        let hasTrailingSpace = raw.last?.isWhitespace == true
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // Whitespace-only timed span still acts as separator
            if inBackgroundSpan {
                if bgHasSeenTimedSpan { bgPendingSeparator = " " }
            } else {
                if pHasSeenTimedSpan { pPendingSeparator = " " }
            }
            return
        }

        let syllable = LyricSyllable(text: trimmed, begin: b, end: e)

        if inBackgroundSpan {
            if (hasLeadingSpace || !bgPendingSeparator.isEmpty) && !bgCurrentSyllables.isEmpty {
                flushBackgroundWord(separator: " ")
            }
            bgPendingSeparator = ""
            bgHasSeenTimedSpan = true
            bgCurrentSyllables.append(syllable)
            if hasTrailingSpace {
                flushBackgroundWord(separator: " ")
            }
        } else {
            if (hasLeadingSpace || !pPendingSeparator.isEmpty) && !pCurrentSyllables.isEmpty {
                flushMainWord(separator: " ")
            }
            pPendingSeparator = ""
            pHasSeenTimedSpan = true
            pCurrentSyllables.append(syllable)
            if hasTrailingSpace {
                flushMainWord(separator: " ")
            }
        }
    }

    private func flushMainWord(separator: String) {
        guard !pCurrentSyllables.isEmpty else { return }
        pWords.append(LyricWord(syllables: pCurrentSyllables, trailingSeparator: separator))
        pCurrentSyllables = []
    }

    private func flushBackgroundWord(separator: String) {
        guard !bgCurrentSyllables.isEmpty else { return }
        bgWords.append(LyricWord(syllables: bgCurrentSyllables, trailingSeparator: separator))
        bgCurrentSyllables = []
    }

    private func finishBackgroundSpan() {
        flushBackgroundWord(separator: "")
        inBackgroundSpan = false

        // Normalize trailing separator on last word
        if let last = bgWords.last, !last.trailingSeparator.isEmpty {
            bgWords[bgWords.count - 1] = LyricWord(syllables: last.syllables, trailingSeparator: "")
        }

        let text: String
        if !bgWords.isEmpty {
            text = bgWords.map { $0.text + $0.trailingSeparator }.joined()
        } else {
            text = collapseWhitespace(bgPlainText)
        }

        guard !text.isEmpty else { return }

        let begin = bgBegin ?? bgWords.first?.begin ?? pBegin ?? 0
        let end = bgEnd ?? bgWords.last?.end ?? pEnd ?? begin
        let segment = LyricBackgroundSegment(
            text: text,
            words: timing == .word ? bgWords : [],
            begin: begin,
            end: end
        )
        pBackgroundVocals.append(segment)
    }

    private func finishParagraph() {
        flushMainWord(separator: "")
        inParagraph = false

        // Ensure last word has no trailing separator
        if let last = pWords.last, !last.trailingSeparator.isEmpty {
            pWords[pWords.count - 1] = LyricWord(syllables: last.syllables, trailingSeparator: "")
        }

        let lineText: String
        let finalWords: [LyricWord]

        if timing == .word && !pWords.isEmpty {
            lineText = pWords.map { $0.text + $0.trailingSeparator }.joined()
            finalWords = pWords
        } else if !pWords.isEmpty {
            // Line-timed file that happened to contain spans: never invent word timing
            lineText = pWords.map { $0.text + $0.trailingSeparator }.joined()
            finalWords = []
        } else {
            lineText = collapseWhitespace(pPlainText)
            finalWords = []
        }

        guard !lineText.isEmpty || !pBackgroundVocals.isEmpty else { return }

        let begin = pBegin ?? finalWords.first?.begin ?? pBackgroundVocals.first?.begin ?? 0
        let end = pEnd ?? finalWords.last?.end ?? pBackgroundVocals.last?.end ?? begin

        let line = LyricLine(
            begin: begin,
            end: end,
            text: lineText,
            words: finalWords,
            backgroundVocals: pBackgroundVocals,
            agentID: pAgent,
            key: pKey,
            songPart: currentSongPart,
            language: pLanguage
        )
        lines.append(line)
    }

    private func collapseWhitespace(_ input: String) -> String {
        input
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
