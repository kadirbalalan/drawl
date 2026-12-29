import Foundation
import AppKit
import QuartzCore
import DrawlCore

/// Non-activating borderless NSPanel that floats over every app and full-screen Space without stealing focus.
final class NonActivatingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Manages the transparent overlay NSPanel, native `NSView.displayLink` (stopped in gaps/when idle with scheduled wake-ups),
/// panel alpha state (staying at 1.0 in gaps so the first word is never hidden!), hover fade, and reposition mode.
@MainActor
final class OverlayWindowController: NSObject {
    private let panel: NonActivatingOverlayPanel
    let overlayView: LyricOverlayView

    private var displayLink: CADisplayLink?
    private var wakeUpWorkItem: DispatchWorkItem?
    private var hoverTimer: DispatchSourceTimer?

    private var alphaState = OverlayPanelAlphaState()
    private var lastAnimatedAlpha: Double?

    private var lyrics: LyricsDocument?
    private var settings: OverlaySettings
    private var timeProvider: () -> (time: Double, isPlaying: Bool)

    private static let offsetXKey = "Drawl.OverlayAnchorOffsetX"
    private static let offsetYKey = "Drawl.OverlayAnchorOffsetY"

    init(
        settings: OverlaySettings,
        timeProvider: @escaping () -> (time: Double, isPlaying: Bool)
    ) {
        self.settings = settings
        self.timeProvider = timeProvider

        let screenFrame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1728, height: 1117)
        self.panel = NonActivatingOverlayPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.overlayView = LyricOverlayView(frame: CGRect(origin: .zero, size: screenFrame.size))

        super.init()

        alphaState.fadeOnHoverEnabled = settings.effectiveFadeOnHover
        configurePanel()
        loadSavedOffset()

