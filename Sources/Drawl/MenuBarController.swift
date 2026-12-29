import Foundation
import AppKit
import ServiceManagement
import DrawlCore

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    // Status & warning items
    private let trackInfoItem = NSMenuItem(title: "Nothing is playing", action: nil, keyEquivalent: "")
    private let sourceInfoItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let automationWarningItem = NSMenuItem(
        title: "No permission to ask Music. Open Settings",
        action: #selector(openAutomationSettings),
        keyEquivalent: ""
    )
    private let cacheWarningItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    // Interactive items
    private let toggleVisibilityItem = NSMenuItem(title: "Hide", action: #selector(toggleVisibility), keyEquivalent: "l")
    private let repositionItem = NSMenuItem(title: "Move", action: #selector(toggleReposition), keyEquivalent: "")
    private let hoverFadeItem = NSMenuItem(title: "Fade under the pointer", action: #selector(toggleHoverFade), keyEquivalent: "")
    private let timingItem = NSMenuItem(title: "Show when to sing", action: #selector(toggleTiming), keyEquivalent: "")
    private let nextLineItem = NSMenuItem(title: "Show what comes next", action: #selector(toggleNextLine), keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: "Open at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private let timingHeaderItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    private var modeItems: [OverlayMode: NSMenuItem] = [:]
    private var sizeItems: [OverlaySizePreset: NSMenuItem] = [:]
    private var opacitySlider: NSSlider?
    private var opacityLabel: NSTextField?

    // State
    private var isOverlayVisible = true
    private var isRepositioning = false
    private var settings: OverlaySettings
    private var timingOffset: Double = 0.0

    // Callbacks
    var onVisibilityChanged: ((Bool) -> Void)?
    var onRepositionChanged: ((Bool) -> Void)?
    var onSettingsChanged: ((OverlaySettings) -> Void)?
    var onTimingOffsetChanged: ((Double) -> Void)?
    var onQuit: (() -> Void)?

    init(initialSettings: OverlaySettings, timingOffset: Double) {
        self.settings = initialSettings
        self.timingOffset = timingOffset
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
        buildMenu()
        syncMenuState()
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "captions.bubble", accessibilityDescription: "Drawl") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "Az"
            }
        }
        statusItem.menu = menu
    }

    private func buildMenu() {
        trackInfoItem.isEnabled = false
        sourceInfoItem.isEnabled = false
        menu.addItem(trackInfoItem)
        menu.addItem(sourceInfoItem)

        automationWarningItem.target = self
        automationWarningItem.isHidden = true
        menu.addItem(automationWarningItem)

        cacheWarningItem.isEnabled = false
        cacheWarningItem.isHidden = true
        menu.addItem(cacheWarningItem)

        menu.addItem(.separator())

        toggleVisibilityItem.target = self
        // Shown as a reminder here; `GlobalShortcut` makes it work everywhere.
        toggleVisibilityItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(toggleVisibilityItem)

        repositionItem.target = self
        menu.addItem(repositionItem)

        let modeMenuItem = NSMenuItem(title: "Look", action: nil, keyEquivalent: "")
        let modeSubmenu = NSMenu()
        for mode in OverlayMode.allCases {
            let item = NSMenuItem(title: mode.name, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            modeSubmenu.addItem(item)
            modeItems[mode] = item
        }
        modeMenuItem.submenu = modeSubmenu
        menu.addItem(modeMenuItem)

        let sizeMenuItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let sizeSubmenu = NSMenu()
        for preset in OverlaySizePreset.allCases {
            let item = NSMenuItem(title: preset.name, action: #selector(selectSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            sizeSubmenu.addItem(item)
            sizeItems[preset] = item
        }
        sizeMenuItem.submenu = sizeSubmenu
        menu.addItem(sizeMenuItem)

        let opacityContainer = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 42))
        let lbl = NSTextField(labelWithString: "")
        lbl.font = NSFont.menuFont(ofSize: 12)
        lbl.frame = NSRect(x: 16, y: 22, width: 188, height: 16)
        opacityContainer.addSubview(lbl)
        opacityLabel = lbl

        let slider = NSSlider(
            value: settings.opacity,
            minValue: 0.1,
            maxValue: 1.0,
            target: self,
            action: #selector(opacityChanged(_:))
        )
        slider.frame = NSRect(x: 16, y: 4, width: 188, height: 18)
        slider.isContinuous = true
        opacityContainer.addSubview(slider)
        opacitySlider = slider

        let opacityItem = NSMenuItem()
        opacityItem.view = opacityContainer
        menu.addItem(opacityItem)

        hoverFadeItem.target = self
        menu.addItem(hoverFadeItem)

        nextLineItem.target = self
        menu.addItem(nextLineItem)
        timingItem.target = self
        menu.addItem(timingItem)

        let timingMenuItem = NSMenuItem(title: "Timing", action: nil, keyEquivalent: "")
        let timingSubmenu = NSMenu()
        timingHeaderItem.isEnabled = false
        timingSubmenu.addItem(timingHeaderItem)
        timingSubmenu.addItem(.separator())

        let minusItem = NSMenuItem(title: "0.1 s later", action: #selector(nudgeTimingMinus), keyEquivalent: "")
        minusItem.target = self
        timingSubmenu.addItem(minusItem)

        let plusItem = NSMenuItem(title: "0.1 s earlier", action: #selector(nudgeTimingPlus), keyEquivalent: "")
        plusItem.target = self
        timingSubmenu.addItem(plusItem)

        let resetItem = NSMenuItem(title: "Reset", action: #selector(resetTiming), keyEquivalent: "")
        resetItem.target = self
        timingSubmenu.addItem(resetItem)

        timingMenuItem.submenu = timingSubmenu
        menu.addItem(timingMenuItem)

        menu.addItem(.separator())

        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - External Status Updates

    func updateTrackStatus(track: TrackInfo?, source: LyricSource) {
        if let track, !track.title.isEmpty {
            let summary = track.artist.isEmpty ? track.title : "\(track.title) — \(track.artist)"
            trackInfoItem.title = summary
        } else {
            trackInfoItem.title = "Nothing is playing"
        }

        if source == .appleNone {
            sourceInfoItem.title = source.displayName
        } else {
            sourceInfoItem.title = "Source: " + source.displayName
        }
    }

    func setAutomationDenied(_ denied: Bool) {
        automationWarningItem.isHidden = !denied
    }

    func setCacheError(_ message: String?) {
        if let message, !message.isEmpty {
            cacheWarningItem.title = "Cache: " + message
            cacheWarningItem.isHidden = false
        } else {
            cacheWarningItem.isHidden = true
        }
    }

    private func syncMenuState() {
        toggleVisibilityItem.title = isOverlayVisible ? "Hide" : "Show"
        repositionItem.title = isRepositioning ? "Done" : "Move"

        for (mode, item) in modeItems {
            item.state = (mode == settings.mode) ? .on : .off
        }
        for (preset, item) in sizeItems {
            item.state = (preset == settings.sizePreset) ? .on : .off
        }

        let pct = Int((settings.opacity * 100.0).rounded())
        opacityLabel?.stringValue = "Opacity: \(pct)%"
        opacitySlider?.doubleValue = settings.opacity

        hoverFadeItem.state = settings.effectiveFadeOnHover ? .on : .off

        nextLineItem.state = settings.showNextLine ? .on : .off
        // It is the waiting words that fill, so it needs them.
        timingItem.isHidden = settings.mode != .edit || !settings.showNextLine
        timingItem.state = settings.showTiming ? .on : .off

        let sign = timingOffset > 0.001 ? "+" : ""
        timingHeaderItem.title = String(format: "Now: %@%.1f s", sign, timingOffset)

        launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    // MARK: - Actions

    @objc func toggleVisibility() {
        isOverlayVisible.toggle()
        syncMenuState()
        onVisibilityChanged?(isOverlayVisible)
    }

    @objc private func toggleReposition() {
        isRepositioning.toggle()
        syncMenuState()
        onRepositionChanged?(isRepositioning)
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = OverlayMode(rawValue: raw) else { return }
        settings.mode = mode
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func selectSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = OverlaySizePreset(rawValue: raw) else { return }
        settings.sizePreset = preset
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func opacityChanged(_ sender: NSSlider) {
        settings.opacity = sender.doubleValue
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func toggleHoverFade() {
        settings.effectiveFadeOnHover.toggle()
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func toggleTiming() {
        settings.showTiming.toggle()
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func toggleNextLine() {
        settings.showNextLine.toggle()
        syncMenuState()
        onSettingsChanged?(settings)
    }

    @objc private func nudgeTimingMinus() {
        timingOffset = ((timingOffset - 0.1) * 10.0).rounded() / 10.0
        syncMenuState()
        onTimingOffsetChanged?(timingOffset)
    }

    @objc private func nudgeTimingPlus() {
        timingOffset = ((timingOffset + 0.1) * 10.0).rounded() / 10.0
        syncMenuState()
        onTimingOffsetChanged?(timingOffset)
    }

    @objc private func resetTiming() {
        timingOffset = 0.0
        syncMenuState()
        onTimingOffsetChanged?(timingOffset)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Ignore when running outside an installed app bundle
        }
        syncMenuState()
    }

    @objc private func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        onQuit?()
    }
}
