import XCTest
import SQLite3
@testable import DrawlCore

final class DrawlCoreTests: XCTestCase {

    // MARK: - Time Parsing

    func testAllThreeTTMLTimeFormats() {
        XCTAssertEqual(TTMLTimeParser.parse("22.038") ?? -1, 22.038, accuracy: 0.0001)
        XCTAssertEqual(TTMLTimeParser.parse("1:04.383") ?? -1, 64.383, accuracy: 0.0001)
        XCTAssertEqual(TTMLTimeParser.parse("1:02:03.456") ?? -1, 3723.456, accuracy: 0.0001)
        XCTAssertEqual(TTMLTimeParser.parse("0:05.000") ?? -1, 5.0, accuracy: 0.0001)
        XCTAssertNil(TTMLTimeParser.parse(""))
        XCTAssertNil(TTMLTimeParser.parse(nil))
    }

    // MARK: - TTML Parsing

    func testSyllablesJoinedIntoOneWordAndWhitespaceSeparator() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word">
          <head><metadata><ttm:agent type="person" xml:id="v1"/></metadata></head>
          <body>
            <div itunes:songPart="Verse">
              <p begin="10.000" end="13.000" ttm:agent="v1" itunes:key="L1"><span begin="10.000" end="10.400">mo</span><span begin="10.400" end="10.900">rning</span> <span begin="11.000" end="11.500">car</span><span begin="11.500" end="12.000">ou</span><span begin="12.000" end="12.400">sel</span> <span begin="12.500" end="13.000">turns</span></p>
            </div>
          </body>
        </tt>
        """

        let doc = try XCTUnwrap(TTMLParser.parse(ttml))
        XCTAssertEqual(doc.timing, .word)
        XCTAssertEqual(doc.source, .appleWord)
        XCTAssertEqual(doc.lines.count, 1)

        let line = doc.lines[0]
        XCTAssertEqual(line.text, "morning carousel turns")
        XCTAssertEqual(line.words.count, 3)

        XCTAssertEqual(line.words[0].text, "morning")
        XCTAssertEqual(line.words[0].syllables.count, 2)
        XCTAssertEqual(line.words[0].trailingSeparator, " ")

        XCTAssertEqual(line.words[1].text, "carousel")
        XCTAssertEqual(line.words[1].syllables.count, 3)
        XCTAssertEqual(line.words[1].trailingSeparator, " ")

        XCTAssertEqual(line.words[2].text, "turns")
        XCTAssertEqual(line.words[2].syllables.count, 1)
        XCTAssertEqual(line.words[2].trailingSeparator, "")

        // Check fill progress across syllables of "morning" (2 of 7 characters, then 5)
        XCTAssertEqual(line.words[0].fillProgress(at: 10.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(line.words[0].fillProgress(at: 10.4), 2.0 / 7.0, accuracy: 0.01)
        XCTAssertEqual(line.words[0].fillProgress(at: 10.9), 1.0, accuracy: 0.001)
    }

    func testBackgroundVocalsXBG() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word">
          <head><metadata><ttm:agent type="person" xml:id="v1"/></metadata></head>
          <body>
            <div itunes:songPart="Chorus">
              <p begin="22.038" end="26.000" ttm:agent="v1" itunes:key="L2"><span begin="22.038" end="23.000">Distant</span> <span begin="23.100" end="24.200">hills</span> <span ttm:role="x-bg"><span begin="24.300" end="24.900">(quiet</span> <span begin="25.000" end="25.800">night)</span></span></p>
            </div>
          </body>
        </tt>
        """

        let doc = try XCTUnwrap(TTMLParser.parse(ttml))
        let line = try XCTUnwrap(doc.lines.first)
        XCTAssertEqual(line.text, "Distant hills")
        XCTAssertEqual(line.backgroundVocals.count, 1)

        let bg = line.backgroundVocals[0]
        XCTAssertEqual(bg.text, "(quiet night)")
        XCTAssertEqual(bg.begin, 24.300, accuracy: 0.001)
        XCTAssertEqual(bg.end, 25.800, accuracy: 0.001)
        XCTAssertEqual(bg.words.count, 2)

