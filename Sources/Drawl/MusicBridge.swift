import Foundation
import AppKit
import DrawlCore

enum MusicPermissionState: Sendable, Equatable {
    case unknown
    case granted
    case denied
}

struct MusicProbeResult: Sendable {
    let musicRunning: Bool
    let track: TrackInfo?
    let position: Double?
    let permissionState: MusicPermissionState
    let errorMessage: String?
}

/// Bridges Music.app via DistributedNotificationCenter and compiled off-main-thread AppleScript.
/// NEVER launches Music.app.
final class MusicBridge: @unchecked Sendable {
    static let musicBundleID = "com.apple.Music"
    static let playerInfoNotification = Notification.Name("com.apple.Music.playerInfo")

    private let scriptQueue = DispatchQueue(label: "com.kadirbalalan.drawl.applescript", qos: .utility)
    private let stateLock = NSLock()
    private var isPositionRequestInFlight = false
    private var positionRequestToken: UInt64 = 0
    private var positionScript: NSAppleScript?
    private var initialStateScript: NSAppleScript?
    private var observer: NSObjectProtocol?

    var onTrackNotification: (@Sendable (TrackInfo, Bool) -> Void)?
    var onPositionSample: (@Sendable (Double, Double) -> Void)?
    var onPermissionDenied: (@Sendable () -> Void)?

    private var hasSeenTrackInSession = false
    private var lastTrackSignature: String?

    init() {
        scriptQueue.async { [weak self] in
            self?.compileScriptsIfNeeded()
        }
    }

