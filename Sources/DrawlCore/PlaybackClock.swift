import Foundation

public protocol MonotonicClockSource: Sendable {
    func now() -> Double
}

public struct SystemMonotonicClock: MonotonicClockSource {
    public init() {}
    public func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }
}

public protocol LearnedOffsetPersistence: AnyObject, Sendable {
    func loadSamples() -> [Double]
    func saveSamples(_ samples: [Double])
}

public final class UserDefaultsLearnedOffsetStore: LearnedOffsetPersistence, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, key: String = "Drawl.LearnedStartOffsetSamples") {
        self.defaults = defaults
        self.key = key
    }

    public func loadSamples() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        return (defaults.array(forKey: key) as? [Double]) ?? []
    }

    public func saveSamples(_ samples: [Double]) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(samples, forKey: key)
    }
}

public final class InMemoryLearnedOffsetStore: LearnedOffsetPersistence, @unchecked Sendable {
    private var samples: [Double] = []
    private let lock = NSLock()

    public init(initialSamples: [Double] = []) {
        self.samples = initialSamples
    }

    public func loadSamples() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    public func saveSamples(_ samples: [Double]) {
        lock.lock()
        defer { lock.unlock() }
        self.samples = samples
    }
}

/// Interpolated playback clock calibrated to Music.app's measured timing behavior:
/// - Stamps samples with the reply arrival time (not request midpoint).
/// - Smoothly corrects drift < 0.15s; jumps on larger drift (seek).
/// - Starts immediately at 0 + learnedStartOffset on subsequent-track notifications.
/// - Learned start offset = median of last 10 (firstSample - notificationClock) diffs, clamped to 0...5s.
public final class PlaybackClock: @unchecked Sendable {
    public static let smoothDriftThreshold: Double = 0.15
    public static let smoothCorrectionDuration: Double = 0.45
    public static let maxLearnedOffsetSamples: Int = 10
    public static let learnedOffsetRange: ClosedRange<Double> = 0.0...5.0

    private let clockSource: MonotonicClockSource
    private let offsetStore: LearnedOffsetPersistence
    private let lock = NSLock()

    private var isPlaying: Bool = false
    private var basePosition: Double = 0
    private var baseMonotonicTime: Double = 0

    private var driftOffsetStart: Double = 0
    private var driftStartTime: Double = 0
    private var hasActiveDriftCorrection: Bool = false

    private var userTimingOffset: Double = 0

    // Notification-start tracking for learned start offset
    private var notificationStartMonotonicTime: Double?
    private var notificationWasSubsequentTrack: Bool = false
    private var awaitingFirstSampleAfterNotification: Bool = false
    private var hasReceivedAnySampleForTrack: Bool = false

    private var learnedSamples: [Double]

    public init(
        clockSource: MonotonicClockSource = SystemMonotonicClock(),
        offsetStore: LearnedOffsetPersistence = UserDefaultsLearnedOffsetStore()
    ) {
        self.clockSource = clockSource
        self.offsetStore = offsetStore
        self.learnedSamples = Array(offsetStore.loadSamples().suffix(Self.maxLearnedOffsetSamples))
    }

    public var learnedStartOffset: Double {
        lock.lock()
        defer { lock.unlock() }
        return Self.computeMedianOffset(from: learnedSamples)
    }

    public var timingOffset: Double {
        get {
            lock.lock()
            defer { lock.unlock() }
            return userTimingOffset
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            userTimingOffset = newValue
        }
    }

