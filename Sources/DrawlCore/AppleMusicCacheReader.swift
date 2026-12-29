import Foundation
import SQLite3

public enum AppleCacheLookupResult: Sendable, Equatable {
    case found(LyricsDocument)
    case hasNoLyrics
    case notFound
    case unreadable(String)
}

public struct AppleMusicCacheReader: Sendable {
    public let dbURL: URL
    public let fsCachedDataURL: URL

    public init(
        dbURL: URL = AppleMusicCacheReader.defaultDBURL,
        fsCachedDataURL: URL = AppleMusicCacheReader.defaultFSCachedDataURL
    ) {
        self.dbURL = dbURL
        self.fsCachedDataURL = fsCachedDataURL
    }

    public static var defaultDBURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.apple.Music/Cache.db")
    }

    public static var defaultFSCachedDataURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.apple.Music/fsCachedData")
    }

    private struct ParsedCacheRow {
        let metadata: CandidateTrackMetadata
        let hasLyrics: Bool?
        let artwork: ArtworkColors?
        let ttml: String?
    }

    /// Reads Music.app's live SQLite URL cache strictly READ-ONLY with a short-lived connection.
    public func lookup(track: TrackInfo) -> AppleCacheLookupResult {
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return .unreadable("Music's cache was not found.")
        }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = sqlite3_open_v2(dbURL.path, &db, flags, nil)
        guard openRC == SQLITE_OK, let handle = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite \(openRC)"
            if let db { sqlite3_close(db) }
            return .unreadable("Music's cache did not open: " + msg)
        }
        defer { sqlite3_close(handle) }

        sqlite3_busy_timeout(handle, 1000)

        let sql = """
        select r.entry_ID, r.time_stamp, d.isDataOnFS, d.receiver_data
        from cfurl_cache_response r
        join cfurl_cache_receiver_data d using(entry_ID)
        where r.request_key like '%syllable-lyrics%'
        order by r.time_stamp desc
        """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let statement = stmt else {
            let msg = String(cString: sqlite3_errmsg(handle))
            return .unreadable("Music's cache did not answer: " + msg)
        }
        defer { sqlite3_finalize(statement) }

        var parsedRows: [ParsedCacheRow] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            let isDataOnFS = sqlite3_column_int(statement, 2) != 0
            guard let rawPtr = sqlite3_column_blob(statement, 3) else { continue }
            let rawLen = Int(sqlite3_column_bytes(statement, 3))
            guard rawLen > 0 else { continue }
            let rawData = Data(bytes: rawPtr, count: rawLen)

            let bodyData: Data
            if isDataOnFS {
                guard let fileName = extractFSFileName(from: rawData) else { continue }
                let fileURL = fsCachedDataURL.appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: fileURL.path),
                      let fileData = try? Data(contentsOf: fileURL) else {
                    // Evicted or missing cache file: skip cleanly
                    continue
                }
                bodyData = fileData
            } else {
                bodyData = rawData
            }

            if let row = parseBodyJSON(bodyData) {
                parsedRows.append(row)
            }
        }

        let candidates = parsedRows.map(\.metadata)
        guard let bestIdx = TrackMatcher.bestMatchIndex(for: track, in: candidates) else {
            return .notFound
        }

        let matched = parsedRows[bestIdx]
        if matched.hasLyrics == false {
            return .hasNoLyrics
        }

        guard let ttml = matched.ttml, !ttml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .notFound
        }

        guard let doc = TTMLParser.parse(ttml, artwork: matched.artwork) else {
            return .notFound
        }

        return .found(doc)
    }

    /// Reads all valid lyrics documents from Music's cache strictly READ-ONLY (for `--audit`).
    /// Deduplicates by entry_ID and skips evicted/missing FS files.
    public func readAllCachedDocuments() -> Result<[LyricsDocument], Error> {
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return .failure(NSError(domain: "DrawlCore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cache.db not found"]))
        }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRC = sqlite3_open_v2(dbURL.path, &db, flags, nil)
        guard openRC == SQLITE_OK, let handle = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite \(openRC)"
            if let db { sqlite3_close(db) }
            return .failure(NSError(domain: "DrawlCore", code: Int(openRC), userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 1000)

        let sql = """
        select r.entry_ID, r.time_stamp, d.isDataOnFS, d.receiver_data
        from cfurl_cache_response r
        join cfurl_cache_receiver_data d using(entry_ID)
        where r.request_key like '%syllable-lyrics%'
        order by r.time_stamp desc
        """

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard prepRC == SQLITE_OK, let statement = stmt else {
            let msg = String(cString: sqlite3_errmsg(handle))
            return .failure(NSError(domain: "DrawlCore", code: Int(prepRC), userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        defer { sqlite3_finalize(statement) }

        var docs: [LyricsDocument] = []
        var seenTrackKeys = Set<String>()

        while sqlite3_step(statement) == SQLITE_ROW {
            let isDataOnFS = sqlite3_column_int(statement, 2) != 0
            guard let rawPtr = sqlite3_column_blob(statement, 3) else { continue }
            let rawLen = Int(sqlite3_column_bytes(statement, 3))
            guard rawLen > 0 else { continue }
            let rawData = Data(bytes: rawPtr, count: rawLen)

            let bodyData: Data
            if isDataOnFS {
                guard let fileName = extractFSFileName(from: rawData) else { continue }
                let fileURL = fsCachedDataURL.appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: fileURL.path),
                      let fileData = try? Data(contentsOf: fileURL) else {
                    continue
                }
                bodyData = fileData
            } else {
                bodyData = rawData
            }

            guard let row = parseBodyJSON(bodyData) else { continue }
            let dedupKey = "\(TrackMatcher.normalize(row.metadata.title))|\(TrackMatcher.normalize(row.metadata.artist))|\(Int(row.metadata.durationSeconds.rounded()))"
            guard seenTrackKeys.insert(dedupKey).inserted else { continue }

            guard row.hasLyrics != false,
                  let ttml = row.ttml,
                  !ttml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let doc = TTMLParser.parse(ttml, artwork: row.artwork) else {
                continue
            }
            docs.append(doc)
        }

        return .success(docs)
    }

    private func extractFSFileName(from data: Data) -> String? {
        // Trim any trailing NUL bytes or whitespace from CFURLCache filename blobs
        var trimmed = data
        while let last = trimmed.last, last == 0 {
            trimmed.removeLast()
        }
        guard let str = String(data: trimmed, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    private func parseBodyJSON(_ data: Data) -> ParsedCacheRow? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataArray = json["data"] as? [[String: Any]],
              let first = dataArray.first,
              let attrs = first["attributes"] as? [String: Any] else {
            return nil
        }

        guard let name = attrs["name"] as? String else { return nil }
        let artistName = attrs["artistName"] as? String ?? ""
        let albumName = attrs["albumName"] as? String ?? ""

        let durationMillis: Double
        if let d = attrs["durationInMillis"] as? Double {
            durationMillis = d
        } else if let i = attrs["durationInMillis"] as? Int {
            durationMillis = Double(i)
        } else {
            durationMillis = 0
        }

        let hasLyrics = attrs["hasLyrics"] as? Bool

        var artwork: ArtworkColors?
        if let artDict = attrs["artwork"] as? [String: Any] {
            let bg = artDict["bgColor"] as? String
            let textColors = [
                artDict["textColor1"] as? String,
                artDict["textColor2"] as? String,
                artDict["textColor3"] as? String,
                artDict["textColor4"] as? String
            ].compactMap { $0 }
            if bg != nil || !textColors.isEmpty {
                artwork = ArtworkColors(bgColorHex: bg, textColorsHex: textColors)
            }
        }

        var ttml: String?
        if let relationships = first["relationships"] as? [String: Any],
           let syllableLyrics = relationships["syllable-lyrics"] as? [String: Any],
           let lyricData = syllableLyrics["data"] as? [[String: Any]],
           let firstLyric = lyricData.first,
           let lyricAttrs = firstLyric["attributes"] as? [String: Any] {
            ttml = (lyricAttrs["ttmlLocalizations"] as? String) ?? (lyricAttrs["ttml"] as? String)
        }

        let metadata = CandidateTrackMetadata(
            title: name,
            artist: artistName,
            album: albumName,
            durationSeconds: durationMillis / 1000.0
        )

        return ParsedCacheRow(
            metadata: metadata,
            hasLyrics: hasLyrics,
            artwork: artwork,
            ttml: ttml
        )
    }
}
