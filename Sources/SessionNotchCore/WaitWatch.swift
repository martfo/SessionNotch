import Foundation

/// W-1 to W-3: what the app does about sessions that wait for the user. Saved only by the user's own action.
public struct WaitSettings: Equatable, Sendable {
    /// W-1: alert once when a session waits longer than `alertAfter`.
    public var alertOn: Bool
    public var alertAfter: TimeInterval
    /// W-1: the alert plays a sound (no permission needed).
    public var sound: Bool
    /// W-1: the alert also posts a macOS notification (asks for the notification permission when turned on).
    public var notification: Bool
    /// W-3: a row that waits longer than this shows the "long wait" colour.
    public var longWaitAfter: TimeInterval
    /// W-2: the global shortcut that opens the oldest waiting session.
    public var shortcutOn: Bool

    public init(alertOn: Bool = true, alertAfter: TimeInterval = 180, sound: Bool = true, notification: Bool = false,
                longWaitAfter: TimeInterval = 600, shortcutOn: Bool = true) {
        self.alertOn = alertOn; self.alertAfter = alertAfter; self.sound = sound; self.notification = notification
        self.longWaitAfter = longWaitAfter; self.shortcutOn = shortcutOn
    }

    public static let defaults = WaitSettings()
    /// The choices offered in Settings (minutes).
    public static let alertChoices: [Int] = [1, 3, 5, 10]
    public static let longWaitChoices: [Int] = [5, 10, 15, 30]
    /// W-2: the shortcut, as the Settings window shows it.
    public static let shortcutText = "⌃⌥⌘W"

    /// Reads saved values with fallbacks: a missing or unknown value gives the default.
    public static func read(alertOn: Bool?, alertAfterMin: Int?, sound: Bool?, notification: Bool?,
                            longWaitAfterMin: Int?, shortcutOn: Bool?) -> WaitSettings {
        let d = WaitSettings.defaults
        func minutes(_ m: Int?, _ choices: [Int], _ fallback: TimeInterval) -> TimeInterval {
            guard let m, choices.contains(m) else { return fallback }
            return TimeInterval(m * 60)
        }
        return WaitSettings(alertOn: alertOn ?? d.alertOn,
                            alertAfter: minutes(alertAfterMin, alertChoices, d.alertAfter),
                            sound: sound ?? d.sound, notification: notification ?? d.notification,
                            longWaitAfter: minutes(longWaitAfterMin, longWaitChoices, d.longWaitAfter),
                            shortcutOn: shortcutOn ?? d.shortcutOn)
    }
}

public enum WaitWatch {
    /// When the present wait began, or nil when the row does not wait. A row restored from the snapshot ("as of")
    /// has no confirmed wait, so it gives nil: no alert, no long-wait colour.
    public static func waitStart(_ s: Session) -> TimeInterval? {
        guard s.state == .waits, s.asOf == nil else { return nil }
        return s.waitSinceMono ?? s.stateSinceMono
    }

    public static func waited(_ s: Session, now: Now) -> TimeInterval? {
        waitStart(s).map { max(0, now.mono - $0) }
    }

    /// W-3: the row has waited longer than the limit.
    public static func isLongWait(_ s: Session, now: Now, after limit: TimeInterval) -> Bool {
        (waited(s, now: now) ?? 0) >= limit
    }

    /// W-1: the rows that are due for an alert now. `alerted` maps a key to the wait start already alerted, so each
    /// wait alerts once; a new wait of the same row alerts again.
    public static func due(_ rows: [Session], now: Now, after limit: TimeInterval,
                           alerted: [String: TimeInterval]) -> [Session] {
        rows.filter { s in
            guard let start = waitStart(s), now.mono - start >= limit else { return false }
            return alerted[s.id] != start
        }
    }

    /// W-1: the next time (mono) a row becomes due, for a one-shot timer. Nil when nothing waits.
    public static func nextDue(_ rows: [Session], after limit: TimeInterval, alerted: [String: TimeInterval]) -> TimeInterval? {
        rows.compactMap { s -> TimeInterval? in
            guard let start = waitStart(s), alerted[s.id] != start else { return nil }
            return start + limit
        }.min()
    }

    /// W-3: the next time (mono) a row turns "long wait", so the open list can recolour it.
    public static func nextLongWait(_ rows: [Session], now: Now, after limit: TimeInterval) -> TimeInterval? {
        rows.compactMap { s -> TimeInterval? in
            guard let start = waitStart(s), now.mono - start < limit else { return nil }
            return start + limit
        }.min()
    }

    /// W-1: the alert text. It never holds a title or a folder (D6): a notification can show on a shared screen.
    public static func alertText(count: Int, longest: TimeInterval) -> (title: String, body: String) {
        let min = max(1, Int(longest) / 60)
        let who = count == 1 ? "1 session waits" : "\(count) sessions wait"
        return ("SessionNotch", "\(who) for you (the longest for \(min) min)")
    }

    /// W-2: the session the shortcut opens: the oldest wait among the visible rows that can be opened.
    public static func jumpTarget(_ visible: [Session]) -> Session? {
        visible.filter { $0.state == .waits && $0.hasDesktopID }
            .min { ($0.waitSinceMono ?? $0.stateSinceMono, $0.id) < ($1.waitSinceMono ?? $1.stateSinceMono, $1.id) }
    }
}