    public var playing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPlaying
    }

    public var hasPosition: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasReceivedAnySampleForTrack || notificationStartMonotonicTime != nil
    }

    public func currentPosition(at monotonicNow: Double? = nil) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let t = monotonicNow ?? clockSource.now()
        return max(0, rawPositionLocked(at: t) + userTimingOffset)
    }

    /// Called when `com.apple.Music.playerInfo` fires for a new track.
    /// Starts the interpolated clock at 0 (+ learnedStartOffset for subsequent tracks) immediately.
    public func startFromTrackChangeNotification(
        isPlaying: Bool,
        isSubsequentTrack: Bool,
        at monotonicNow: Double? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }

        let now = monotonicNow ?? clockSource.now()
        let initialOffset = isSubsequentTrack ? Self.computeMedianOffset(from: learnedSamples) : 0.0

        self.isPlaying = isPlaying
        self.basePosition = initialOffset
        self.baseMonotonicTime = now
        self.hasActiveDriftCorrection = false
        self.driftOffsetStart = 0
        self.notificationStartMonotonicTime = now
        self.notificationWasSubsequentTrack = isSubsequentTrack
        self.awaitingFirstSampleAfterNotification = isPlaying
        self.hasReceivedAnySampleForTrack = false
    }

    /// Called at app launch when a song is already playing (no notification): waits for first sample.
    public func resetForInitialLaunch(isPlaying: Bool) {
        lock.lock()
        defer { lock.unlock() }

        self.isPlaying = isPlaying
        self.basePosition = 0
        self.baseMonotonicTime = clockSource.now()
        self.hasActiveDriftCorrection = false
        self.driftOffsetStart = 0
        self.notificationStartMonotonicTime = nil
        self.notificationWasSubsequentTrack = false
        self.awaitingFirstSampleAfterNotification = false
        self.hasReceivedAnySampleForTrack = false
    }

    /// Called when `player position` reply arrives. Stamped at `replyTime` (not request midpoint).
    public func applyPositionSample(_ samplePosition: Double, receivedAt replyTime: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }

        let now = replyTime ?? clockSource.now()

        // Update learned start offset from the first real sample after a subsequent-track notification
        if awaitingFirstSampleAfterNotification,
           let notifTime = notificationStartMonotonicTime {
            awaitingFirstSampleAfterNotification = false
            if notificationWasSubsequentTrack {
                let notificationClock = max(0, now - notifTime)
                let diff = samplePosition - notificationClock
                // Only record plausible startup delays (ignore if user manually sought far away)
                if diff >= -1.0 && diff <= 10.0 {
                    let clamped = min(Self.learnedOffsetRange.upperBound, max(Self.learnedOffsetRange.lowerBound, diff))
                    learnedSamples.append(clamped)
                    if learnedSamples.count > Self.maxLearnedOffsetSamples {
                        learnedSamples.removeFirst(learnedSamples.count - Self.maxLearnedOffsetSamples)
                    }
                    offsetStore.saveSamples(learnedSamples)
                }
            }
        }

        let hadClock = hasReceivedAnySampleForTrack || notificationStartMonotonicTime != nil
        hasReceivedAnySampleForTrack = true

        if !hadClock || !isPlaying {
            basePosition = max(0, samplePosition)
            baseMonotonicTime = now
            hasActiveDriftCorrection = false
            driftOffsetStart = 0
            return
        }

        let predicted = rawPositionLocked(at: now)
        let drift = samplePosition - predicted

        if abs(drift) < Self.smoothDriftThreshold {
            // Smoothly correct small drift without jumping
            basePosition = samplePosition
            baseMonotonicTime = now
            driftOffsetStart = -drift
            driftStartTime = now
            hasActiveDriftCorrection = true
        } else {
            // Seek or large jump: snap immediately
            basePosition = max(0, samplePosition)
            baseMonotonicTime = now
            hasActiveDriftCorrection = false
            driftOffsetStart = 0
        }
    }

    public func pause(at monotonicNow: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard isPlaying else { return }
        let now = monotonicNow ?? clockSource.now()
        basePosition = rawPositionLocked(at: now)
        baseMonotonicTime = now
        hasActiveDriftCorrection = false
        driftOffsetStart = 0
        isPlaying = false
    }

    public func resume(at monotonicNow: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard !isPlaying else { return }
        let now = monotonicNow ?? clockSource.now()
        baseMonotonicTime = now
        hasActiveDriftCorrection = false
        driftOffsetStart = 0
        isPlaying = true
    }

    private func rawPositionLocked(at now: Double) -> Double {
        guard isPlaying else { return basePosition }
        let elapsed = max(0, now - baseMonotonicTime)
        var pos = basePosition + elapsed
        if hasActiveDriftCorrection {
            let dt = now - driftStartTime
            if dt >= Self.smoothCorrectionDuration {
                hasActiveDriftCorrection = false
                driftOffsetStart = 0
            } else if dt > 0 {
                let remainingFraction = 1.0 - (dt / Self.smoothCorrectionDuration)
                pos += driftOffsetStart * remainingFraction
            } else {
                pos += driftOffsetStart
            }
        }
        return max(0, pos)
    }

    private static func computeMedianOffset(from samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        let sorted = samples.sorted()
        let mid = sorted.count / 2
        let median: Double
        if sorted.count % 2 == 1 {
            median = sorted[mid]
        } else {
            median = (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return min(learnedOffsetRange.upperBound, max(learnedOffsetRange.lowerBound, median))
    }
}
