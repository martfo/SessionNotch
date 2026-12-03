import Foundation

/// The text of one row in the panel. Pure, so the tests can check every string (AC1.2-18, AC1.3-9, -12, AC1.6-5).
/// The view renders each string with `Text(verbatim:)`, so a title is never Markdown or a link (AC1.4-5).
public struct RowText: Equatable, Sendable {
    /// Title, or folder name when there is no title. Nil when names are hidden.
    public var primary: String?
    /// Folder name (with a title), or "HH:MM · …abcd" (no title); plus "started by …". Nil when names are hidden.
    public var secondary: String?
    public var state: String
    public var age: String
    /// W-3: the row has waited longer than the user's limit; the view gives it the "long wait" colour.
    public var longWait: Bool = false
    /// W-4-3: the user visited this wait; the view shows it in a quiet colour.
    public var seen: Bool = false

    public static func make(_ s: Session, now: Now, hideNames: Bool = false,
                            timeZone: TimeZone = .current, longWaitAfter: TimeInterval? = nil,
                            seen: Bool = false) -> RowText {
        var t = makeBase(s, now: now, hideNames: hideNames, timeZone: timeZone)
        if seen && s.state == .waits {
            // W-4-3: "waits · seen", with no long-wait colour, whatever the kind of wait (W-4-7).
            t.state = "waits · seen"
            t.seen = true
            return t
        }
        if let limit = longWaitAfter { t.longWait = WaitWatch.isLongWait(s, now: now, after: limit) }
        return t
    }

    static func makeBase(_ s: Session, now: Now, hideNames: Bool, timeZone: TimeZone) -> RowText {
        let state: String
        switch s.state {
        case .waits:
            // D20 wins over D21 (U10-3).
            state = s.questionWaiting == true ? "question for you"
                  : s.possibleQuestion == true ? "possible question" : "waits for you"
        case .done: state = "done"
        case .works: state = "works"
        case .unknown:
            // DF-1: restored from the snapshot. DF-3, DF-4: silent while the app runs.
            state = s.asOf != nil ? "state unknown" : "no event for \(Int(max(0, now.mono - s.lastEventMono) / 60)) min"
        }
        let age: String
        if s.state == .unknown {
            age = "since " + hhmm(s.asOf ?? s.lastEventWall, timeZone)
        } else if let waited = WaitWatch.waited(s, now: now) {
            // W-3: a waiting row shows how long it has waited, from the start of the wait.
            age = ageText(waited)
        } else {
            age = s.asOf.map { "as of " + hhmm($0, timeZone) } ?? ageText(now.mono - s.lastEventMono)
        }
        if hideNames { return RowText(primary: nil, secondary: nil, state: state, age: age) }
        var secondary: String
        if let by = s.startedBy {
            // U1: a child row never looks like its parent. Its name is its own title, else "New session"; the
            // parent label shows only after "started by", and the folder only in the second line.
            secondary = s.folderName + (s.title == nil ? " · …" + String(s.id.suffix(4)) : "") + " · started by " + by
            return RowText(primary: "↳ " + (s.title ?? "New session"), secondary: secondary, state: state, age: age)
        }
        if s.title != nil {
            secondary = s.folderName
        } else {
            secondary = hhmm(s.startedWall, timeZone) + " · …" + String(s.id.suffix(4))
        }
        return RowText(primary: s.title ?? s.folderName, secondary: secondary, state: state, age: age)
    }

    public static func ageText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }

    public static func hhmm(_ d: Date, _ tz: TimeZone = .current) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        let p = c.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", p.hour ?? 0, p.minute ?? 0)
    }
}
