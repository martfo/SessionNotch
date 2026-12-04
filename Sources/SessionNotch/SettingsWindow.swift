import AppKit
import SwiftUI
import SessionNotchCore

/// S-2: one native Settings window. Sections in this order: General, Position, Waiting sessions, List, Privacy, Hooks,
/// Sources, About.
/// S-9: the only window of the app that takes the keyboard. S-6: it never runs the installer.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    let model: AppModel
    let menuDetection = MenuDetectionMonitor()
    /// L-1: the login item. `allowed` is false in probe, sample and test runs (L-1-8).
    let loginItem: LoginItemMonitor
    init(model: AppModel, loginItemAllowed: Bool) {
        self.model = model
        loginItem = LoginItemMonitor(allowed: loginItemAllowed)
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, menuDetection: menuDetection, loginItem: loginItem,
                                                                  close: { [weak self] in self?.window?.close() }))
            let w = NSWindow(contentViewController: host)
            w.title = "SessionNotch Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 520, height: 640))
            w.center()
            window = w
            // S-26: re-read the trust state when the window becomes active, and on a timer while it shows.
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuDetection.refresh(); self?.loginItem.refresh() }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuDetection.stop() }
            }
        }
        menuDetection.start()
        loginItem.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible == true }
    var contentWindow: NSWindow? { window }
}

/// S-26: the true trust state for the Settings window. No cached "asked" or "trusted" value: every read asks macOS.
@MainActor
final class MenuDetectionMonitor: ObservableObject {
    @Published private(set) var ui = MenuDetectionUI.state(granted: MenuDetection.granted)
    private var timer: Timer?

    func refresh() {
        let next = MenuDetectionUI.state(granted: MenuDetection.granted)
        if next != ui { ui = next }
    }
    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: MenuDetectionUI.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    func stop() { timer?.invalidate(); timer = nil }
    func click() { MenuDetection.userClicked(); refresh() }
}

/// W-2: records a new shortcut from the next key press in the Settings window. A local event monitor sees only the
/// keys pressed while this window is active, and only while the user records. It needs no permission.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var problem: String?
    weak var model: AppModel?
    private var monitor: Any?

    func start() {
        guard !recording else { return }
        problem = nil
        recording = true
        model?.pauseShortcut()   // the old combination must not fire while the user presses it
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            MainActor.assumeIsolated { self.take(event) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { recording = false; model?.refreshShortcut() }
    }

    private func take(_ event: NSEvent) {
        if event.keyCode == 53 { problem = nil; stop(); return }   // Esc cancels
        let f = event.modifierFlags
        var m: ShortcutCombo.Modifiers = []
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.command) { m.insert(.command) }
        let code = UInt32(event.keyCode)
        let combo = ShortcutCombo(keyCode: code, modifiers: m,
                                  keyLabel: ShortcutCombo.label(keyCode: code, characters: event.charactersIgnoringModifiers))
        if let p = combo.problem { problem = p.text; return }   // keep recording
        problem = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        model?.setShortcutComboFromUser(combo)
    }
}

/// The display choices: nil = the display with the menu bar (S-12).
struct DisplayChoice: Hashable, Identifiable {
    let id: UInt32?
    let name: String
    static func current() -> [DisplayChoice] {
        var out = [DisplayChoice(id: nil, name: "The display with the menu bar")]
        for s in NSScreen.screens {
            if let n = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                out.append(DisplayChoice(id: n, name: s.localizedName))
            }
        }
        return out
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var menuDetection: MenuDetectionMonitor
    @ObservedObject var loginItem: LoginItemMonitor
    @StateObject private var recorder = ShortcutRecorder()
    let close: () -> Void

    /// W-2: the registration result, as one line. Nil when the shortcut works or is off.
    private var shortcutNote: String? {
        guard model.waitSettings.shortcutOn, !recorder.recording else { return nil }
        switch model.shortcutResult {
        case .inUse: return "Another app uses \(model.shortcutCombo.displayText). Choose another shortcut."
        case .failed: return "macOS did not accept \(model.shortcutCombo.displayText). Choose another shortcut."
        case .registered, .none: return nil
        }
    }

