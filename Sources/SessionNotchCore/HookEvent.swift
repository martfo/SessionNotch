import Foundation

/// One event on the wire: the metadata of one Claude Code hook call (protocol v2).
///
/// Privacy (D6, AC1.1-1): this type holds metadata only. It has no field for prompt text, tool input,
/// tool output, assistant text, messages or transcript paths, so neither the hook client nor the app can carry them.
public struct HookEvent: Codable, Equatable, Sendable {
    public static let protocolVersion = 2

    public var v: Int
    /// Hook event name, for example "PreToolUse". Member of `knownEvents` (AC1.1-7).
    public var event: String
    /// The session key: the desktop `local_…` id (env `CLAUDE_CODE_HOST_SESSION_ID`), else the payload session id.
    public var key: String
    /// The payload `session_id` (the Claude Code process session).
    public var sessionID: String
    public var cwd: String?
    /// The project folder of the session (env `CLAUDE_PROJECT_DIR` of the hook). It does not move when the session
    /// changes its current folder, so the row label uses it first (U3). Nil from an older hook client.
    public var project: String?
    public var permissionMode: String?
    /// Tool name only (never the tool input).
    public var tool: String?
    public var notificationType: String?
    /// SessionStart `source`.
    public var source: String?
    /// SessionEnd `reason`.
    public var reason: String?
    /// SubagentStart/SubagentStop `agent_type`.
    public var agentType: String?
    /// Session title (payload `session_title`).
    public var title: String?
    /// D20 (U9): true when a wrap-up call holds a question (`ask` present and not empty). Only on PreToolUse and
    /// PostToolUse of `wrapUpTool`; nil on every other event. The question text itself is never read into this
    /// type, so it cannot reach the wire.
    public var question: Bool?
    /// D21 (U10): true when the last assistant message of the turn ends with a question mark. Only on Stop; nil on
    /// every other event. The message text is read in memory by the hook program and never kept: this type holds
    /// only the boolean, so the text, a part of it, its length or a hash cannot reach the wire.
    public var textQuestion: Bool?
    /// Seconds since 1970, set by the hook client (wall clock of the client).
    public var ts: Double

    /// The one tool whose input the hook program may look at (D20).
    public static let wrapUpTool = "mcp__ccd_turn__wrap_up"

    enum CodingKeys: String, CodingKey {
        case v, event, key, cwd, project, tool, source, reason, title, question, ts
        case textQuestion = "text_question"
        case sessionID = "session_id"
        case permissionMode = "permission_mode"
        case notificationType = "notification_type"
        case agentType = "agent_type"
    }

    public init(event: String, key: String, sessionID: String? = nil, cwd: String? = nil, project: String? = nil,
                permissionMode: String? = nil, tool: String? = nil, notificationType: String? = nil,
                source: String? = nil, reason: String? = nil, agentType: String? = nil, title: String? = nil,
                question: Bool? = nil, textQuestion: Bool? = nil, ts: Double = Date().timeIntervalSince1970) {
        self.v = HookEvent.protocolVersion
        self.event = event
        self.key = key
        self.sessionID = sessionID ?? key
        self.cwd = cwd
        self.project = project
        self.permissionMode = permissionMode
        self.tool = tool
        self.notificationType = notificationType
        self.source = source
        self.reason = reason
        self.agentType = agentType
        self.title = title
        self.question = question
        self.textQuestion = textQuestion
        self.ts = ts
    }

    // MARK: - Fixed sets and limits (AC1.1-7)

