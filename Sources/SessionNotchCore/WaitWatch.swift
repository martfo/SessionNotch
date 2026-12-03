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
    /// D21 (U10-5): a turn that ends with a question mark in plain text shows as a wait ("possible question").
    public var possibleQuestionAsWait: Bool

    public init(alertOn: Bool = true, alertAfter: TimeInterval = 180, sound: Bool = true, notification: Bool = false,
                longWaitAfter: TimeInterval = 600, shortcutOn: Bool = true, possibleQuestionAsWait: Bool = true) {
        self.alertOn = alertOn; self.alertAfter = alertAfter; self.sound = sound; self.notification = notification
        self.longWaitAfter = longWaitAfter; self.shortcutOn = shortcutOn
        self.possibleQuestionAsWait = possibleQuestionAsWait
    }

    public static let defaults = WaitSettings()
    /// The choices offered in Settings (minutes).
    public static let alertChoices: [Int] = [1, 3, 5, 10]
    public static let longWaitChoices: [Int] = [5, 10, 15, 30]

    /// Reads saved values with fallbacks: a missing or unknown value gives the default.
    public static func read(alertOn: Bool?, alertAfterMin: Int?, sound: Bool?, notification: Bool?,
                            longWaitAfterMin: Int?, shortcutOn: Bool?,
                            possibleQuestionAsWait: Bool? = nil) -> WaitSettings {
        let d = WaitSettings.defaults
        func minutes(_ m: Int?, _ choices: [Int], _ fallback: TimeInterval) -> TimeInterval {
            guard let m, choices.contains(m) else { return fallback }
            return TimeInterval(m * 60)
        }
        return WaitSettings(alertOn: alertOn ?? d.alertOn,
                            alertAfter: minutes(alertAfterMin, alertChoices, d.alertAfter),
                            sound: sound ?? d.sound, notification: notification ?? d.notification,
                            longWaitAfter: minutes(longWaitAfterMin, longWaitChoices, d.longWaitAfter),
                            shortcutOn: shortcutOn ?? d.shortcutOn,
                            possibleQuestionAsWait: possibleQuestionAsWait ?? d.possibleQuestionAsWait)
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

/// W-2: the key combination of the global shortcut. The user records it in Settings; it is saved only by that action.
public struct ShortcutCombo: Equatable, Sendable {
    public struct Modifiers: OptionSet, Equatable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// The virtual key code (as `kVK_…` and `NSEvent.keyCode`).
    public var keyCode: UInt32
    public var modifiers: Modifiers
    /// The key as the user sees it, for example "W" or "F5".
    public var keyLabel: String

    public init(keyCode: UInt32, modifiers: Modifiers, keyLabel: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.keyLabel = keyLabel
    }

    /// ⌃⌥⌘W (kVK_ANSI_W = 13).
    public static let defaults = ShortcutCombo(keyCode: 13, modifiers: [.control, .option, .command], keyLabel: "W")

    /// Key codes of the function keys F1 to F20: these may stand alone or with Shift only.
    public static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                                                   105, 107, 113, 106, 64, 79, 80, 90]
    /// Keys never accepted: Escape (cancels the recording), Return, Tab, Space alone, Delete.
    public static let reservedKeys: Set<UInt32> = [53, 36, 48, 51, 117]

    public enum Problem: Equatable, Sendable {
        case needsModifier, reserved
        public var text: String {
            switch self {
            case .needsModifier: return "Use at least one of ⌃, ⌥ or ⌘ with this key."
            case .reserved: return "This key cannot be a shortcut. Choose another key."
            }
        }
    }

    /// Nil when the combination may be a global shortcut.
    public var problem: Problem? {
        if ShortcutCombo.reservedKeys.contains(keyCode) { return .reserved }
        if ShortcutCombo.functionKeys.contains(keyCode) { return nil }
        if modifiers.isDisjoint(with: [.control, .option, .command]) { return .needsModifier }
        return nil
    }

    /// The text in the Apple order: ⌃⌥⇧⌘ then the key.
    public var displayText: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + keyLabel
    }

    /// The Carbon modifier mask for RegisterEventHotKey (cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000).
    public var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if modifiers.contains(.command) { m |= 0x100 }
        if modifiers.contains(.shift) { m |= 0x200 }
        if modifiers.contains(.option) { m |= 0x800 }
        if modifiers.contains(.control) { m |= 0x1000 }
        return m
    }

    /// The label for a recorded key: the function key name, else the typed character in upper case.
    public static func label(keyCode: UInt32, characters: String?) -> String {
        let names: [UInt32: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
                                       100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13",
                                       107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
                                       90: "F20", 49: "Space", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        if let n = names[keyCode] { return n }
        let c = (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return c.isEmpty ? "key \(keyCode)" : String(c.prefix(3))
    }

    /// Reads saved values with a fallback to the default when any part is missing or not allowed.
    public static func read(keyCode: Int?, modifiers: Int?, keyLabel: String?) -> ShortcutCombo {
        guard let k = keyCode, k >= 0, k < 256, let m = modifiers, let l = keyLabel, !l.isEmpty, l.count <= 8 else {
            return .defaults
        }
        let c = ShortcutCombo(keyCode: UInt32(k), modifiers: Modifiers(rawValue: m & 15), keyLabel: l)
        return c.problem == nil ? c : .defaults
    }
}

/// W-4: the waits that the user visited through the shortcut or a row click. In memory only: the marks never go to
/// the snapshot, the wire or a file, so they do not pass through an app restart (W-4-9).
public struct SeenMarks: Equatable, Sendable {
    /// The wait start (mono) of the visited wait, per row key. A new wait has a new start, so it is unseen.
    private var marks: [String: TimeInterval] = [:]
    public init() {}

    /// Events that end a wait or a turn: the mark of that key goes at once (W-4-9). Other events that end a wait
    /// (PreToolUse, PostToolUse) move the row out of "waits", and the next wait has a new start.
    public static let endingEvents: Set<String> = ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"]

    /// The identity of the row's present wait, or nil when the row does not wait. A restored ("as of") row counts.
    static func waitKey(_ s: Session) -> TimeInterval? {
        s.state == .waits ? (s.waitSinceMono ?? s.stateSinceMono) : nil
    }

    public var count: Int { marks.count }

    public func isSeen(_ s: Session) -> Bool {
        guard let k = SeenMarks.waitKey(s) else { return false }
        return marks[s.id] == k
    }

    /// W-4-2, W-4-6: marks the present wait of the row. A row that does not wait gets no mark.
    public mutating func mark(_ s: Session) {
        if let k = SeenMarks.waitKey(s) { marks[s.id] = k }
    }

    /// W-4-9: an event that ends the wait ends the mark.
    public mutating func end(on e: HookEvent) {
        if SeenMarks.endingEvents.contains(e.event) { marks.removeValue(forKey: e.key) }
    }

    /// Drops every mark whose wait has ended (the row left "waits", started a new wait, or went).
    public mutating func prune(_ rows: some Sequence<Session>) {
        var keep: [String: TimeInterval] = [:]
        for s in rows where isSeen(s) { keep[s.id] = marks[s.id] }
        marks = keep
    }
}

/// W-4: what one press of the shortcut opens.
public enum ShortcutCycle {
    /// `visible` is the panel's list in its order. First the oldest unseen wait (W-4-1, W-4-5). With none left, the
    /// row after `position` among the rows with a desktop link, whatever their state, and after the last row the
    /// first again (W-4-4). Nil when no row has a link (W-4-10: the shortcut then opens or closes the list).
    public static func next(_ visible: [Session], seen: SeenMarks, after position: String?) -> Session? {
        let openable = visible.filter(\.hasDesktopID)
        if let w = WaitWatch.jumpTarget(openable.filter { !seen.isSeen($0) }) { return w }
        guard !openable.isEmpty else { return nil }
        if let p = position, let i = openable.firstIndex(where: { $0.id == p }) {
            return openable[(i + 1) % openable.count]
        }
        return openable[0]
    }
}
