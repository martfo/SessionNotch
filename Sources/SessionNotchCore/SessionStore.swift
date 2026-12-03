import Foundation

/// The state of one session, as the panel shows it. "gone" is the absence of a row.
public enum SessionState: String, Codable, Sendable {
    /// The session needs the user's answer before it can go on.
    case waits
    /// A turn runs.
    case works
    /// The turn ended; the next move is the user's.
    case done
    /// The app cannot tell: the row comes from the snapshot in "works", or it had no event for a long time while in
    /// "works" (DF-1, DF-3, DF-4). Events may have been lost while the app was off, or a turn was stopped by the user.
    case unknown

    var groupRank: Int {
        switch self {
        case .waits: return 0
        case .works: return 1
        case .unknown: return 2
        case .done: return 3
        }
    }
}

/// The time of one moment on two clocks. The rules use only `mono` (AC1.2-21): a monotonic clock that does not run
/// while the Mac sleeps (`ProcessInfo.systemUptime`), so sleep and a change of the system clock change no state.
/// `wall` is for display (HH:MM) and for the snapshot.
public struct Now: Sendable, Equatable {
    public var mono: TimeInterval
    public var wall: Date
    public init(mono: TimeInterval, wall: Date) { self.mono = mono; self.wall = wall }
    public static func system() -> Now { Now(mono: ProcessInfo.processInfo.systemUptime, wall: Date()) }
}

/// One permission request or question that a session holds open.
public struct OpenRequest: Codable, Equatable, Sendable {
    /// When the request arrived (mono clock of the app).
    public var since: TimeInterval
    /// True when the request shows as "waits" (at once for question tools; after the wait limit for others).
    public var waiting: Bool
}

public struct Session: Codable, Equatable, Sendable, Identifiable {
    /// The session key (desktop `local_…` id, or the payload session id outside the desktop app).
    public var id: String
    /// The payload session id that this row is bound to (AC1.2-12).
    public var sessionID: String
    /// The cwd of the first event of this key. It does not change (AC1.2-20).
    public var cwd: String?
    /// The project folder from the first event that carries one (U3). Once set, it does not change.
    public var project: String?
    public var title: String?
    public var state: SessionState
    public var permissionMode: String?
    public var lastTool: String?
    /// The label of the session that started this one, if known (D17, AC1.3-10).
    public var startedBy: String?

    public var startedWall: Date
    public var lastEventMono: TimeInterval
    public var lastEventWall: Date
    public var stateSinceMono: TimeInterval
    public var turnStartMono: TimeInterval
    public var waitSinceMono: TimeInterval?
    /// The client timestamp of the event that made the last state change (AC1.2-19).
    public var stateClientTs: Double
    /// Open requests by tool name.
    public var requests: [String: OpenRequest]
    /// "waits" from a Notification with no open request (elicitation, input); it ends on the next tool or turn event.
    public var waitWithoutRequest: Bool
    public var lastPostToolUseMono: TimeInterval?
    public var lastStartSessionToolMono: TimeInterval?
    /// How many times this row entered "waits". The panel pulses when the total rises (AC1.5-1, -2).
    public var waitEntries: Int
    /// Set when the row comes from the snapshot in "works" or "waits": shows "as of HH:MM" until the next event.
    public var asOf: Date?
    /// The name of the last event that touched the row (DF-3, DF-4). Nil in a snapshot from an older version.
    public var lastEvent: String?
    /// D20 (U9): the last wrap-up call of this turn held a question. Cleared by Stop and UserPromptSubmit.
    public var questionPending: Bool?
    /// D20 (U9): the turn ended with a question for the user, so the row waits. Cleared by the next turn or tool.
    public var questionWaiting: Bool?
    /// D21 (U10): the turn ended with a message whose last character is a question mark, and no wrap-up question.
    /// Cleared by the next turn or tool. It makes the row wait while the user's switch is on (U10-5).
    public var possibleQuestion: Bool?

