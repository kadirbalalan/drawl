import AppKit
import Carbon.HIToolbox

/// Control+Option+L from any app. A Carbon hot key needs no Accessibility permission.
@MainActor
final class GlobalShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcut.action() }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: 0x414C_5459, id: 1), GetApplicationEventTarget(), 0, &hotKey
        )
        if status != noErr { NSLog("Drawl: Control+Option+L is taken (%d)", status) }
    }
}
