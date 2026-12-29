import Foundation

public struct LRCLIBClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = LRCLIBClient.defaultSession) {
        self.session = session
    }

    public static var defaultSession: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 10.0
        config.httpAdditionalHeaders = [
            "User-Agent": "Drawl/1.0"
        ]
        return URLSession(configuration: config)
    }

    private struct ResponsePayload: Decodable {
        let syncedLyrics: String?
        let duration: Double?
        let trackName: String?
        let artistName: String?
    }

    public func fetchLyrics(for track: TrackInfo) async -> LyricsDocument? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        components?.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "album_name", value: track.album),
            URLQueryItem(name: "duration", value: String(Int(track.durationSeconds.rounded())))
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("Drawl/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let payload = try JSONDecoder().decode(ResponsePayload.self, from: data)
            guard let synced = payload.syncedLyrics,
                  !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return LRCParser.parse(synced, trackDuration: track.durationSeconds)
        } catch {
            return nil
        }
    }
}
