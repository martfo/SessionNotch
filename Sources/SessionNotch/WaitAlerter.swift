import AppKit
import Carbon.HIToolbox
import UserNotifications
import SessionNotchCore

/// W-1: the alert for a session that waits too long. The sound needs no permission. The notification asks for the
/// notification permission only when the user turns it on in Settings. Both fail open (D5): no error reaches the user.
@MainActor
final class WaitAlerter {
    static let soundName = "Glass"

    func alert(sound: Bool, notification: Bool, title: String, body: String) {
        if sound { NSSound(named: NSSound.Name(WaitAlerter.soundName))?.play() }
        if notification { post(title: title, body: body) }
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // One notification at a time: a new alert replaces the last one.
        let request = UNNotificationRequest(identifier: "sessionnotch.wait", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

/// W-2: the global shortcut through the Carbon hot key API. It needs no Accessibility or Input Monitoring
/// permission, and it sees only its own key combination, never other key presses.
@MainActor
final class GlobalShortcut {
    enum Result: Equatable { case registered, inUse, failed }

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var current: GlobalShortcut?

    init(action: @escaping () -> Void) { self.action = action }

    var isRegistered: Bool { ref != nil }

    /// Registers the combination in place of any earlier one. Fails open (D5): on failure no shortcut is active.
    @discardableResult
    func register(_ combo: ShortcutCombo) -> Result {
        unregister()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        if handler == nil {
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalShortcut.current?.action() } }
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr else { return .failed }
        }
        let id = EventHotKeyID(signature: OSType(0x534E_5457), id: 1)   // "SNTW"
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else {
            ref = nil
            return status == OSStatus(eventHotKeyExistsErr) ? .inUse : .failed
        }
        GlobalShortcut.current = self
        return .registered
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
