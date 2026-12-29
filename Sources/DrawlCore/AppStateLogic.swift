import Foundation

/// Pure panel alpha decision logic:
/// - Keep panel alpha at 1.0 while playing (even when content rect is empty during gaps,
///   because empty content is already transparent — fading to 0 in gaps hides the first word's entrance).
/// - Use panel alpha ONLY for hover (0.25 when fadeOnHoverEnabled), user hide (0.0), and pause/stopped/no-lyrics (0.0).
public struct OverlayPanelAlphaState: Sendable, Equatable {
    public var isVisibleEnabled: Bool
    public var isPlaying: Bool
    public var hasLyrics: Bool
    public var isHovered: Bool
    public var fadeOnHoverEnabled: Bool
    public var isRepositioning: Bool

    public init(
        isVisibleEnabled: Bool = true,
        isPlaying: Bool = false,
        hasLyrics: Bool = false,
        isHovered: Bool = false,
        fadeOnHoverEnabled: Bool = false,
        isRepositioning: Bool = false
    ) {
        self.isVisibleEnabled = isVisibleEnabled
        self.isPlaying = isPlaying
        self.hasLyrics = hasLyrics
        self.isHovered = isHovered
        self.fadeOnHoverEnabled = fadeOnHoverEnabled
        self.isRepositioning = isRepositioning
    }

    public var targetAlpha: Double {
        if isRepositioning {
            return 1.0
        }
        guard isVisibleEnabled, isPlaying, hasLyrics else {
            return 0.0
        }
        return (fadeOnHoverEnabled && isHovered) ? 0.25 : 1.0
    }

    /// Returns true only when `targetAlpha` meaningfully differs from `currentTarget`,
    /// preventing redundant alpha animations on every tick.
    public static func shouldAnimate(from previousTarget: Double?, to newTarget: Double) -> Bool {
        guard let previousTarget else { return true }
        return abs(previousTarget - newTarget) >= 0.005
    }
}

/// Pure launch-retry decision state:
/// Keeps retrying initial Music state query while Music is running and no track is known
/// (unless Automation permission was explicitly denied).
public struct LaunchRetryState: Sendable, Equatable {
    public var musicRunning: Bool
    public var hasKnownTrack: Bool
    public var permissionDenied: Bool
    public var queryInFlight: Bool
    public var attemptCount: Int

    public init(
        musicRunning: Bool = false,
        hasKnownTrack: Bool = false,
        permissionDenied: Bool = false,
        queryInFlight: Bool = false,
        attemptCount: Int = 0
    ) {
        self.musicRunning = musicRunning
        self.hasKnownTrack = hasKnownTrack
        self.permissionDenied = permissionDenied
        self.queryInFlight = queryInFlight
        self.attemptCount = attemptCount
    }

    public var shouldStartQuery: Bool {
        musicRunning && !hasKnownTrack && !permissionDenied && !queryInFlight
    }

    /// Retry delay with gentle backoff (2s, 3s, 5s, capped at 6s).
    public var nextRetryDelaySeconds: Double {
        switch attemptCount {
        case 0: return 0.0
        case 1: return 2.0
        case 2: return 3.0
        case 3: return 5.0
        default: return 6.0
        }
    }

    public mutating func markQueryStarted() {
        queryInFlight = true
        attemptCount += 1
    }

    public mutating func markQueryFinished(foundTrack: Bool, permissionDenied: Bool) {
        queryInFlight = false
        if foundTrack {
            hasKnownTrack = true
            attemptCount = 0
        }
        if permissionDenied {
            self.permissionDenied = true
        }
    }

    public mutating func markNotificationReceived() {
        hasKnownTrack = true
        attemptCount = 0
    }

    public mutating func markMusicLaunched() {
        musicRunning = true
        hasKnownTrack = false
        attemptCount = 0
    }

    public mutating func markMusicTerminated() {
        musicRunning = false
        hasKnownTrack = false
        queryInFlight = false
        attemptCount = 0
    }
}