    static func isMusicRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: musicBundleID).isEmpty
    }

    func startObservingNotifications() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.playerInfoNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handlePlayerInfoNotification(notification)
        }
    }

    func stopObservingNotifications() {
        if let obs = observer {
            DistributedNotificationCenter.default().removeObserver(obs)
            observer = nil
        }
    }

    private func handlePlayerInfoNotification(_ notification: Notification) {
        guard let info = notification.userInfo else { return }
        let title = (info["Name"] as? String) ?? ""
        let artist = (info["Artist"] as? String) ?? ""
        let album = (info["Album"] as? String) ?? ""

        let totalTimeMs: Double
        if let n = info["Total Time"] as? NSNumber {
            totalTimeMs = n.doubleValue
        } else if let d = info["Total Time"] as? Double {
            totalTimeMs = d
        } else {
            totalTimeMs = 0
        }

        let stateStr = (info["Player State"] as? String) ?? ""
        let isPlaying = (stateStr == "Playing")

        let track = TrackInfo(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: totalTimeMs / 1000.0,
            isPlaying: isPlaying
        )

        let sig = "\(title)|\(artist)|\(Int((totalTimeMs / 1000.0).rounded()))"
        stateLock.lock()
        let isNewTrack = (sig != lastTrackSignature) && !title.isEmpty
        let isSubsequent = hasSeenTrackInSession && isNewTrack
        if !title.isEmpty {
            hasSeenTrackInSession = true
            lastTrackSignature = sig
        }
        stateLock.unlock()

        onTrackNotification?(track, isSubsequent)
    }

    /// Requests `player position` off the main thread. Never queues a second request while one is pending.
    /// Stamps the returned position with the exact monotonic reply arrival time.
    func requestPlayerPosition() {
        guard Self.isMusicRunning() else { return }

        stateLock.lock()
        if isPositionRequestInFlight {
            stateLock.unlock()
            return
        }
        isPositionRequestInFlight = true
        positionRequestToken &+= 1
        let currentToken = positionRequestToken
        stateLock.unlock()

        // 30s timeout guard: clears in-flight flag if Apple event hangs past 30s
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30.0) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            if self.positionRequestToken == currentToken {
                self.isPositionRequestInFlight = false
            }
            self.stateLock.unlock()
        }

        scriptQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                if self.positionRequestToken == currentToken {
                    self.isPositionRequestInFlight = false
                }
                self.stateLock.unlock()
            }

            guard Self.isMusicRunning() else { return }
            self.compileScriptsIfNeeded()
            guard let script = self.positionScript else { return }

            var errorDict: NSDictionary?
            let result = script.executeAndReturnError(&errorDict)
            // Stamp IMMEDIATELY when the reply arrives (not midpoint of round trip)
            let replyTime = ProcessInfo.processInfo.systemUptime

            if let err = errorDict {
                if let code = err[NSAppleScript.errorNumber] as? Int, code == -1743 {
                    self.onPermissionDenied?()
                }
                return
            }

            let pos = result.doubleValue
            if pos.isFinite && pos >= 0 {
                self.onPositionSample?(pos, replyTime)
            }
        }
    }

    /// One-shot initial state query (used at app launch if Music is already playing, and by --probe).
    func queryCurrentStateSync(timeoutSeconds: Double = 25.0) -> MusicProbeResult {
        guard Self.isMusicRunning() else {
            return MusicProbeResult(
                musicRunning: false,
                track: nil,
                position: nil,
                permissionState: .unknown,
                errorMessage: nil
            )
        }

        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var result: MusicProbeResult = MusicProbeResult(
                musicRunning: true,
                track: nil,
                position: nil,
                permissionState: .unknown,
                errorMessage: "Timed out"
            )
        }
        let box = Box()

        scriptQueue.async { [weak self] in
            defer { semaphore.signal() }
            guard let self else { return }
            self.compileScriptsIfNeeded()
            guard let script = self.initialStateScript else { return }

            var errorDict: NSDictionary?
            let desc = script.executeAndReturnError(&errorDict)

            if let err = errorDict {
                let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                let msg = (err[NSAppleScript.errorMessage] as? String) ?? "AppleScript error (\(code))"
                let perm: MusicPermissionState = (code == -1743) ? .denied : .unknown
                box.result = MusicProbeResult(
                    musicRunning: true,
                    track: nil,
                    position: nil,
                    permissionState: perm,
                    errorMessage: msg
                )
                return
            }

            // Expected tab-delimited string: state \t position \t name \t artist \t album \t duration
            let raw = desc.stringValue ?? ""
            let parts = raw.components(separatedBy: "\t")
            guard parts.count >= 6 else {
                box.result = MusicProbeResult(
                    musicRunning: true,
                    track: nil,
                    position: nil,
                    permissionState: .granted,
                    errorMessage: nil
                )
                return
            }

            let stateStr = parts[0]
            let pos = Double(parts[1].replacingOccurrences(of: ",", with: ".")) ?? 0
            let name = parts[2]
            let artist = parts[3]
            let album = parts[4]
            let duration = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
            let isPlaying = (stateStr == "playing")

            if name.isEmpty {
                box.result = MusicProbeResult(
                    musicRunning: true,
                    track: nil,
                    position: nil,
                    permissionState: .granted,
                    errorMessage: nil
                )
                return
            }

            let track = TrackInfo(
                title: name,
                artist: artist,
                album: album,
                durationSeconds: duration,
                isPlaying: isPlaying
            )
            box.result = MusicProbeResult(
                musicRunning: true,
                track: track,
                position: pos,
                permissionState: .granted,
                errorMessage: nil
            )
        }

        _ = semaphore.wait(timeout: .now() + timeoutSeconds)
        return box.result
    }

    private func compileScriptsIfNeeded() {
        if positionScript == nil {
            let source = """
            with timeout of 30 seconds
                tell application id "com.apple.Music"
                    if player state is stopped then return -1
                    return player position
                end tell
            end timeout
            """
            let script = NSAppleScript(source: source)
            script?.compileAndReturnError(nil)
            positionScript = script
        }

        if initialStateScript == nil {
            let source = """
            with timeout of 30 seconds
                tell application id "com.apple.Music"
                    set ps to player state as string
                    if ps is "stopped" then return "stopped\t0\t\t\t\t0"
                    set pos to player position as string
                    set t to current track
                    set tName to name of t
                    set tArtist to artist of t
                    set tAlbum to album of t
                    set tDur to duration of t as string
                    return ps & tab & pos & tab & tName & tab & tArtist & tab & tAlbum & tab & tDur
                end tell
            end timeout
            """
            let script = NSAppleScript(source: source)
            script?.compileAndReturnError(nil)
            initialStateScript = script
        }
    }
}