    /// The events the state model knows. Any other name is dropped (AC1.2-19).
    public static let knownEvents: Set<String> = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest",
        "PermissionDenied", "Notification", "Stop", "StopFailure", "SubagentStop", "SessionEnd",
    ]
    public static let knownSources: Set<String> = ["startup", "resume", "clear", "compact"]
    public static let knownReasons: Set<String> = [
        "clear", "resume", "logout", "prompt_input_exit", "bypass_permissions_disabled", "other",
    ]
    /// Source: code.claude.com/docs/en/hooks#notification.
    public static let knownNotificationTypes: Set<String> = [
        "permission_prompt", "idle_prompt", "auth_success", "elicitation_dialog", "elicitation_url_dialog",
        "elicitation_complete", "elicitation_response", "agent_needs_input",
    ]
    public static let knownPermissionModes: Set<String> = [
        "default", "acceptEdits", "plan", "bypassPermissions", "dontAsk", "auto",
    ]
    public static let maxToolLength = 200
    public static let maxAgentTypeLength = 200
    public static let maxTitleLength = 120
    public static let maxCwdLength = 1024
    public static let maxIDLength = 128

    /// Keeps only characters that are not control characters, then cuts to `max` characters.
    static func clean(_ s: String?, max: Int) -> String? {
        guard let s else { return nil }
        let kept = String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        }))
        let cut = String(kept.prefix(max))
        return cut.isEmpty ? nil : cut
    }

    static func isID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= maxIDLength &&
            s.unicodeScalars.allSatisfy { ($0.isASCII && (CharacterSet.alphanumerics.contains($0))) || $0 == "_" || $0 == "-" }
    }

    /// A UUID in the 8-4-4-4-12 hex form. Claude Code session ids have this form.
    public static func isUUID(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard b.count == 36 else { return false }
        for (i, c) in b.enumerated() {
            if [8, 13, 18, 23].contains(i) { if c != UInt8(ascii: "-") { return false }; continue }
            let hex = (c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70)
            if !hex { return false }
        }
        return true
    }

    /// U4: the reserved prefix of made-up ids in tests and tools ("00000000-0000-", with or without `local_`).
    /// A random (v4) session id starts with it with a chance of 2^-48. The live app drops such ids.
    public static func isTestID(_ s: String) -> Bool {
        (s.hasPrefix("local_") ? String(s.dropFirst(6)) : s).hasPrefix("00000000-0000-")
    }

    /// U2: a key is a desktop `local_…` id or a Claude Code session id (a CLI session has no desktop id).
    /// Any other key, for example a test probe such as "s", is not a real session.
    public static func isSessionKey(_ s: String) -> Bool { SessionLink.isDesktopKey(s) || isUUID(s) }

    /// Applies the AC1.1-7 and U2 checks. Returns nil when the event must be dropped as a whole
    /// (unknown event name, bad key or session id, bad timestamp). Fields outside a fixed set are dropped.
    public func sanitized() -> HookEvent? {
        guard v == HookEvent.protocolVersion, HookEvent.knownEvents.contains(event),
              HookEvent.isSessionKey(key), HookEvent.isUUID(sessionID), ts.isFinite, ts > 0 else { return nil }
        var e = self
        e.cwd = HookEvent.clean(cwd, max: HookEvent.maxCwdLength)
        e.project = HookEvent.clean(project, max: HookEvent.maxCwdLength)
        e.permissionMode = permissionMode.flatMap { HookEvent.knownPermissionModes.contains($0) ? $0 : nil }
        e.tool = HookEvent.clean(tool, max: HookEvent.maxToolLength)
        e.notificationType = notificationType.flatMap { HookEvent.knownNotificationTypes.contains($0) ? $0 : nil }
        e.source = source.flatMap { HookEvent.knownSources.contains($0) ? $0 : nil }
        e.reason = reason.flatMap { HookEvent.knownReasons.contains($0) ? $0 : nil }
        e.agentType = HookEvent.clean(agentType, max: HookEvent.maxAgentTypeLength)
        e.title = HookEvent.clean(title, max: HookEvent.maxTitleLength)
        if !(e.tool == HookEvent.wrapUpTool && (e.event == "PreToolUse" || e.event == "PostToolUse")) { e.question = nil }
        if e.event != "Stop" { e.textQuestion = nil }   // D21: Stop only; StopFailure is not a question (U10-4)
        return e
    }

    // MARK: - Building an event from a raw hook payload (the privacy filter)

    /// Builds an event from a Claude Code hook payload (stdin JSON) and the hook's environment.
    /// Reads only the allow-listed top-level keys, and only when they hold strings. Every other key, known or
    /// unknown, nested or not, is never read (AC1.1-6). Returns nil when the result fails `sanitized()`.
    public static func fromHookPayload(_ data: Data, environment: [String: String],
                                       now: Date = Date()) -> HookEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func str(_ k: String) -> String? {
            guard let s = obj[k] as? String, !s.isEmpty else { return nil }
            return s
        }
        guard let event = str("hook_event_name"), let sid = str("session_id") else { return nil }
        var host = environment["CLAUDE_CODE_HOST_SESSION_ID"]
        if host?.isEmpty == true { host = nil }
        if let h = host, !isID(h) { host = nil }
        // D20: for the wrap-up tool only, derive one boolean from `tool_input.ask`. No other input is read, and the
        // text is not kept: only whether it holds a character that is not white space.
        var question: Bool?
        if str("tool_name") == wrapUpTool, event == "PreToolUse" || event == "PostToolUse" {
            let input = obj["tool_input"] as? [String: Any]
            question = (input?["ask"] as? String).map { !$0.allSatisfy(\.isWhitespace) } ?? false
        }
        // D21: on Stop only, derive one boolean from `last_assistant_message`. No other field is read, and the text
        // is not kept: only whether its last character (after white space and closing markup) is a question mark.
        var textQuestion: Bool?
        if event == "Stop" { textQuestion = (obj["last_assistant_message"] as? String).map(endsWithQuestion) ?? false }
        var project = environment["CLAUDE_PROJECT_DIR"]
        if project?.isEmpty == true { project = nil }
        let e = HookEvent(event: event, key: host ?? sid, sessionID: sid, cwd: str("cwd"), project: project,
                          permissionMode: str("permission_mode"), tool: str("tool_name"),
                          notificationType: str("notification_type"),
                          source: event == "SessionStart" ? str("source") : nil,
                          reason: event == "SessionEnd" ? str("reason") : nil,
                          agentType: str("agent_type"), title: str("session_title"), question: question,
                          textQuestion: textQuestion,
                          ts: (now.timeIntervalSince1970 * 1000).rounded() / 1000)
        return e.sanitized()
    }

    // MARK: - D21: the question-mark rule (U10-1)

    /// Characters skipped at the end before the check: white space and closing markup.
    static let closingMarkup: Set<Character> = ["*", "_", "`", "~", ")", "]", "}", "\"", "'", "\u{201D}", "\u{2019}", "\u{BB}"]

    /// True when the last character that is not white space or closing markup is "?" or the full-width "？".
    /// It looks only at the end of the text and returns one boolean.
    public static func endsWithQuestion(_ text: String) -> Bool {
        for c in text.reversed() {
            if c.isWhitespace || closingMarkup.contains(c) { continue }
            return c == "?" || c == "\u{FF1F}"
        }
        return false
    }

    // MARK: - Wire format: one JSON object per line

    public func encodedLine() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var d = try enc.encode(self)
        d.append(0x0A)
        return d
    }

    /// Decodes one line (without the newline) and applies `sanitized()`. Unknown keys are ignored by the decoder.
    /// Returns nil for bad input; never throws.
    public static func decodeLine(_ line: Data) -> HookEvent? {
        guard let e = try? JSONDecoder().decode(HookEvent.self, from: line) else { return nil }
        return e.sanitized()
    }
}