        overlayView.onDrag = { offset in
            UserDefaults.standard.set(Double(offset.x), forKey: Self.offsetXKey)
            UserDefaults.standard.set(Double(offset.y), forKey: Self.offsetYKey)
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenChange()
            }
        }
    }

    private func configurePanel() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = overlayView
        panel.alphaValue = 0.0
        lastAnimatedAlpha = 0.0
        panel.orderFrontRegardless()
    }

    private func loadSavedOffset() {
        let x = UserDefaults.standard.double(forKey: Self.offsetXKey)
        let y = UserDefaults.standard.double(forKey: Self.offsetYKey)
        overlayView.moveShift(to: CGPoint(x: x, y: y))
    }

    private func handleScreenChange() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
        overlayView.frame = CGRect(origin: .zero, size: screen.frame.size)
        overlayView.moveShift(to: overlayView.shift)
        refreshPlaybackLoop()
    }

    func updateLyrics(_ doc: LyricsDocument?) {
        self.lyrics = doc
        alphaState.hasLyrics = (doc.map { $0.timing != .none } ?? false)
        refreshPlaybackLoop()
    }

    func updateSettings(_ newSettings: OverlaySettings) {
        settings = newSettings
        alphaState.fadeOnHoverEnabled = newSettings.effectiveFadeOnHover
        refreshPlaybackLoop()
    }

    func setOverlayVisible(_ visible: Bool) {
        alphaState.isVisibleEnabled = visible
        if !visible {
            stopDisplayLinkAndWakeUp()
            stopHoverMonitor()
        }
        applyPanelAlpha()
        if visible {
            refreshPlaybackLoop()
        }
    }

    func setRepositionMode(_ enabled: Bool) {
        alphaState.isRepositioning = enabled
        panel.ignoresMouseEvents = !enabled
        overlayView.setRepositioning(enabled)
        applyPanelAlpha()
        if !enabled {
            refreshPlaybackLoop()
        }
    }

    func refreshPlaybackLoop() {
        let (t, isPlaying) = timeProvider()
        alphaState.isPlaying = isPlaying
        alphaState.hasLyrics = (lyrics.map { $0.timing != .none } ?? false)

        guard alphaState.isVisibleEnabled, isPlaying, let lyrics, lyrics.timing != .none else {
            stopDisplayLinkAndWakeUp()
            stopHoverMonitor()
            // On pause the words stay where they are and fade with the panel.
            if lyrics == nil { overlayView.clear() }
            applyPanelAlpha()
            return
        }

        // Panel stays at alpha 1.0 while playing (unless hovered) so first word after a gap is never hidden!
        startHoverMonitor()
        applyPanelAlpha()

        let stillMoving = overlayView.render(at: t, lyrics: lyrics, settings: settings)
        if stillMoving {
            startDisplayLink()
        } else {
            stopDisplayLinkOnly()
            scheduleWakeUpIfNeeded(after: t, lyrics: lyrics)
        }
    }

    // MARK: - Native CADisplayLink Frame Pacing (Stopped in Gaps / Idle)

    private func startDisplayLink() {
        wakeUpWorkItem?.cancel()
        wakeUpWorkItem = nil

        if let link = displayLink {
            link.isPaused = false
            return
        }

        let link = overlayView.displayLink(target: self, selector: #selector(onDisplayLinkTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLinkOnly() {
        displayLink?.isPaused = true
    }

    private func stopDisplayLinkAndWakeUp() {
        wakeUpWorkItem?.cancel()
        wakeUpWorkItem = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func onDisplayLinkTick(_ sender: CADisplayLink) {
        let (t, isPlaying) = timeProvider()
        guard isPlaying, alphaState.isVisibleEnabled, let lyrics, lyrics.timing != .none else {
            stopDisplayLinkAndWakeUp()
            stopHoverMonitor()
            alphaState.isPlaying = isPlaying
            applyPanelAlpha()
            return
        }

        let stillMoving = overlayView.render(at: t, lyrics: lyrics, settings: settings)
        if !stillMoving {
            stopDisplayLinkOnly()
            scheduleWakeUpIfNeeded(after: t, lyrics: lyrics)
        }
    }

    private func scheduleWakeUpIfNeeded(after t: Double, lyrics: LyricsDocument) {
        wakeUpWorkItem?.cancel()
        wakeUpWorkItem = nil

        guard let nextTime = overlayView.score.flatMap({ Choreography.nextChange(after: t, score: $0) }) else { return }
        let delay = max(0.004, nextTime - t)
        let work = DispatchWorkItem { [weak self] in
            self?.refreshPlaybackLoop()
        }
        wakeUpWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Hover Fade (Only Uses Panel Alpha for Hover / Hide / Pause)

    private func startHoverMonitor() {
        guard alphaState.fadeOnHoverEnabled else {
            stopHoverMonitor()
            return
        }
        guard hoverTimer == nil else { return }
        let src = DispatchSource.makeTimerSource(queue: .main)
        src.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(20))
        src.setEventHandler { [weak self] in
            self?.pollHoverState()
        }
        src.resume()
        hoverTimer = src
    }

    private func stopHoverMonitor() {
        hoverTimer?.cancel()
        hoverTimer = nil
        alphaState.isHovered = false
    }

    private func pollHoverState() {
        let contentRect = overlayView.block
        if contentRect.isEmpty {
            if alphaState.isHovered {
                alphaState.isHovered = false
                applyPanelAlpha()
            }
            return
        }

        let mouseGlobal = NSEvent.mouseLocation
        let localTopDown = CGPoint(
            x: mouseGlobal.x - panel.frame.minX,
            y: panel.frame.height - (mouseGlobal.y - panel.frame.minY)
        )
        let hoveredNow = contentRect.insetBy(dx: -14, dy: -10).contains(localTopDown)
        if hoveredNow != alphaState.isHovered {
            alphaState.isHovered = hoveredNow
            applyPanelAlpha()
        }
    }

    private func applyPanelAlpha() {
        let target = alphaState.targetAlpha
        guard OverlayPanelAlphaState.shouldAnimate(from: lastAnimatedAlpha, to: target) else { return }
        lastAnimatedAlpha = target
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = CGFloat(target)
        }
    }
}
