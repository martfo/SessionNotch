import Testing
import SessionNotchCore

/// L-1: the login item texts and rules, with made-up states. No test calls macOS.
@Suite struct LoginItemTests {
    @Test func l1_3_theSwitchFollowsTheStateMacOSReports() {
        #expect(LoginItemUI.state(.on, allowed: true) ==
                LoginItemUI(isOn: true, note: nil, showsSettingsButton: false, switchEnabled: true))
        #expect(LoginItemUI.state(.off, allowed: true) ==
                LoginItemUI(isOn: false, note: nil, showsSettingsButton: false, switchEnabled: true))
    }

    @Test func l1_4_anApprovalOrAMissingItemGivesOneLineAndTheButton() {
        let a = LoginItemUI.state(.needsApproval, allowed: true)
        #expect(a.isOn && a.showsSettingsButton && a.note == "macOS needs your approval: turn on SessionNotch in Login Items.")
        // "notFound" also comes before the first registration: off, one plain line, no button.
        let n = LoginItemUI.state(.notFound, allowed: true)
        #expect(!n.isOn && !n.showsSettingsButton && n.switchEnabled && n.note == "macOS reports no login item for this app.")
        let u = LoginItemUI.state(.unknown, allowed: true)
        #expect(!u.isOn && u.showsSettingsButton && u.note != nil)
        #expect(LoginItemUI.buttonTitle == "Open Login Items settings")
    }

    @Test func l1_4_aRefusalShowsTheReason() {
        let r = LoginItemUI.state(.off, error: "Operation not permitted", allowed: true)
        #expect(!r.isOn && r.showsSettingsButton && r.note == "macOS refused the change: Operation not permitted")
        // An empty error text is no refusal.
        #expect(LoginItemUI.state(.off, error: "", allowed: true).note == nil)
    }

    @Test func l1_8_aTestRunCannotChangeTheItem() {
        for s: LoginItemState in [.on, .off, .needsApproval, .notFound, .unknown] {
            let ui = LoginItemUI.state(s, error: "x", allowed: false)
            #expect(!ui.switchEnabled && !ui.showsSettingsButton && ui.note == LoginItemUI.testRunNote, "\(s)")
            #expect(ui.isOn == LoginItemUI.state(s, allowed: true).isOn, "\(s)")   // it still shows the true state
        }
    }

    @Test func l1_7_resetKeepsTheLoginItem() {
        for s: LoginItemState in [.on, .off, .needsApproval, .notFound, .unknown] {
            #expect(LoginItemUI.afterReset(s) == s)
        }
        #expect(LoginItemUI.resetNote == "Reset to defaults does not change this switch.")
        #expect(LoginItemUI.title == "Start SessionNotch at login")
    }
}
