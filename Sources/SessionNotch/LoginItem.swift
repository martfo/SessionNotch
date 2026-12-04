import AppKit
import ServiceManagement
import SessionNotchCore

/// L-1: the app's own login item through `SMAppService.mainApp` (L-1-2): no helper, no LaunchAgents file, no script.
/// The item starts the app from where it is (L-1-5). Only the user's click calls register or unregister.
@MainActor
final class LoginItemMonitor: ObservableObject {
    /// L-1-8: false in a probe, sample or test run; the switch is then disabled and never calls macOS.
    let allowed: Bool
    @Published private(set) var ui: LoginItemUI
    private var lastError: String?

    init(allowed: Bool) {
        self.allowed = allowed
        ui = LoginItemUI.state(LoginItemMonitor.read(), allowed: allowed)
    }

    /// The state that macOS reports now. Reading changes nothing.
    static func read() -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .notRegistered: return .off
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }

    static func describe(_ s: SMAppService.Status) -> String {
        switch s {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    /// L-1-3: re-read when the Settings window becomes active.
    func refresh() {
        let next = LoginItemUI.state(LoginItemMonitor.read(), error: lastError, allowed: allowed)
        if next != ui { ui = next }
    }

    /// L-1-1: the user's click. Fails open (D5): a refusal shows as one line, never as a dialog.
    func userSet(_ on: Bool) {
        guard allowed else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    /// L-1-4: opens System Settings > General > Login Items.
    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
