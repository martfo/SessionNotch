import AppKit
import SwiftUI
import SessionNotchCore

/// S-2: one native Settings window. Sections in this order: Position, List, Privacy, Hooks, Sources, About.
/// S-9: the only window of the app that takes the keyboard. S-6: it never runs the installer.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    let model: AppModel
    let menuDetection = MenuDetectionMonitor()
    init(model: AppModel) { self.model = model }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, menuDetection: menuDetection,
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
                MainActor.assumeIsolated { self?.menuDetection.refresh() }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuDetection.stop() }
            }
        }
        menuDetection.start()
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
    let close: () -> Void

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

    var body: some View {
        Form {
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
                    .accessibilityLabel("Reset position, display and list switches to their defaults")
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close settings")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 560)
    }
}