    private var position: Binding<PanelPosition> {
        Binding(get: { model.panelSettings.position },
                set: {
                    var s = model.panelSettings; s.position = $0; model.setPanelSettingsFromUser(s)
                    // S-26 (Rev 3): the only automatic request: when the user picks "In the menu bar" here.
                    if $0 == .inMenuBar && !MenuDetection.granted { MenuDetection.request() }
                })
    }
    private var alignment: Binding<PanelAlignment> {
        Binding(get: { model.panelSettings.alignment },
                set: { var s = model.panelSettings; s.alignment = $0; model.setPanelSettingsFromUser(s) })
    }
    private var display: Binding<UInt32?> {
        Binding(get: { model.panelSettings.displayID },
                set: { var s = model.panelSettings; s.displayID = $0; model.setPanelSettingsFromUser(s) })
    }

    private func wait(_ kp: WritableKeyPath<WaitSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.waitSettings[keyPath: kp] },
                set: { var w = model.waitSettings; w[keyPath: kp] = $0; model.setWaitSettingsFromUser(w) })
    }
    private func waitMinutes(_ kp: WritableKeyPath<WaitSettings, TimeInterval>) -> Binding<Int> {
        Binding(get: { Int(model.waitSettings[keyPath: kp] / 60) },
                set: { var w = model.waitSettings; w[keyPath: kp] = TimeInterval($0 * 60); model.setWaitSettingsFromUser(w) })
    }

    var body: some View {
        Form {
            Section("General") {
                // L-1: the switch shows what macOS reports; only the user's click changes it.
                Toggle(LoginItemUI.title, isOn: Binding(get: { loginItem.ui.isOn }, set: { loginItem.userSet($0) }))
                    .disabled(!loginItem.ui.switchEnabled)
                    .accessibilityLabel(LoginItemUI.title)
                if let note = loginItem.ui.note {
                    HStack {
                        Text(verbatim: note).font(.caption)
                            .foregroundStyle(loginItem.ui.showsSettingsButton ? Color.orange : Color.secondary)
                        Spacer()
                        if loginItem.ui.showsSettingsButton {
                            Button(LoginItemUI.buttonTitle) { loginItem.openLoginItemsSettings() }
                                .accessibilityLabel("Open System Settings at Login Items")
                        }
                    }
                }
                Text(verbatim: LoginItemUI.help).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: LoginItemUI.resetNote).font(.caption).foregroundStyle(.secondary)
            }
            Section("Position") {
                Picker("Position", selection: position) {
                    ForEach(PanelPosition.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityLabel("Panel position")
                Picker("Along the edge", selection: alignment) {
                    ForEach(PanelAlignment.allCases, id: \.self) { Text(verbatim: $0.title(for: model.panelSettings.position)).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(model.panelSettings.position == .inMenuBar)
                .accessibilityLabel("Alignment along the edge")
                Picker("Display", selection: display) {
                    ForEach(DisplayChoice.current()) { Text(verbatim: $0.name).tag($0.id) }
                }
                .accessibilityLabel("Display")
                if model.panelSettings.position == .inMenuBar {
                    Text(verbatim: "The pill sits in the middle of the menu bar. If status items or long app menus reach it, it shrinks to a dot or moves below the bar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                // S-26: the true grant state, re-read when the window becomes active and every second while it shows.
                // The button is always clickable; a click asks macOS while off, then opens the Accessibility pane.
                HStack {
                    Text(verbatim: menuDetection.ui.status)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(menuDetection.ui.status)
                    Spacer()
                    Button(menuDetection.ui.buttonTitle) { menuDetection.click() }
                        .disabled(!menuDetection.ui.buttonEnabled)
                        .accessibilityLabel(menuDetection.ui.buttonTitle + ": opens System Settings at Accessibility")
                }
                Text(verbatim: MenuDetectionUI.help)
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: "Menu detection reads only where the front app's menus sit, never their names. Without it, a long menu can sit under the pill.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Waiting sessions") {
                Toggle("Alert when a session waits longer than the limit", isOn: wait(\.alertOn))
                    .accessibilityLabel("Alert when a session waits too long")
                Picker("Alert after", selection: waitMinutes(\.alertAfter)) {
                    ForEach(WaitSettings.alertChoices, id: \.self) { Text(verbatim: "\($0) min").tag($0) }
                }
                .disabled(!model.waitSettings.alertOn)
                .accessibilityLabel("Alert after this many minutes")
                Toggle("Play a sound", isOn: wait(\.sound))
                    .disabled(!model.waitSettings.alertOn)
                    .accessibilityLabel("Play a sound with the alert")
                Toggle("Show a macOS notification", isOn: wait(\.notification))
                    .disabled(!model.waitSettings.alertOn)
                    .accessibilityLabel("Show a macOS notification with the alert")
                Text(verbatim: "The notification never shows a session name. macOS asks once for permission when you turn it on.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Long wait colour after", selection: waitMinutes(\.longWaitAfter)) {
                    ForEach(WaitSettings.longWaitChoices, id: \.self) { Text(verbatim: "\($0) min").tag($0) }
                }
                .accessibilityLabel("Show the long wait colour after this many minutes")
                Toggle("Show a possible question as a wait", isOn: wait(\.possibleQuestionAsWait))
                    .accessibilityLabel("Show a possible question as a wait")
                Text(verbatim: "A turn whose last message ends with a question mark shows \"possible question\". This is an estimate: a closing courtesy question also counts, and a question in the middle of a message does not.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("A shortcut opens the oldest waiting session", isOn: wait(\.shortcutOn))
                    .accessibilityLabel("A keyboard shortcut opens the oldest waiting session")
                HStack {
                    Text(verbatim: "Shortcut")
                    Spacer()
                    Text(verbatim: recorder.recording ? "Press the new keys…" : model.shortcutCombo.displayText)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(recorder.recording ? Color.accentColor : Color.primary)
                        .accessibilityLabel(recorder.recording ? "Recording a new shortcut" : "Shortcut " + model.shortcutCombo.displayText)
                    Button(recorder.recording ? "Cancel" : "Change…") {
                        if recorder.recording { recorder.stop() } else { recorder.start() }
                    }
                    .accessibilityLabel(recorder.recording ? "Cancel the recording" : "Change the shortcut")
                    Button("Default") { model.setShortcutComboFromUser(.defaults) }
                        .disabled(model.shortcutCombo == .defaults || recorder.recording)
                        .accessibilityLabel("Use the default shortcut " + ShortcutCombo.defaults.displayText)
                }
                .disabled(!model.waitSettings.shortcutOn)
                if let note = recorder.problem ?? shortcutNote {
                    Text(verbatim: note).font(.caption).foregroundStyle(Color.orange)
                }
                Text(verbatim: "Click Change…, then press the keys, for example ⌃⌥⌘W. Esc cancels. If no waiting session can be opened, the shortcut opens the list.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("List") {
                Toggle("Show done sessions", isOn: Binding(get: { model.filter.showDone },
                                                          set: { model.setShowDoneFromMenu($0) }))
                    .accessibilityLabel("Show done sessions")
                Toggle("Show sessions outside the desktop app", isOn: Binding(get: { model.filter.showOutsideDesktop },
                                                                             set: { model.setShowOutsideDesktopFromMenu($0) }))
                    .accessibilityLabel("Show sessions outside the desktop app")
                Button("Clear done rows") { model.clearDone() }
                    .accessibilityLabel("Clear done rows")
            }
            Section("Privacy") {
                Toggle("Hide names", isOn: Binding(get: { model.hideNames }, set: { model.setHideNamesFromMenu($0) }))
                    .accessibilityLabel("Hide names")
                Text(verbatim: "The panel is hidden from screenshots and screen sharing. The menu item \"Allow screenshots for 60 seconds\" lifts this for one minute.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Hooks") {
                Text(verbatim: model.hookStatusText).accessibilityLabel("Hook state")
                Text(verbatim: "Hook folder: ~/Library/Application Support/SessionNotch/bin")
                    .font(.caption).textSelection(.enabled)
                Text(verbatim: "To install or remove the hooks, run in Terminal (dry run first):\nSessionNotch --install-hooks --dry-run\nSessionNotch --uninstall-hooks --dry-run")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Section("Sources") {
                Text(verbatim: "Claude Code. More sources come in a later version.").foregroundStyle(.secondary)
            }
            Section("About") {
                Text(verbatim: "SessionNotch \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") · GPL-3.0-or-later")
                    .font(.caption)
            }
            HStack {
                Button("Reset to defaults") { model.resetToDefaults() }
                    .accessibilityLabel("Reset position, display, waiting session and list settings to their defaults")
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close settings")
            }
        }
        .formStyle(.grouped)
        .onAppear { recorder.model = model }
        .onDisappear { recorder.stop() }
        .frame(minWidth: 480, minHeight: 560)
    }
}
