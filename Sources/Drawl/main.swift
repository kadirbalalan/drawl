import Foundation
import AppKit
import DrawlCore

// MARK: - CLI Argument Dispatch (Before Touching NSApplication)

let args = CommandLine.arguments

if args.contains("--probe") {
    runProbeCLI()
    exit(0)
}

if args.contains("--audit") {
    MainActor.assumeIsolated {
        Workbench.runAudit()
    }
    exit(0)
}

if args.contains("--bench") {
    MainActor.assumeIsolated {
        Workbench.runBench()
    }
    exit(0)
}

if let idx = args.firstIndex(of: "--filmstrip") {
    guard idx + 1 < args.count else {
        fputs("Usage: Drawl --filmstrip <output-dir>\n", stderr)
        exit(2)
    }
    do {
        try MainActor.assumeIsolated {
            try Workbench.runFilmstrips(outputDir: args[idx + 1])
        }
        exit(0)
    } catch {
        fputs("Filmstrip failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if let idx = args.firstIndex(of: "--frames") {
    guard idx + 2 < args.count else {
        fputs("Usage: Drawl --frames <output-dir> <text file for the background>\n", stderr)
        exit(2)
    }
    do {
        try MainActor.assumeIsolated {
            try Workbench.runFrames(outputDir: args[idx + 1], groundFile: args[idx + 2])
        }
        exit(0)
    } catch {
        fputs("Frames failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

let isDemoMode = args.contains("--demo")

if !isDemoMode, let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
    fputs("Unknown option \(unknown)\n", stderr)
    exit(2)
}

// MARK: - Probe Mode (No Window, No Dock Icon, No Lyric Text)

func runProbeCLI() {
    let bridge = MusicBridge()
    let probe = bridge.queryCurrentStateSync(timeoutSeconds: 25.0)

    if !probe.musicRunning {
        print("Track: (Music is not running)")
        print("Position: -")
        print("Source: \(LyricSource.none.displayName)")
        print("Timing: None")
        print("Line count: 0")
        print("Current line index: -")
        return
    }

    if probe.permissionState == .denied {
        print("Track: (Automation permission denied)")
        print("Position: -")
        print("Source: \(LyricSource.none.displayName)")
        print("Timing: None")
        print("Line count: 0")
        print("Current line index: -")
        return
    }

    guard let track = probe.track else {
        print("Track: (No active track)")
        if let err = probe.errorMessage {
            print("Note: \(err)")
        }
        print("Position: -")
        print("Source: \(LyricSource.none.displayName)")
        print("Timing: None")
        print("Line count: 0")
        print("Current line index: -")
        return
    }

    let pos = probe.position ?? 0
    let coordinator = LyricsCoordinator()
    let semaphore = DispatchSemaphore(value: 0)
    final class ProbeBox: @unchecked Sendable {
        var doc: LyricsDocument?
        var source: LyricSource = .none
        var cacheError: String?
    }
    let box = ProbeBox()
    Task.detached {
        let res = await coordinator.probeLyrics(for: track)
        box.doc = res.doc
        box.source = res.source
        box.cacheError = res.cacheError
        semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 12.0)

    let timingStr = box.doc?.timing.rawValue ?? "None"
    let lineCount = box.doc?.lines.count ?? 0
    let currentIdxStr: String
    if let doc = box.doc, let idx = doc.activeState(at: pos).currentIndex {
        currentIdxStr = String(idx)
    } else {
        currentIdxStr = "-"
    }

    print("Track: \(track.title) — \(track.artist) [\(track.isPlaying ? "Playing" : "Paused")]")
    print(String(format: "Position: %.2fs / %.2fs", pos, track.durationSeconds))
    print("Source: \(box.source.displayName)")
    print("Timing: \(timingStr)")
    print("Line count: \(lineCount)")
    print("Current line index: \(currentIdxStr)")
    if let err = box.cacheError {
        print("Cache warning: \(err)")
    }
}

// MARK: - Live App Delegate & Demo Mode

@MainActor
final class DrawlAppDelegate: NSObject, NSApplicationDelegate {
    private let demoMode: Bool
    private var settings: OverlaySettings
    private let clock = PlaybackClock()
    private let musicBridge = MusicBridge()
    private let lyricsCoordinator = LyricsCoordinator()

    private var overlayController: OverlayWindowController?
    private var menuBarController: MenuBarController?
    private var positionPollTimer: DispatchSourceTimer?

    private var launchRetry = LaunchRetryState()
    private var launchRetryWorkItem: DispatchWorkItem?

    private var currentTrack: TrackInfo?
    private var currentLyrics: LyricsDocument?
    private var demoStartTime: Double = 0
    private var demoLoopDuration: Double = 19.0

    private var shortcut: GlobalShortcut?

    private static let timingKey = "Drawl.TimingOffset"
    private static let settingsKey = "Drawl.OverlaySettings.v1"

    init(demoMode: Bool) {
        self.demoMode = demoMode
        self.settings = Self.loadSettings()
        self.settings.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let overlay = OverlayWindowController(settings: settings) { [weak self] in
            guard let self else { return (0, false) }
            if self.demoMode {
                let elapsed = (ProcessInfo.processInfo.systemUptime - self.demoStartTime)
                    .truncatingRemainder(dividingBy: self.demoLoopDuration)
                return (elapsed, true)
            }
            guard self.clock.hasPosition else { return (0, false) }
            return (self.clock.currentPosition(), self.clock.playing)
        }
        self.overlayController = overlay

        clock.timingOffset = UserDefaults.standard.double(forKey: Self.timingKey)
        let menu = MenuBarController(initialSettings: settings, timingOffset: clock.timingOffset)
        menu.onVisibilityChanged = { [weak self] visible in
            self?.overlayController?.setOverlayVisible(visible)
        }
        menu.onRepositionChanged = { [weak self] active in
            self?.overlayController?.setRepositionMode(active)
        }
        menu.onSettingsChanged = { [weak self] newSettings in
            guard let self else { return }
            var s = newSettings
            s.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            self.settings = s
            Self.saveSettings(s)
            self.overlayController?.updateSettings(s)
        }
        menu.onTimingOffsetChanged = { [weak self] offset in
            self?.clock.timingOffset = offset
            UserDefaults.standard.set(offset, forKey: Self.timingKey)
            self?.overlayController?.refreshPlaybackLoop()
        }
        menu.onQuit = {
            NSApp.terminate(nil)
        }
        self.menuBarController = menu
        shortcut = GlobalShortcut { [weak menu] in menu?.toggleVisibility() }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.settings.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self.overlayController?.updateSettings(self.settings)
            }
        }

        if demoMode {
            startDemoMode()
        } else {
            startLiveMusicMode()
        }
    }

    private func startDemoMode() {
        demoStartTime = ProcessInfo.processInfo.systemUptime
        let demoDoc = Workbench.sample
        let demoTrack = TrackInfo(title: "Demo", artist: "Drawl", durationSeconds: demoLoopDuration, isPlaying: true)
        currentTrack = demoTrack
        currentLyrics = demoDoc
        menuBarController?.updateTrackStatus(track: demoTrack, source: demoDoc.source)
        overlayController?.updateLyrics(demoDoc)
    }

    private func startLiveMusicMode() {
        musicBridge.onTrackNotification = { [weak self] track, isSubsequent in
            Task { @MainActor in
                self?.handleTrackNotification(track, isSubsequent: isSubsequent)
            }
        }
        musicBridge.onPositionSample = { [weak self] position, replyTime in
            Task { @MainActor in
                guard let self else { return }
                self.menuBarController?.setAutomationDenied(false)
                self.clock.applyPositionSample(position, receivedAt: replyTime)
                self.overlayController?.refreshPlaybackLoop()
            }
        }
        musicBridge.onPermissionDenied = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.launchRetry.permissionDenied = true
                self.menuBarController?.setAutomationDenied(true)
            }
        }

        musicBridge.startObservingNotifications()

        // Observe Music launch & quit so app starts cleanly when Music opens later and clears when it quits
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == MusicBridge.musicBundleID else { return }
            Task { @MainActor in
                self?.handleMusicLaunched()
            }
        }
        wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == MusicBridge.musicBundleID else { return }
            Task { @MainActor in
                self?.handleMusicTerminated()
            }
        }

        // Initial launch state query with continuous retry while Music is running and no track is known
        launchRetry.musicRunning = MusicBridge.isMusicRunning()
        scheduleInitialTrackQueryIfNeeded()

        // 1-second position poll timer (idle/paused: does nothing -> ~0% CPU)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1.0, repeating: .seconds(1), leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.clock.playing, MusicBridge.isMusicRunning() else { return }
            self.musicBridge.requestPlayerPosition()
        }
        timer.resume()
        positionPollTimer = timer
    }

    private func handleMusicLaunched() {
        launchRetry.markMusicLaunched()
        scheduleInitialTrackQueryIfNeeded()
    }

    private func handleMusicTerminated() {
        launchRetryWorkItem?.cancel()
        launchRetryWorkItem = nil
        launchRetry.markMusicTerminated()
        lyricsCoordinator.cancel()
        currentTrack = nil
        currentLyrics = nil
        clock.pause()
        menuBarController?.updateTrackStatus(track: nil, source: .none)
        overlayController?.updateLyrics(nil)
    }

    private func scheduleInitialTrackQueryIfNeeded() {
        launchRetryWorkItem?.cancel()
        launchRetryWorkItem = nil

        launchRetry.musicRunning = MusicBridge.isMusicRunning()
        guard launchRetry.shouldStartQuery else { return }

        let delay = launchRetry.nextRetryDelaySeconds
        let work = DispatchWorkItem { [weak self] in
            self?.executeInitialTrackQuery()
        }
        launchRetryWorkItem = work
        if delay <= 0.01 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func executeInitialTrackQuery() {
        launchRetry.musicRunning = MusicBridge.isMusicRunning()
        guard launchRetry.shouldStartQuery else { return }
        launchRetry.markQueryStarted()

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let probe = self.musicBridge.queryCurrentStateSync(timeoutSeconds: 32.0)
            await MainActor.run {
                if probe.permissionState == .denied {
                    self.launchRetry.markQueryFinished(foundTrack: false, permissionDenied: true)
                    self.menuBarController?.setAutomationDenied(true)
                    return
                }

                // If a notification already arrived while we were waiting, don't overwrite it
                if self.currentTrack != nil {
                    self.launchRetry.markQueryFinished(foundTrack: true, permissionDenied: false)
                    return
                }

                if let track = probe.track {
                    self.launchRetry.markQueryFinished(foundTrack: true, permissionDenied: false)
                    self.currentTrack = track
                    self.clock.resetForInitialLaunch(isPlaying: track.isPlaying)
                    if let pos = probe.position {
                        self.clock.applyPositionSample(pos)
                    }
                    self.menuBarController?.updateTrackStatus(track: track, source: .none)
                    self.startLyricsResolution(for: track)
                    self.overlayController?.refreshPlaybackLoop()
                } else {
                    // Music may have been slow or stopped: keep retrying while Music is running!
                    self.launchRetry.markQueryFinished(foundTrack: false, permissionDenied: false)
                    self.scheduleInitialTrackQueryIfNeeded()
                }
            }
        }
    }

    private func handleTrackNotification(_ track: TrackInfo, isSubsequent: Bool) {
        launchRetry.markNotificationReceived()
        launchRetryWorkItem?.cancel()
        launchRetryWorkItem = nil

        let isSameTrack = (currentTrack?.title == track.title && currentTrack?.artist == track.artist)
        currentTrack = track

        if !isSameTrack {
            currentLyrics = nil
            overlayController?.updateLyrics(nil)
            menuBarController?.updateTrackStatus(track: track, source: .none)

            clock.startFromTrackChangeNotification(isPlaying: track.isPlaying, isSubsequentTrack: isSubsequent)
            startLyricsResolution(for: track)
            if track.isPlaying {
                musicBridge.requestPlayerPosition()
            }
        } else {
            if track.isPlaying {
                clock.resume()
                musicBridge.requestPlayerPosition()
            } else {
                clock.pause()
            }
        }

        overlayController?.refreshPlaybackLoop()
    }

    private func startLyricsResolution(for track: TrackInfo) {
        lyricsCoordinator.resolveLyrics(for: track) { [weak self] update in
            Task { @MainActor in
                guard let self, self.currentTrack?.title == update.track.title else { return }
                self.currentLyrics = update.document
                self.menuBarController?.updateTrackStatus(track: update.track, source: update.source)
                self.menuBarController?.setCacheError(update.cacheError)
                self.overlayController?.updateLyrics(update.document)
            }
        }
    }

    private static func loadSettings() -> OverlaySettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(OverlaySettings.self, from: data) else {
            return OverlaySettings()
        }
        return decoded
    }

    private static func saveSettings(_ settings: OverlaySettings) {
        if let encoded = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(encoded, forKey: settingsKey)
        }
    }
}

let app = NSApplication.shared
let delegate = DrawlAppDelegate(demoMode: isDemoMode)
app.delegate = delegate
app.run()
