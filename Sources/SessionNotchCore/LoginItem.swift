import Foundation

/// L-1: the state of the app's own login item as macOS reports it (`SMAppService.Status`). The core holds no
/// ServiceManagement code, so the tests can check every text with made-up states.
public enum LoginItemState: String, Equatable, Sendable {
    /// `.notRegistered`
    case off
    /// `.enabled`
    case on
    /// `.requiresApproval`: registered, but the user must allow it in System Settings > General > Login Items.
    case needsApproval
    /// `.notFound`: macOS has no login item for this app. Seen for an app that never registered one.
    case notFound
    /// A value that this version does not know.
    case unknown
}

/// L-1-1 to L-1-4, L-1-7, L-1-8: what the Settings window shows for the login item.
public struct LoginItemUI: Equatable, Sendable {
    /// The switch position: the state macOS reports (L-1-3). Never a saved value.
    public var isOn: Bool
    /// One line with the state or the reason (L-1-4). Nil when there is nothing to say.
    public var note: String?
    /// L-1-4: show the button "Open Login Items settings".
    public var showsSettingsButton: Bool
    /// L-1-8: false in a probe, sample or test run, which never registers or removes the item.
    public var switchEnabled: Bool

    public init(isOn: Bool, note: String?, showsSettingsButton: Bool, switchEnabled: Bool) {
        self.isOn = isOn; self.note = note; self.showsSettingsButton = showsSettingsButton; self.switchEnabled = switchEnabled
    }

    public static let title = "Start SessionNotch at login"
    public static let buttonTitle = "Open Login Items settings"
    /// L-1-7: the line under the switch.
    public static let resetNote = "Reset to defaults does not change this switch."
    public static let help = "macOS starts SessionNotch from its present folder when you log in. Only the panel shows."
    public static let testRunNote = "A test or sample run does not change the login item."

    /// `error` is the text of the last refused register or unregister call in this run, if any.
    public static func state(_ s: LoginItemState, error: String? = nil, allowed: Bool) -> LoginItemUI {
        var ui: LoginItemUI
        switch s {
        case .on:
            ui = LoginItemUI(isOn: true, note: nil, showsSettingsButton: false, switchEnabled: true)
        case .off:
            ui = LoginItemUI(isOn: false, note: nil, showsSettingsButton: false, switchEnabled: true)
        case .needsApproval:
            ui = LoginItemUI(isOn: true, note: "macOS needs your approval: turn on SessionNotch in Login Items.",
                             showsSettingsButton: true, switchEnabled: true)
        case .notFound:
            // Not a refusal: macOS gives this state also before the first registration. A refused register call
            // shows its own reason below.
            ui = LoginItemUI(isOn: false, note: "macOS reports no login item for this app.",
                             showsSettingsButton: false, switchEnabled: true)
        case .unknown:
            ui = LoginItemUI(isOn: false, note: "macOS reports a login item state that this version does not know.",
                             showsSettingsButton: true, switchEnabled: true)
        }
        if let error, !error.isEmpty {
            ui.note = "macOS refused the change: " + error
            ui.showsSettingsButton = true
        }
        if !allowed {
            ui.switchEnabled = false
            ui.note = testRunNote
            ui.showsSettingsButton = false
        }
        return ui
    }

    /// L-1-7: "Reset to defaults" keeps the login item as it is.
    public static func afterReset(_ s: LoginItemState) -> LoginItemState { s }
}