        // Active only while sung
        XCTAssertTrue(doc.activeState(at: 23.5).activeBackgroundVocals.isEmpty)
        XCTAssertEqual(doc.activeState(at: 24.8).activeBackgroundVocals.count, 1)
        XCTAssertTrue(doc.activeState(at: 25.9).activeBackgroundVocals.isEmpty)
    }

    func testTwoPersonAgentsAlignment() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Line">
          <head>
            <metadata>
              <ttm:agent type="person" xml:id="v1"/>
              <ttm:agent type="person" xml:id="v2"/>
            </metadata>
          </head>
          <body>
            <div itunes:songPart="Verse">
              <p begin="1:04.383" end="1:08.000" ttm:agent="v1">The first voice starts</p>
              <p begin="1:08.200" end="1:12.000" ttm:agent="v2">The second voice answers</p>
            </div>
          </body>
        </tt>
        """

        let doc = try XCTUnwrap(TTMLParser.parse(ttml))
        XCTAssertEqual(doc.timing, .line)
        XCTAssertEqual(doc.source, .appleLine)
        XCTAssertTrue(doc.hasTwoOrMorePersonAgents)
        XCTAssertEqual(doc.lines.count, 2)
        XCTAssertEqual(doc.lines[0].begin, 64.383, accuracy: 0.001)
        XCTAssertTrue(doc.lines[0].words.isEmpty) // never invent word timing for Line-timed
        XCTAssertEqual(doc.alignment(for: doc.lines[0]), .left)
        XCTAssertEqual(doc.alignment(for: doc.lines[1]), .right)
    }

    func testNoneTimingShowsNothing() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None">
          <body><div><p>A line without a time</p></div></body>
        </tt>
        """

        let doc = try XCTUnwrap(TTMLParser.parse(ttml))
        XCTAssertEqual(doc.timing, .none)
        XCTAssertEqual(doc.source, .appleNone)
        XCTAssertEqual(doc.source.displayName, "The lyrics of this song have no times")
        XCTAssertTrue(doc.lines.isEmpty)
        XCTAssertFalse(doc.activeState(at: 5.0).isVisible)
    }

    func testLongInstrumentalGapFadesOutAndReturnsOneSecondBefore() {
        let doc = LyricsDocument(
            timing: .line,
            source: .appleLine,
            lines: [
                LyricLine(begin: 2.0, end: 5.0, text: "First line"),
                LyricLine(begin: 15.0, end: 18.0, text: "Line after the break")
            ]
        )

        // Gap is 10s (> 5s): at 7.0s hidden, at 13.5s hidden, at 14.2s visible (within 1s of 15.0)
        XCTAssertTrue(doc.activeState(at: 3.0).isVisible)
        XCTAssertFalse(doc.activeState(at: 7.0).isVisible)
        XCTAssertTrue(doc.activeState(at: 7.0).isInInstrumentalGap)
        XCTAssertFalse(doc.activeState(at: 13.5).isVisible)
        XCTAssertTrue(doc.activeState(at: 14.2).isVisible)
        XCTAssertEqual(doc.activeState(at: 14.2).currentIndex, 1)
    }

    // MARK: - Track Matching

    func testSameTitleDifferentDurationRejected() {
        let target = TrackInfo(title: "North Road", artist: "Marlow", durationSeconds: 200.0)
        let wrongDur = CandidateTrackMetadata(title: "North Road", artist: "Marlow", durationSeconds: 205.0)
        XCTAssertNil(TrackMatcher.score(target: target, candidate: wrongDur))

        let closeDur = CandidateTrackMetadata(title: "North Road", artist: "Marlow", durationSeconds: 201.4)
        XCTAssertNotNil(TrackMatcher.score(target: target, candidate: closeDur))
    }

    func testRemasteredAndFeatSuffixTolerance() {
        let target = TrackInfo(title: "Night Lantern (Remastered)", artist: "Blue Group", durationSeconds: 180.0)
        let cand = CandidateTrackMetadata(title: "Night Lantern", artist: "Blue Group", durationSeconds: 180.8)
        XCTAssertNotNil(TrackMatcher.score(target: target, candidate: cand))

        let targetFeat = TrackInfo(title: "Voice of the Wind (feat. Arlo)", artist: "Wren", durationSeconds: 210.0)
        let candNoFeat = CandidateTrackMetadata(title: "Voice of the Wind", artist: "Wren", durationSeconds: 209.2)
        XCTAssertNotNil(TrackMatcher.score(target: targetFeat, candidate: candNoFeat))
    }

    // MARK: - SQLite Cache Reader

    func testCacheReaderHandlesMissingFSFileAndOldTimestampRow() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("drawl-cache-test-\(UUID().uuidString)")
        let fsDir = tempDir.appendingPathComponent("fsCachedData")
        try FileManager.default.createDirectory(at: fsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("Cache.db")
        try createTestCacheDB(at: dbURL, fsDir: fsDir)

        let reader = AppleMusicCacheReader(dbURL: dbURL, fsCachedDataURL: fsDir)

        // Target is the OLD timestamp song (entry 1), while entry 2 is a newer song and entry 3 has a missing FS file
        let oldSong = TrackInfo(title: "Old Melody (Remastered)", artist: "Test Artist", durationSeconds: 195.0)
        let result = reader.lookup(track: oldSong)

        switch result {
        case .found(let doc):
            XCTAssertEqual(doc.timing, .word)
            XCTAssertEqual(doc.lines.count, 1)
            XCTAssertEqual(doc.lines[0].text, "made up line")
            XCTAssertEqual(doc.artwork?.bgColorHex, "102030")
        default:
            XCTFail("Expected .found for old timestamp row, got \(result)")
        }

        // Song whose FS file was evicted must return .notFound (not crash or error)
        let evictedSong = TrackInfo(title: "Deleted File", artist: "Unknown", durationSeconds: 150.0)
        XCTAssertEqual(reader.lookup(track: evictedSong), .notFound)

        // Song with hasLyrics = false must return .hasNoLyrics
        let noLyricsSong = TrackInfo(title: "Instrumental Piece", artist: "Orchestra", durationSeconds: 240.0)
        XCTAssertEqual(reader.lookup(track: noLyricsSong), .hasNoLyrics)
    }

    private func createTestCacheDB(at dbURL: URL, fsDir: URL) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE cfurl_cache_response (
            entry_ID INTEGER PRIMARY KEY,
            time_stamp REAL,
            request_key TEXT
        );
        CREATE TABLE cfurl_cache_receiver_data (
            entry_ID INTEGER PRIMARY KEY,
            isDataOnFS INTEGER,
            receiver_data BLOB
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        // Entry 1 (OLD timestamp, on FS, valid)
        let oldTTML = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word"><body><div><p begin="1.0" end="4.0"><span begin="1.0" end="2.0">made</span> <span begin="2.1" end="3.0">up</span> <span begin="3.1" end="4.0">line</span></p></div></body></tt>
        """
        let oldJSON: [String: Any] = [
            "data": [[
                "attributes": [
                    "name": "Old Melody",
                    "artistName": "Test Artist",
                    "albumName": "Test Album",
                    "durationInMillis": 195400,
                    "hasLyrics": true,
                    "artwork": [
                        "bgColor": "102030",
                        "textColor1": "E0F0FF"
                    ]
                ],
                "relationships": [
                    "syllable-lyrics": [
                        "data": [[
                            "attributes": [
                                "ttmlLocalizations": oldTTML
                            ]
                        ]]
                    ]
                ]
            ]]
        ]
        let oldData = try JSONSerialization.data(withJSONObject: oldJSON)
        let fsFileName = "entry1_body.bin"
        try oldData.write(to: fsDir.appendingPathComponent(fsFileName))

        insertRow(db: db, id: 1, timestamp: 1000.0, key: "https://amp-api.music.apple.com/v1/catalog/us/songs/1?include=syllable-lyrics", isOnFS: 1, data: Data((fsFileName + "\0").utf8))

        // Entry 2 (NEW timestamp, inline, different song)
        let newJSON: [String: Any] = [
            "data": [[
                "attributes": [
                    "name": "New Song",
                    "artistName": "Another Artist",
                    "durationInMillis": 210000,
                    "hasLyrics": true
                ]
            ]]
        ]
        let newData = try JSONSerialization.data(withJSONObject: newJSON)
        insertRow(db: db, id: 2, timestamp: 9000.0, key: "https://amp-api.music.apple.com/v1/catalog/us/songs/2?include=syllable-lyrics", isOnFS: 0, data: newData)

        // Entry 3 (NEWEST timestamp, isDataOnFS = 1, missing/evicted file)
        insertRow(db: db, id: 3, timestamp: 9999.0, key: "https://amp-api.music.apple.com/v1/catalog/us/songs/3?include=syllable-lyrics", isOnFS: 1, data: Data("missing_evicted_file".utf8))

        // Entry 4 (hasLyrics = false)
        let noLyricsJSON: [String: Any] = [
            "data": [[
                "attributes": [
                    "name": "Instrumental Piece",
                    "artistName": "Orchestra",
                    "durationInMillis": 240000,
                    "hasLyrics": false
                ]
            ]]
        ]
        let noLyricsData = try JSONSerialization.data(withJSONObject: noLyricsJSON)
        insertRow(db: db, id: 4, timestamp: 5000.0, key: "https://amp-api.music.apple.com/v1/catalog/us/songs/4?include=syllable-lyrics", isOnFS: 0, data: noLyricsData)
    }

    private func insertRow(db: OpaquePointer?, id: Int, timestamp: Double, key: String, isOnFS: Int, data: Data) {
        var stmt1: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_response VALUES (?, ?, ?)", -1, &stmt1, nil)
        sqlite3_bind_int(stmt1, 1, Int32(id))
        sqlite3_bind_double(stmt1, 2, timestamp)
        sqlite3_bind_text(stmt1, 3, (key as NSString).utf8String, -1, nil)
        sqlite3_step(stmt1)
        sqlite3_finalize(stmt1)

        var stmt2: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_receiver_data VALUES (?, ?, ?)", -1, &stmt2, nil)
        sqlite3_bind_int(stmt2, 1, Int32(id))
        sqlite3_bind_int(stmt2, 2, Int32(isOnFS))
        _ = data.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt2, 3, ptr.baseAddress, Int32(data.count), nil)
        }
        sqlite3_step(stmt2)
        sqlite3_finalize(stmt2)
    }

    // MARK: - PlaybackClock: Seek, Pause, Smooth Drift, Learned Offset

    func testClockSeekAndPause() {
        let store = InMemoryLearnedOffsetStore()
        let clock = PlaybackClock(offsetStore: store)

        clock.applyPositionSample(10.0, receivedAt: 100.0)
        clock.resume(at: 100.0)
        clock.applyPositionSample(10.0, receivedAt: 100.0)

        // Advance 2.5s
        XCTAssertEqual(clock.currentPosition(at: 102.5), 12.5, accuracy: 0.001)

        // Small drift (< 0.15s) does NOT jump immediately
        clock.applyPositionSample(12.60, receivedAt: 102.5)
        XCTAssertEqual(clock.currentPosition(at: 102.5), 12.5, accuracy: 0.01)
        // After smoothCorrectionDuration (0.45s), it converges to 12.60 + 0.45 = 13.05
        XCTAssertEqual(clock.currentPosition(at: 103.0), 13.10, accuracy: 0.01)

        // Large drift (seek to 50.0s) jumps immediately
        clock.applyPositionSample(50.0, receivedAt: 103.0)
        XCTAssertEqual(clock.currentPosition(at: 103.0), 50.0, accuracy: 0.001)

        // Pause freezes position
        clock.pause(at: 105.0)
        XCTAssertEqual(clock.currentPosition(at: 105.0), 52.0, accuracy: 0.001)
        XCTAssertEqual(clock.currentPosition(at: 120.0), 52.0, accuracy: 0.001)

        // Resume continues from frozen position
        clock.resume(at: 120.0)
        XCTAssertEqual(clock.currentPosition(at: 123.0), 55.0, accuracy: 0.001)
    }

    func testClockLearnedStartOffsetFromNotification() {
        let store = InMemoryLearnedOffsetStore()
        let clock = PlaybackClock(offsetStore: store)
        XCTAssertEqual(clock.learnedStartOffset, 0.0, accuracy: 0.001)

        // Subsequent track notification arrives at t = 200.0; first sample arrives 15s later at t = 215.0 with pos = 17.8s (delay = 2.8s)
        clock.startFromTrackChangeNotification(isPlaying: true, isSubsequentTrack: true, at: 200.0)
        XCTAssertEqual(clock.currentPosition(at: 200.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(clock.currentPosition(at: 205.0), 5.0, accuracy: 0.001)

        clock.applyPositionSample(17.8, receivedAt: 215.0)
        XCTAssertEqual(clock.learnedStartOffset, 2.8, accuracy: 0.01)

        // Next subsequent track starts immediately at 2.8s!
        clock.startFromTrackChangeNotification(isPlaying: true, isSubsequentTrack: true, at: 300.0)
        XCTAssertEqual(clock.currentPosition(at: 300.0), 2.8, accuracy: 0.01)

        // First track (not subsequent) starts at 0.0s
        clock.startFromTrackChangeNotification(isPlaying: true, isSubsequentTrack: false, at: 400.0)
        XCTAssertEqual(clock.currentPosition(at: 400.0), 0.0, accuracy: 0.01)
    }

    // MARK: - LRC Parser

    func testLRCParser() throws {
        let lrc = """
        [00:05.00] First test line
        [00:09.50] Second test line
        [00:13.00]
        [00:22.00] Line after the break
        """
        let doc = try XCTUnwrap(LRCParser.parse(lrc, trackDuration: 60.0))
        XCTAssertEqual(doc.timing, .line)
        XCTAssertEqual(doc.source, .lrclib)
        XCTAssertEqual(doc.lines.count, 3)
        XCTAssertEqual(doc.lines[0].begin, 5.0, accuracy: 0.01)
        XCTAssertEqual(doc.lines[0].end, 9.5, accuracy: 0.01)
        XCTAssertEqual(doc.lines[1].end, 13.0, accuracy: 0.01)
        // Gap 13 -> 22 is 9s (> 5s)
        XCTAssertFalse(doc.activeState(at: 16.0).isVisible)
        XCTAssertTrue(doc.activeState(at: 21.5).isVisible)
    }

    // MARK: - LRU Cache & Color Palette

    func testLRUCacheEviction() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("drawl-lru-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = LRULyricsCache(directoryURL: tempDir, maxEntries: 2)
        let doc = LyricsDocument(timing: .line, source: .lrclib, lines: [LyricLine(begin: 0, end: 2, text: "Test")])

        let t1 = TrackInfo(title: "One", artist: "A", durationSeconds: 100)
        let t2 = TrackInfo(title: "Two", artist: "A", durationSeconds: 100)
        let t3 = TrackInfo(title: "Three", artist: "A", durationSeconds: 100)

        cache.put(doc, for: t1)
        Thread.sleep(forTimeInterval: 0.02)
        cache.put(doc, for: t2)
        Thread.sleep(forTimeInterval: 0.02)
        // Touch t1 so t2 becomes LRU
        _ = cache.get(for: t1)
        Thread.sleep(forTimeInterval: 0.02)
        cache.put(doc, for: t3)

        XCTAssertEqual(cache.entryCount(), 2)
        XCTAssertNotNil(cache.get(for: t1))
        XCTAssertNil(cache.get(for: t2))
        XCTAssertNotNil(cache.get(for: t3))
    }

    func testColorPaletteMeetsMinimumContrastAgainstBlack() {
        let darkArt = ArtworkColors(bgColorHex: "111827", textColorsHex: ["334455", "223366", "D9381E"])
        let palette = OverlayColorPalette.from(artwork: darkArt)
        XCTAssertGreaterThanOrEqual(palette.textColor.contrastAgainstBlack, 7.0)
        XCTAssertGreaterThanOrEqual(palette.heroColor.contrastAgainstBlack, 4.5)
        XCTAssertLessThan(palette.haloColor.relativeLuminance, 0.05)

        let fallback = OverlayColorPalette.from(artwork: nil)
        XCTAssertGreaterThanOrEqual(fallback.textColor.contrastAgainstBlack, 15.0)
        XCTAssertEqual(fallback.heroColor, fallback.textColor)
    }

    // MARK: - Choreography

    private let canvas = CGSize(width: 1728, height: 1117)

    private func words(_ list: [(String, Double, Double)], part: String = "Verse") -> LyricLine {
        LyricLine(
            begin: list.first!.1, end: list.last!.2, text: list.map(\.0).joined(separator: " "),
            words: list.enumerated().map { i, w in
                LyricWord(
                    syllables: [LyricSyllable(text: w.0, begin: w.1, end: w.2)],
                    trailingSeparator: i == list.count - 1 ? "" : " "
                )
            },
            key: "K\(list.first!.1)", songPart: part, language: "en"
        )
    }

    private func score(_ lines: [LyricLine], _ settings: OverlaySettings = OverlaySettings()) -> Score {
        Choreography.score(
            for: LyricsDocument(timing: .word, source: .appleWord, lines: lines, language: "en"),
            settings: settings, canvas: canvas
        )
    }

    private let held: [(String, Double, Double)] = [
        ("you", 1.0, 1.2), ("are", 1.3, 1.7), ("somewhere", 1.8, 3.6), ("close", 3.8, 4.1)
    ]

    func testSceneDependsOnlyOnTime() {
        let s = score([words(held)])
        let settings = OverlaySettings()
        let first = Choreography.scene(at: 2.4, score: s, settings: settings)
        _ = Choreography.scene(at: 4.0, score: s, settings: settings)
        XCTAssertEqual(first, Choreography.scene(at: 2.4, score: s, settings: settings))
        XCTAssertFalse(first.elements.isEmpty)
    }

    func testWordsNeverCollideAndLaterRowsAreLower() {
        let pool = ["morning", "wind", "along", "harbour", "every", "lights", "a", "day", "begins", "jumpy"]
        for preset in OverlaySizePreset.allCases {
            for count in 1...20 {
                let list = (0..<count).map { i -> (String, Double, Double) in
                    let begin = 1 + Double(i) * 0.4
                    return (pool[i % pool.count], begin, begin + (i % 7 == 4 ? 0.39 : 0.2))
                }
                let s = score([words(list, part: count % 2 == 0 ? "Chorus" : "Verse")], OverlaySettings(sizePreset: preset))
                XCTAssertEqual(s.cues.flatMap(\.words).count, count)
                for cue in s.cues {
                    XCTAssertTrue(CGRect(origin: .zero, size: canvas).contains(cue.block))
                    for (i, a) in cue.words.enumerated() {
                        for b in cue.words[(i + 1)...] {
                            XCTAssertFalse(a.frame.insetBy(dx: 1, dy: 1).intersects(b.frame.insetBy(dx: 1, dy: 1)))
                            if b.row != a.row { XCTAssertGreaterThan(b.frame.midY, a.frame.midY) }
                        }
                    }
                }
            }
        }
    }

    func testHeldWordIsTheHeroAndOpensUpWhileItIsHeld() throws {
        let s = score([words(held)])
        let cue = try XCTUnwrap(s.cues.first)
        XCTAssertEqual(cue.words.map(\.isHero), [false, false, true])
        func width(_ t: Double) -> Double {
            Choreography.scene(at: t, score: s, settings: OverlaySettings(showNextLine: false)).elements.first { $0.role == .hero }.map { Double($0.frame.width) } ?? 0
        }
        XCTAssertGreaterThan(width(2.2), width(1.85) * 1.05)
        XCTAssertGreaterThan(width(3.5), width(2.2) * 1.05)
    }

    func testWordLandsWhenItIsSung() throws {
        let s = score([words(held)])
        let settings = OverlaySettings(opacity: 1)
        let landed = try XCTUnwrap(Choreography.scene(at: 1.8, score: s, settings: settings).elements.first { $0.role == .hero })
        XCTAssertEqual(landed.opacity, 1, accuracy: 0.01)
        XCTAssertEqual(landed.smear, 0, accuracy: 0.01)
        XCTAssertTrue(Choreography.scene(at: 0.9, score: s, settings: settings).elements.allSatisfy { $0.role != .word && $0.role != .hero })
    }

    func testShortBreathHoldsTheWordsAndLongGapClearsThem() {
        let s = score([words([("one", 1, 1.4)]), words([("two", 2.2, 2.6)]), words([("three", 9, 9.4)])])
        let settings = OverlaySettings()
        XCTAssertFalse(Choreography.scene(at: 1.9, score: s, settings: settings).elements.isEmpty)
        XCTAssertTrue(Choreography.scene(at: 5, score: s, settings: settings).elements.isEmpty)
        XCTAssertEqual(Choreography.nextChange(after: 5, score: s) ?? 0, 9 - Choreography.lead - Choreography.countIn, accuracy: 0.001)
    }

    func testComingWordsWaitAsOutlinesAndGoWhenSung() throws {
        let s = score([words(held)])
        func waiting(_ t: Double, _ settings: OverlaySettings = OverlaySettings()) -> [String] {
            Choreography.scene(at: t, score: s, settings: settings).elements.filter { $0.role == .waiting }.map(\.shape.text)
        }
        XCTAssertEqual(waiting(0.5), ["you", "are", "somewhere", "close"])
        XCTAssertEqual(waiting(1.25), ["are", "somewhere", "close"])
        // The held word is still filling its outline, and has filled it when the singer lets go.
        XCTAssertEqual(waiting(2.4), ["somewhere", "close"])
        XCTAssertEqual(waiting(3.6), ["close"])
        XCTAssertEqual(waiting(3.9), [])
        XCTAssertEqual(waiting(1.25, OverlaySettings(showNextLine: false)), [])
    }

    func testNextWordsWaitLargeBelowAndMoveUpInTime() throws {
        let s = score([words(held)])
        XCTAssertEqual(s.cues.count, 2)
        let below = try XCTUnwrap(s.cues[1].waiting)
        XCTAssertNil(s.cues[0].waiting)
        XCTAssertGreaterThan(below.minY, s.cues[0].block.maxY)
        XCTAssertEqual(below.height, s.cues[1].block.height * Choreography.waitingScale, accuracy: 0.5)
        XCTAssertEqual((s.cues[0].block.minY + below.maxY) / 2, canvas.height / 2, accuracy: 1)
        func middle(_ t: Double) throws -> Double {
            let word = try XCTUnwrap(Choreography.scene(at: t, score: s, settings: OverlaySettings())
                .elements.last { $0.shape.text == "close" })
            return word.frame.midY + word.offset.y
        }
        XCTAssertEqual(try middle(2.5), below.midY, accuracy: 2)
        // In its place, give or take the bounce, when it is sung.
        XCTAssertEqual(try middle(3.8), s.cues[1].block.midY, accuracy: 12)
    }

    func testOutlinesFillAtOneSpeedAndAreFullWhenSung() throws {
        let s = score([words([("one", 9, 9.2), ("two", 9.5, 9.7), ("three", 10, 10.9)])])
        func level(_ text: String, _ t: Double, _ settings: OverlaySettings = OverlaySettings()) throws -> Double {
            try XCTUnwrap(Choreography.scene(at: t, score: s, settings: settings).elements
                .first { $0.role == .waiting && $0.shape.text == text }).level
        }
        for word in s.cues.flatMap(\.words) {
            let hit = word.begin - Choreography.lead
            XCTAssertEqual(try level(word.shape.text, hit - 0.01), 0.99, accuracy: 0.001)
            XCTAssertEqual(try level(word.shape.text, hit - 0.5), 0.5, accuracy: 0.001)
            XCTAssertEqual(try level(word.shape.text, hit - 1.2), 0)
        }
        XCTAssertEqual(try level("one", 8.8, OverlaySettings(showTiming: false)), 0)
        XCTAssertTrue(Choreography.scene(at: 8.5, score: s, settings: OverlaySettings()).isMoving)
    }

    func testCountsDownAfterABreakOnly() {
        let s = score([words([("one", 9, 9.4)]), words([("two", 9.8, 10.2)]), words([("three", 20, 20.4)])])
        XCTAssertEqual(s.counts.map(\.shape.text), ["3", "2", "1", "3", "2", "1"])
        XCTAssertEqual(s.counts.last!.begin, 20 - Choreography.beat, accuracy: 0.001)
        XCTAssertTrue(score([words(held)], OverlaySettings(showNextLine: false)).counts.isEmpty)
    }

    func testSettingsSavedByAnOlderVersionKeepTheirValues() throws {
        let old = #"{"mode":"edit","sizePreset":"large","opacity":0.2349,"showNextLine":true,"reduceMotion":false,"fadeOnHoverEdit":false,"fadeOnHoverCalm":true}"#
        let read = try JSONDecoder().decode(OverlaySettings.self, from: Data(old.utf8))
        XCTAssertEqual(read, OverlaySettings(sizePreset: .large, opacity: 0.2349))
        XCTAssertTrue(read.showTiming)
    }

    func testNothingIsPreviewedAcrossALongBreak() {
        let s = score([words([("one", 1, 1.4)]), words([("two", 9, 9.4)])])
        XCTAssertNil(s.cues[1].waiting)
        XCTAssertTrue(Choreography.scene(at: 5, score: s, settings: OverlaySettings()).elements.isEmpty)
        XCTAssertFalse(Choreography.scene(at: 8, score: s, settings: OverlaySettings()).elements.isEmpty)
    }

    func testWordsCutOffByTheNextVoiceGoOnAsAnEcho() {
        let s = score([
            words([("I", 1, 1.3), ("was", 1.4, 1.7), ("still", 2.5, 2.8), ("waiting", 2.9, 3.3)]),
            words([("hear", 2.2, 2.5), ("me", 2.6, 3.2)])
        ])
        XCTAssertEqual(s.echoes.map(\.shape.text), ["still waiting"])
        for cue in s.cues { for word in cue.words { XCTAssertLessThan(word.begin, cue.end) } }
    }

    func testHeldLettersSwellInsideTheirOwnOutlines() {
        let narrow = TypeShape(text: "AGAIN", size: 1, weight: 900, width: 40)
        let wide = TypeShape(text: "AGAIN", size: 1, weight: 900, width: 110)
        let seats = LyricType.outline(wide).letters.map(\.boundingBoxOfPath)
        let start = LyricType.seated(narrow, in: wide).boundingBoxOfPath
        XCTAssertGreaterThan(start.minX, seats.first!.minX)
        XCTAssertLessThan(start.maxX, seats.last!.maxX)
        XCTAssertGreaterThan(start.width, LyricType.outline(narrow).ink.width)
    }

    func testBlendedOutlineLiesBetweenItsEnds() {
        let a = LyricType.outline(TypeShape(text: "naïveté", size: 1, weight: 900, width: 40)).path
        let b = LyricType.outline(TypeShape(text: "naïveté", size: 1, weight: 900, width: 120)).path
        let mid = LyricType.blend(a, b, 0.5).boundingBoxOfPath.width
        XCTAssertEqual(mid, (a.boundingBoxOfPath.width + b.boundingBoxOfPath.width) / 2, accuracy: 3)
    }

    func testVividCoverColourWinsOverNearWhite() {
        let palette = OverlayColorPalette.from(artwork: ArtworkColors(bgColorHex: "111827", textColorsHex: ["F4F7FF", "FF3B30"]))
        XCTAssertGreaterThan(palette.heroColor.r, palette.heroColor.g + 0.4)
        let grey = OverlayColorPalette.from(artwork: ArtworkColors(bgColorHex: "202020", textColorsHex: ["F0F0F0", "B0B0B0"]))
        XCTAssertEqual(grey.heroColor, grey.textColor)
    }

    func testPanelAlphaLogicKeepsFullAlphaInGaps() {
        var state = OverlayPanelAlphaState(isVisibleEnabled: true, isPlaying: true, hasLyrics: true, isHovered: false, isRepositioning: false)
        // Playing with lyrics -> 1.0 (even when content rect is empty during a gap!)
        XCTAssertEqual(state.targetAlpha, 1.0, accuracy: 0.001)
        XCTAssertFalse(OverlayPanelAlphaState.shouldAnimate(from: 1.0, to: state.targetAlpha))

        // Hover fades only when the option is on
        state.isHovered = true
        XCTAssertEqual(state.targetAlpha, 1.0, accuracy: 0.001)
        state.fadeOnHoverEnabled = true
        XCTAssertEqual(state.targetAlpha, 0.25, accuracy: 0.001)
        XCTAssertTrue(OverlayPanelAlphaState.shouldAnimate(from: 1.0, to: state.targetAlpha))

        // Paused -> 0.0
        state.isHovered = false
        state.isPlaying = false
        XCTAssertEqual(state.targetAlpha, 0.0, accuracy: 0.001)

        // Reposition mode -> always 1.0 even while paused
        state.isRepositioning = true
        XCTAssertEqual(state.targetAlpha, 1.0, accuracy: 0.001)

        // User hides overlay -> 0.0
        state.isRepositioning = false
        state.isPlaying = true
        state.isVisibleEnabled = false
        XCTAssertEqual(state.targetAlpha, 0.0, accuracy: 0.001)
    }

    func testLaunchRetryStateLifecycle() {
        var retry = LaunchRetryState(musicRunning: true)
        XCTAssertTrue(retry.shouldStartQuery)
        XCTAssertEqual(retry.nextRetryDelaySeconds, 0.0, accuracy: 0.001)

        // First attempt times out without finding a track -> keeps retrying!
        retry.markQueryStarted()
        XCTAssertFalse(retry.shouldStartQuery)
        retry.markQueryFinished(foundTrack: false, permissionDenied: false)
        XCTAssertTrue(retry.shouldStartQuery)
        XCTAssertGreaterThan(retry.nextRetryDelaySeconds, 0.0)

        // Track arrives via notification -> stops retrying
        retry.markNotificationReceived()
        XCTAssertFalse(retry.shouldStartQuery)

        // Music quits and relaunches -> resets and queries again
        retry.markMusicTerminated()
        XCTAssertFalse(retry.shouldStartQuery)
        retry.markMusicLaunched()
        XCTAssertTrue(retry.shouldStartQuery)

        // Permission denied -> stops retrying
        retry.markQueryStarted()
        retry.markQueryFinished(foundTrack: false, permissionDenied: true)
        XCTAssertFalse(retry.shouldStartQuery)
    }

    func testTurkishUppercaseInChorusAndPreservedInVerse() {
        let chorusUpper = LyricCasing.applyCasing("ışık içi gidiş şehir", isChorus: true, language: "tr")
        XCTAssertEqual(chorusUpper, "IŞIK İÇİ GİDİŞ ŞEHİR")

        let versePreserved = LyricCasing.applyCasing("ışık içi gidiş şehir", isChorus: false, language: "tr")
        XCTAssertEqual(versePreserved, "ışık içi gidiş şehir")
    }

    func testWordsTakeAColourFromTheCover() {
        let palette = OverlayColorPalette.from(artwork: ArtworkColors(bgColorHex: "111827", textColorsHex: ["F4F7FF", "FF3B30"]))
        XCTAssertGreaterThan(palette.textColor.r, palette.textColor.b + 0.15)
    }
}
