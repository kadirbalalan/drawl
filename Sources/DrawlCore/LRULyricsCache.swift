import Foundation

public final class LRULyricsCache: @unchecked Sendable {
    public let directoryURL: URL
    public let maxEntries: Int
    private let lock = NSLock()

    public init(
        directoryURL: URL = LRULyricsCache.defaultDirectoryURL,
        maxEntries: Int = 500
    ) {
        self.directoryURL = directoryURL
        self.maxEntries = max(1, maxEntries)
    }

    public static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Drawl/lyrics")
    }

    private struct CacheEnvelope: Codable {
        let key: String
        let lastAccessedAt: Date
        let document: LyricsDocument
    }

    public func get(for track: TrackInfo) -> LyricsDocument? {
        lock.lock()
        defer { lock.unlock() }

        let url = fileURL(forKey: track.cacheKey)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: data) else {
            return nil
        }

        // Touch access timestamp for LRU tracking
        let updated = CacheEnvelope(key: envelope.key, lastAccessedAt: Date(), document: envelope.document)
        if let encoded = try? JSONEncoder().encode(updated) {
            try? encoded.write(to: url, options: .atomic)
        }
        return envelope.document
    }

    public func put(_ document: LyricsDocument, for track: TrackInfo) {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let key = track.cacheKey
        let url = fileURL(forKey: key)
        let envelope = CacheEnvelope(key: key, lastAccessedAt: Date(), document: document)
        if let encoded = try? JSONEncoder().encode(envelope) {
            try? encoded.write(to: url, options: .atomic)
        }

        evictIfNeeded()
    }

    public func entryCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.count
    }

    private func fileURL(forKey key: String) -> URL {
        directoryURL.appendingPathComponent("\(key).json")
    }

    private func evictIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let jsonURLs = urls.filter { $0.pathExtension == "json" }
        guard jsonURLs.count > maxEntries else { return }

        var entries: [(url: URL, accessed: Date)] = []
        entries.reserveCapacity(jsonURLs.count)

        for url in jsonURLs {
            if let data = try? Data(contentsOf: url),
               let env = try? JSONDecoder().decode(CacheEnvelope.self, from: data) {
                entries.append((url, env.lastAccessedAt))
            } else {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                entries.append((url, mtime))
            }
        }

        // Oldest accessed first
        entries.sort { $0.accessed < $1.accessed }
        let toRemove = entries.count - maxEntries
        for i in 0..<toRemove {
            try? fm.removeItem(at: entries[i].url)
        }
    }
}