    /// The last path component of the project folder, else of the first cwd (U3).
    public var folderName: String {
        guard let path = project ?? cwd, !path.isEmpty else { return "?" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// The title, else the folder name. Used as the "started by" label of child sessions.
    public var label: String { title ?? folderName }

    /// True when the key is a desktop session id from which a link may be built (AC1.4-4).
    public var hasDesktopID: Bool { SessionLink.url(forKey: id) != nil }
}

/// Applies hook events and derives a state per session. Pure value logic: no I/O and no clock reads.
public struct SessionStore: Codable, Equatable, Sendable {
    public private(set) var sessions: [String: Session] = [:]
    /// Keys that the user hid. A later UserPromptSubmit brings the row back (AC1.3-11).
    public private(set) var hidden: Set<String> = []
    /// Payload session ids per key that started fresh while another process held the key (AC1.2-12).
    public private(set) var ignoredSessionIDs: [String: Set<String>] = [:]
    /// D21 (U10-5): the user's switch "Show a possible question as a wait". Not saved in the snapshot.
    public private(set) var possibleQuestionAsWait = true

    enum CodingKeys: String, CodingKey { case sessions, hidden, ignoredSessionIDs }

    /// A request for a tool that does not show a question waits this long before the row shows "waits" (D9,
    /// AC1.2-13). The one named constant. The final value comes from real use (AC1.2-22).
    public static let waitLimit: TimeInterval = 4
    /// A "works" row whose last event is PreToolUse (a tool runs) turns "unknown" after this long with no event (DF-4).
    public static let quietAfter: TimeInterval = 30 * 60
    /// A "works" row whose last event is not PreToolUse turns "unknown" after this long with no event (DF-3).
    public static let silentAfter: TimeInterval = 10 * 60
    /// A "done" row with no event for this long is removed (D15).
    public static let doneExpiry: TimeInterval = 12 * 3600
    /// A Notification `permission_prompt` with no open request within this time after a PostToolUse is late (AC1.2-15).
    public static let lateNotificationWindow: TimeInterval = 2
    /// A new session that starts within this time after `mcp__ccd_session__start_session` is its child (AC1.3-10).
    public static let childStartWindow: TimeInterval = 1
    public static let maxRows = 200

    /// Tools that show a question or a plan approval: "waits" at once (AC1.2-13).
    public static let questionTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
    /// Notification types that mean "the session waits for the user" (D9).
    public static let waitingNotificationTypes: Set<String> = [
        "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input",
    ]
    public static let startSessionTool = "mcp__ccd_session__start_session"

    public init() {}

    public var count: Int { sessions.count }
    public var waitingCount: Int { sessions.values.filter { $0.state == .waits }.count }
    public var workingCount: Int { sessions.values.filter { $0.state == .works }.count }
    public var doneCount: Int { sessions.values.filter { $0.state == .done }.count }
    public var unknownCount: Int { sessions.values.filter { $0.state == .unknown }.count }
    /// The sum of `waitEntries` of all rows. The panel pulses when it rises.
    public var waitEntriesTotal: Int { sessions.values.reduce(0) { $0 + $1.waitEntries } }

    // MARK: - Events

    /// Applies one sanitized event received at `now`. Returns true when a row changed.
    @discardableResult
    public mutating func apply(_ e: HookEvent, now: Now) -> Bool {
        guard HookEvent.knownEvents.contains(e.event) else { return false }   // AC1.2-19
        let key = e.key
        if hidden.contains(key) {
            guard e.event == "UserPromptSubmit" else { return false }
            hidden.remove(key)
        }

        var s: Session
        var isNew = false
        if let existing = sessions[key] {
            s = existing
            if e.sessionID != s.sessionID {
                // AC1.2-12: another Claude Code process with the same key.
                guard e.event == "SessionStart", let src = e.source, ["clear", "resume", "compact"].contains(src) else {
                    if e.event == "SessionStart" { ignoredSessionIDs[key, default: []].insert(e.sessionID) }
                    return false
                }
                if ignoredSessionIDs[key]?.contains(e.sessionID) == true { return false }
                s.sessionID = e.sessionID
            }
            // AC1.2-19: an event older than the last state change does not change the state.
            if e.ts < s.stateClientTs { return false }
        } else {
            guard SessionStore.createsRow(e) else { return false }
            s = Session(id: key, sessionID: e.sessionID, cwd: e.cwd, project: e.project, title: e.title, state: .done,
                        permissionMode: e.permissionMode, lastTool: nil, startedBy: nil, startedWall: now.wall,
                        lastEventMono: now.mono, lastEventWall: now.wall, stateSinceMono: now.mono,
                        turnStartMono: now.mono, waitSinceMono: nil, stateClientTs: e.ts, requests: [:],
                        waitWithoutRequest: false, lastPostToolUseMono: nil, lastStartSessionToolMono: nil,
                        waitEntries: 0, asOf: nil, lastEvent: nil, questionPending: nil, questionWaiting: nil)
            isNew = true
            if e.event == "SessionStart", e.source == "startup" { s.startedBy = parentLabel(now: now, excluding: key) }
        }

        // A Notification that does not mean "waits" changes nothing, not even the age (AC1.2-15).
        if e.event == "Notification" {
            guard let t = e.notificationType, SessionStore.waitingNotificationTypes.contains(t) else { return false }
            if t == "permission_prompt", s.requests.isEmpty, let p = s.lastPostToolUseMono,
               now.mono - p <= SessionStore.lateNotificationWindow {
                return false
            }
        }

        if e.event == "SessionEnd" {
            if e.reason == "clear" && key != e.sessionID {
                s.requests = [:]
                s.waitWithoutRequest = false
                s.questionPending = nil
                s.questionWaiting = nil
                s.possibleQuestion = nil
                setState(&s, .done, e, now)
                touch(&s, e, now)
                sessions[key] = s
            } else {
                sessions.removeValue(forKey: key)
                ignoredSessionIDs.removeValue(forKey: key)
            }
            return true
        }

        let before = s
        var base: SessionState?
        let tool = e.tool
        switch e.event {
        case "SessionStart":
            base = s.state == .unknown ? .done : nil   // DF-7: a fresh start ends the doubt
        case "UserPromptSubmit":
            s.requests = [:]
            s.waitWithoutRequest = false
            s.questionPending = nil
            s.questionWaiting = nil
            s.possibleQuestion = nil
            base = .works
            if s.state != .works || isNew { s.turnStartMono = now.mono }
        case "PreToolUse":
            s.waitWithoutRequest = false
            s.questionWaiting = nil
            s.possibleQuestion = nil
            if tool == HookEvent.wrapUpTool, let q = e.question { s.questionPending = q }
            if let t = tool, SessionStore.questionTools.contains(t) {
                s.requests[t] = OpenRequest(since: s.requests[t]?.since ?? now.mono, waiting: true)
            }
            base = .works
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            s.waitWithoutRequest = false
            s.questionWaiting = nil
            s.possibleQuestion = nil
            if e.event == "PostToolUse", tool == HookEvent.wrapUpTool, let q = e.question { s.questionPending = q }
            if let t = tool { s.requests.removeValue(forKey: t) }
            if e.event == "PostToolUse" { s.lastPostToolUseMono = now.mono }
            if e.event == "PostToolUse", tool == SessionStore.startSessionTool { s.lastStartSessionToolMono = now.mono }
            base = .works
        case "PermissionRequest":
            let t = tool ?? "?"
            if SessionStore.questionTools.contains(t) {
                s.requests[t] = OpenRequest(since: s.requests[t]?.since ?? now.mono, waiting: true)
            } else if s.requests[t] == nil {
                s.requests[t] = OpenRequest(since: now.mono, waiting: false)
            }
            base = .works
        case "Notification":
            if s.requests.isEmpty {
                s.waitWithoutRequest = true
            } else {
                for k in s.requests.keys { s.requests[k]?.waiting = true }
            }
            base = nil
        case "Stop", "StopFailure":
            s.requests = [:]
            s.waitWithoutRequest = false
            // D20 (U9): a turn that ends with a wrap-up question waits for the user.
            s.questionWaiting = (e.event == "Stop" && s.questionPending == true) ? true : nil
            s.questionPending = nil
            // D21 (U10-3): a message that ends with a question mark, when no wrap-up question is set. A D20 flag wins.
            s.possibleQuestion = (e.event == "Stop" && s.questionWaiting != true && e.textQuestion == true) ? true : nil
            base = SessionStore.waitsForAnswer(s, possibleQuestionAsWait) ? .waits : .done
        case "SubagentStop":
            // AC1.2-16: no state change, whatever the agent type. DF-7: an "unknown" row is in a turn again.
            base = s.state == .unknown ? .works : nil
        default:
            return false
        }

        let target = SessionStore.target(for: s, base: base, possibleQuestionAsWait: possibleQuestionAsWait)
        if target == .works && (s.state == .done || s.state == .unknown) && !isNew { s.turnStartMono = now.mono }
        setState(&s, target, e, now, isNew: isNew)
        touch(&s, e, now)
        sessions[key] = s
        if isNew { capRows(keeping: key) }
        return isNew || s != before
    }

    /// Creation rules for a key with no row (AC1.2-17).
    static func createsRow(_ e: HookEvent) -> Bool {
        switch e.event {
        case "SessionStart": return e.source != "resume"
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied",
             "PermissionRequest", "Stop", "StopFailure":
            return true
        case "Notification":
            return e.notificationType.map { waitingNotificationTypes.contains($0) } ?? false
        default:
            return false   // SubagentStop, SessionEnd
        }
    }

    /// D20, D21: the turn ended with a question for the user (a wrap-up question, or a possible one when the switch is on).
    static func waitsForAnswer(_ s: Session, _ possibleQuestionAsWait: Bool) -> Bool {
        s.questionWaiting == true || (possibleQuestionAsWait && s.possibleQuestion == true)
    }

    static func target(for s: Session, base: SessionState?, possibleQuestionAsWait: Bool = true) -> SessionState {
        if s.waitWithoutRequest || waitsForAnswer(s, possibleQuestionAsWait) || s.requests.values.contains(where: \.waiting) {
            return .waits
        }
        if let base { return base }
        if s.state == .waits { return .works }
        return s.state
    }

    private func setState(_ s: inout Session, _ target: SessionState, _ e: HookEvent, _ now: Now, isNew: Bool = false) {
        guard target != s.state || isNew else { return }
        if target != s.state || isNew {
            if target == .waits && (s.state != .waits || isNew) {
                s.waitSinceMono = now.mono
                s.waitEntries += 1
            }
            if target != .waits { s.waitSinceMono = nil }
            if target == .works && isNew { s.turnStartMono = now.mono }
            s.state = target
            s.stateSinceMono = now.mono
            s.stateClientTs = e.ts
        }
    }

    private func touch(_ s: inout Session, _ e: HookEvent, _ now: Now) {
        s.lastEventMono = now.mono
        s.lastEventWall = now.wall
        s.asOf = nil
        s.lastEvent = e.event
        if s.project == nil, let p = e.project { s.project = p }   // U3: set once, from the first event with one
        if let t = e.title, t != s.title { s.title = t }
        if let m = e.permissionMode { s.permissionMode = m }
        if let t = e.tool { s.lastTool = t }
    }

    private func parentLabel(now: Now, excluding key: String) -> String? {
        sessions.values
            .filter { $0.id != key }
            .compactMap { s -> (Session, TimeInterval)? in
                guard let t = s.lastStartSessionToolMono, now.mono - t >= 0,
                      now.mono - t <= SessionStore.childStartWindow else { return nil }
                return (s, t)
            }
            .max { $0.1 < $1.1 }?.0.label
    }

    private mutating func capRows(keeping key: String) {
        while sessions.count > SessionStore.maxRows {
            guard let oldest = sessions.values.filter({ $0.id != key })
                .min(by: { ($0.lastEventMono, $0.id) < ($1.lastEventMono, $1.id) }) else { return }
            sessions.removeValue(forKey: oldest.id)
        }
    }

    // MARK: - Time

    /// Promotes requests older than the wait limit and drops "done" rows with no event for 12 hours.
    /// Returns true when a row changed.
    @discardableResult
    public mutating func tick(now: Now) -> Bool {
        var changed = false
        for (key, var s) in sessions {
            if (s.state == .done || s.state == .unknown) && now.mono - s.lastEventMono > SessionStore.doneExpiry {
                sessions.removeValue(forKey: key)
                changed = true
                continue
            }
            var promoted = false
            for (t, r) in s.requests where !r.waiting && now.mono - r.since >= SessionStore.waitLimit {
                s.requests[t]?.waiting = true
                promoted = true
            }
            if promoted && s.state != .waits {
                s.state = .waits
                s.stateSinceMono = now.mono
                s.waitSinceMono = now.mono
                s.waitEntries += 1
            }
            if promoted { sessions[key] = s; changed = true; continue }
            if s.state == .works && now.mono - s.lastEventMono >= SessionStore.silentLimit(s) {
                // DF-3, DF-4: no state-change time from a client event, so AC1.2-19 is not affected.
                s.state = .unknown
                s.stateSinceMono = now.mono
                sessions[key] = s
                changed = true
            }
        }
        return changed
    }

    /// The next mono time at which `tick` can change a row, for a one-shot timer. Nil when nothing is due.
    public func nextDeadline() -> TimeInterval? {
        var best: TimeInterval?
        for s in sessions.values {
            for r in s.requests.values where !r.waiting {
                let d = r.since + SessionStore.waitLimit
                best = min(best ?? d, d)
            }
            if s.state == .done || s.state == .unknown {
                let d = s.lastEventMono + SessionStore.doneExpiry + 1
                best = min(best ?? d, d)
            }
            if s.state == .works {
                let d = s.lastEventMono + SessionStore.silentLimit(s)
                best = min(best ?? d, d)
            }
        }
        return best
    }

    /// DF-3, DF-4: how long a "works" row may be silent before it turns "unknown".
    static func silentLimit(_ s: Session) -> TimeInterval {
        s.lastEvent == "PreToolUse" ? quietAfter : silentAfter
    }

    // MARK: - User actions

    /// Hides one row (AC1.3-11).
    public mutating func hide(_ key: String) {
        guard sessions.removeValue(forKey: key) != nil else { return }
        hidden.insert(key)
    }

    /// Removes rows without hiding their keys (U4: made-up test rows in the live list).
    public mutating func removeRows(where match: (Session) -> Bool) {
        for s in sessions.values where match(s) { sessions.removeValue(forKey: s.id) }
    }

    /// Hides every row in "done" (menu "Clear done rows").
    public mutating func clearDone() {
        for s in sessions.values where s.state == .done { hide(s.id) }
    }

    // MARK: - D21 switch (U10-5)

    /// Applies the user's switch. Rows that hold a possible question move between "waits" and "done" at once.
    /// The move does not count as a new wait entry, so it does not pulse. Returns true when a row changed.
    @discardableResult
    public mutating func setPossibleQuestionAsWait(_ on: Bool, now: Now) -> Bool {
        possibleQuestionAsWait = on
        var changed = false
        for (key, var s) in sessions where s.possibleQuestion == true && s.asOf == nil {
            let other = s.waitWithoutRequest || s.questionWaiting == true || s.requests.values.contains(where: \.waiting)
            if on && s.state == .done {
                s.state = .waits; s.stateSinceMono = now.mono; s.waitSinceMono = now.mono
            } else if !on && s.state == .waits && !other {
                s.state = .done; s.stateSinceMono = now.mono; s.waitSinceMono = nil
            } else { continue }
            sessions[key] = s
            changed = true
        }
        return changed
    }

    // MARK: - Order (AC1.3-13)

    /// waits (oldest wait first), works (newest turn start first), unknown and done (newest first). Every sort key is a time
    /// of a state change, so the order changes only when a row changes state.
    public var sorted: [Session] {
        sessions.values.sorted { a, b in
            if a.state != b.state { return a.state.groupRank < b.state.groupRank }
            switch a.state {
            case .waits:
                let x = a.waitSinceMono ?? a.stateSinceMono, y = b.waitSinceMono ?? b.stateSinceMono
                if x != y { return x < y }
            case .works:
                if a.turnStartMono != b.turnStartMono { return a.turnStartMono > b.turnStartMono }
            case .done, .unknown:
                if a.stateSinceMono != b.stateSinceMono { return a.stateSinceMono > b.stateSinceMono }
            }
            return a.id < b.id
        }
    }

    // MARK: - Snapshot support

    /// Prepares a store read from a snapshot: rebases mono times to this boot, keeps only rows that the rules keep,
    /// turns "works" rows "unknown" (DF-1) and marks "waits" rows with "as of" (AC1.6-5, DF-2). `savedMono` and `savedWall` are the clocks at write.
    public mutating func restore(savedMono: TimeInterval, savedWall: Date, now: Now) {
        let away = max(0, now.wall.timeIntervalSince(savedWall))
        let shift = now.mono - savedMono - away
        for (key, var s) in sessions {
            // U2: a row whose key is not a real session key (a test probe from an older build) goes.
            guard HookEvent.isSessionKey(key) else { sessions.removeValue(forKey: key); continue }
            s.lastEventMono += shift
            s.stateSinceMono += shift
            s.turnStartMono += shift
            s.waitSinceMono = s.waitSinceMono.map { $0 + shift }
            s.lastPostToolUseMono = nil
            s.lastStartSessionToolMono = nil
            for k in s.requests.keys { s.requests[k]?.since += shift }
            // DF-1: a restored "works" row may have lost its Stop while the app was off. DF-2: "waits" stays.
            if s.state == .works { s.state = .unknown; s.stateSinceMono = now.mono }
            if s.state != .done { s.asOf = s.asOf ?? s.lastEventWall }
            sessions[key] = s
        }
        // Rows restored past their limits go now; restored pending requests do not pulse (no tick promotion
        // counts as a new entry here because waitEntries is compared against the value at start).
        tick(now: now)
    }
}

// MARK: - Links (AC1.4-4)

public enum SessionLink {
    /// `^local_` + a lower-case UUID. The whole key must match.
    public static func isDesktopKey(_ key: String) -> Bool {
        let parts = Array(key.utf8)
        guard parts.count == 6 + 36, key.hasPrefix("local_") else { return false }
        let uuid = Array(parts[6...])
        let hex = Set("0123456789abcdef".utf8)
        for (i, c) in uuid.enumerated() {
            if [8, 13, 18, 23].contains(i) { if c != UInt8(ascii: "-") { return false } }
            else if !hex.contains(c) { return false }
        }
        return true
    }

    /// `claude://claude.ai/epitaxy/<key>`, built with URLComponents, or nil when the key fails the pattern.
    public static func url(forKey key: String) -> URL? {
        guard isDesktopKey(key) else { return nil }
        var c = URLComponents()
        c.scheme = "claude"
        c.host = "claude.ai"
        c.path = "/epitaxy/" + key
        return c.url
    }
}
