import Foundation
import DrawlCore

struct LyricsLookupUpdate: Sendable {
    let track: TrackInfo
    let document: LyricsDocument?
    let source: LyricSource
    let cacheError: String?
}

/// Where the lyrics come from, in order:
/// 1. Own LRU cache
/// 2. Apple Music Cache.db (poll every 0.5s for 20s, independent of Apple events)
/// 3. LRCLIB fallback (skipped if Apple's record says hasLyrics = false)
/// 4. If Apple's version arrives later during polling, seamlessly upgrades to it.
final class LyricsCoordinator: @unchecked Sendable {
    private let ownCache: LRULyricsCache
    private let appleReader: AppleMusicCacheReader
    private let lrclibClient: LRCLIBClient

    private let lock = NSLock()
    private var activeTask: Task<Void, Never>?

    init(
        ownCache: LRULyricsCache = LRULyricsCache(),
        appleReader: AppleMusicCacheReader = AppleMusicCacheReader(),
        lrclibClient: LRCLIBClient = LRCLIBClient()
    ) {
        self.ownCache = ownCache
        self.appleReader = appleReader
        self.lrclibClient = lrclibClient
    }

    func cancel() {
        lock.lock()
        activeTask?.cancel()
        activeTask = nil
        lock.unlock()
    }

    func resolveLyrics(
        for track: TrackInfo,
        onUpdate: @escaping @Sendable (LyricsLookupUpdate) -> Void
    ) {
        cancel()

        let task = Task.detached(priority: .utility) { [ownCache, appleReader, lrclibClient] in
            // 1. Check own LRU cache first
            if let cached = ownCache.get(for: track) {
                onUpdate(LyricsLookupUpdate(
                    track: track,
                    document: cached,
                    source: cached.source,
                    cacheError: nil
                ))
                // If we already have Apple's version cached, no need to poll
                if cached.source == .appleWord || cached.source == .appleLine || cached.source == .appleNone {
                    return
                }
            }

            var currentSource: LyricSource = .none
            var lrclibTriggered = false
            var appleSaidNoLyrics = false
            var latestCacheError: String? = nil

            // 2. Poll Apple Music's Cache.db every 0.5s for 20s (40 polls)
            for attempt in 0..<40 {
                if Task.isCancelled { return }

                let result = appleReader.lookup(track: track)
                switch result {
                case .found(let doc):
                    ownCache.put(doc, for: track)
                    onUpdate(LyricsLookupUpdate(
                        track: track,
                        document: doc,
                        source: doc.source,
                        cacheError: nil
                    ))
                    return

                case .hasNoLyrics:
                    // Apple explicitly says hasLyrics = false: do NOT call LRCLIB
                    appleSaidNoLyrics = true
                    onUpdate(LyricsLookupUpdate(
                        track: track,
                        document: nil,
                        source: .none,
                        cacheError: nil
                    ))
                    return

                case .unreadable(let msg):
                    latestCacheError = msg
                    if attempt == 0 {
                        onUpdate(LyricsLookupUpdate(
                            track: track,
                            document: nil,
                            source: currentSource,
                            cacheError: msg
                        ))
                    }

                case .notFound:
                    latestCacheError = nil
                }

                // After ~2.5s (5 polls) without Apple lyrics (and without hasLyrics=false), try LRCLIB in parallel
                if !lrclibTriggered && !appleSaidNoLyrics && attempt == 5 {
                    lrclibTriggered = true
                    if let lrcDoc = await lrclibClient.fetchLyrics(for: track) {
                        if Task.isCancelled { return }
                        currentSource = .lrclib
                        ownCache.put(lrcDoc, for: track)
                        onUpdate(LyricsLookupUpdate(
                            track: track,
                            document: lrcDoc,
                            source: .lrclib,
                            cacheError: latestCacheError
                        ))
                    }
                }

                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            // Final LRCLIB fallback if never triggered yet
            if !lrclibTriggered && !appleSaidNoLyrics && !Task.isCancelled {
                if let lrcDoc = await lrclibClient.fetchLyrics(for: track) {
                    if Task.isCancelled { return }
                    ownCache.put(lrcDoc, for: track)
                    onUpdate(LyricsLookupUpdate(
                        track: track,
                        document: lrcDoc,
                        source: .lrclib,
                        cacheError: latestCacheError
                    ))
                    return
                }
            }

            if currentSource == .none && !Task.isCancelled {
                onUpdate(LyricsLookupUpdate(
                    track: track,
                    document: nil,
                    source: .none,
                    cacheError: latestCacheError
                ))
            }
        }

        lock.lock()
        activeTask = task
        lock.unlock()
    }

    /// Synchronous single-shot lookup for `--probe` (own cache -> Apple cache -> LRCLIB).
    func probeLyrics(for track: TrackInfo) async -> (doc: LyricsDocument?, source: LyricSource, cacheError: String?) {
        if let cached = ownCache.get(for: track) {
            return (cached, cached.source, nil)
        }
        let appleRes = appleReader.lookup(track: track)
        switch appleRes {
        case .found(let doc):
            return (doc, doc.source, nil)
        case .hasNoLyrics:
            return (nil, .none, nil)
        case .unreadable(let msg):
            if let lrc = await lrclibClient.fetchLyrics(for: track) {
                return (lrc, .lrclib, msg)
            }
            return (nil, .none, msg)
        case .notFound:
            if let lrc = await lrclibClient.fetchLyrics(for: track) {
                return (lrc, .lrclib, nil)
            }
            return (nil, .none, nil)
        }
    }
}
