import Foundation

/// The pure part of the hook installer (F1.7): edits of the settings text. No file I/O here.
///
/// Every edit is a splice of the original bytes: install inserts text, uninstall removes the same text. So install
/// followed by uninstall gives the original bytes, and every other value, key order and byte stays as it was
/// (AC1.7-11). An entry is a SessionNotch entry when its command contains `HookSettings.commandMarker` (AC1.7-10).
public enum HookInstaller {
    /// AC1.7-8: one matcher group per event, no matcher, one command, timeout 2 s.
    public static let events = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest",
        "PermissionDenied", "Notification", "Stop", "StopFailure", "SubagentStop", "SessionEnd",
    ]
    public static let timeoutSeconds = 2

    /// AC1.7-9: `'<absolute path>' 2>/dev/null || true`. The path is single-quoted (it holds a space).
    public static func command(hookPath: String) -> String {
        "'" + hookPath.replacingOccurrences(of: "'", with: "'\\''") + "' 2>/dev/null || true"
    }

    public enum Change: Equatable, Sendable, CustomStringConvertible {
        case add(event: String, entry: String)
        case replaceCommand(event: String)
        case removeDuplicate(event: String)
        case createHooksObject
        public var description: String {
            switch self {
            case .add(let e, let entry): return "add to hooks.\(e): \(entry)"
            case .replaceCommand(let e): return "replace the older SessionNotch command in hooks.\(e)"
            case .removeDuplicate(let e): return "remove a second SessionNotch entry in hooks.\(e)"
            case .createHooksObject: return "add the \"hooks\" object"
            }
        }
    }

    public struct InstallResult: Sendable {
        public var text: Data
        public var changes: [Change]
        public var createdEvents: [String]
        public var createdHooks: Bool
    }

    public struct InstallError: Error, CustomStringConvertible {
        public let description: String
    }

    // MARK: - Validation (AC1.7-6, AC1.7-16)

    public static func validate(_ data: Data) throws -> JNode {
        let root: JNode
        do { root = try JSONText.parse(data) } catch { throw InstallError(description: "the settings file is \(error)") }
        guard root.kind == .object else { throw InstallError(description: "the root of the settings file is not an object") }
        if let hooks = root["hooks"] {
            guard hooks.kind == .object else { throw InstallError(description: "\"hooks\" is not an object") }
            for m in hooks.members where events.contains(m.key) {
                guard m.value.kind == .array else { throw InstallError(description: "hooks.\(m.key) is not an array") }
            }
        }
        return root
    }

    // MARK: - Install

    public static func install(_ data: Data, command: String) throws -> InstallResult {
        var bytes = [UInt8](data)
        var root = try validate(data)
        let unit = indentUnit(bytes)
        var changes: [Change] = []
        var created: [String] = []
        var createdHooks = false

        if root["hooks"] == nil {
            let ci = childIndent(bytes, root, unit: unit)
            var t = "\"hooks\": {"
            for (n, e) in events.enumerated() {
                t += "\n" + ci + unit + memberText(event: e, indent: ci + unit, unit: unit, command: command)
                if n < events.count - 1 { t += "," }
                changes.append(.add(event: e, entry: entryJSON(command)))
            }
            t += "\n" + ci + "}"
            bytes = insert(bytes, into: root, text: t, unit: unit)
            created = events
            createdHooks = true
            changes.insert(.createHooksObject, at: 0)
            return InstallResult(text: Data(bytes), changes: changes, createdEvents: created, createdHooks: true)
        }

        for e in events {
            root = try JSONText.parse(Data(bytes))
            let hooks = root["hooks"]!
            guard let arr = hooks[e] else {
                let ci = childIndent(bytes, hooks, unit: unit)
                bytes = insert(bytes, into: hooks, text: memberText(event: e, indent: ci, unit: unit, command: command), unit: unit)
                created.append(e)
                changes.append(.add(event: e, entry: entryJSON(command)))
                continue
            }
            let found = sessionNotchHooks(in: arr)
            if found.isEmpty {
                let ci = childIndent(bytes, arr, unit: unit)
                bytes = insert(bytes, into: arr, text: groupText(indent: ci, unit: unit, command: command), unit: unit)
                changes.append(.add(event: e, entry: entryJSON(command)))
                continue
            }
            // Keep the first entry (fix its command); remove any others (AC1.7-10).
            if found[0].command.text != command {
                let c = found[0].command
                bytes.replaceSubrange(c.start..<c.end, with: Array(JSONText.quote(command).utf8))
                changes.append(.replaceCommand(event: e))
            }
            while true {
                root = try JSONText.parse(Data(bytes))
                let extra = sessionNotchHooks(in: root["hooks"]![e]!).dropFirst()
                guard let x = extra.first else { break }
                bytes = removeSessionNotchHook(bytes, x, in: root["hooks"]![e]!)
                changes.append(.removeDuplicate(event: e))
            }
        }
        return InstallResult(text: Data(bytes), changes: changes, createdEvents: created, createdHooks: createdHooks)
    }

    // MARK: - Uninstall (AC1.7-15)

    /// Removes every SessionNotch entry, then the event arrays and the `hooks` object that install created and that
    /// are now empty. `createdEvents`/`createdHooks` come from the install record; without a record, an event array
    /// or `hooks` object is removed when this run emptied it.
    public static func uninstall(_ data: Data, createdEvents: Set<String>?, createdHooks: Bool?) throws -> (Data, [String]) {
        var bytes = [UInt8](data)
        _ = try validate(data)
        var touched: [String] = []
        while true {
            let root = try JSONText.parse(Data(bytes))
            guard let hooks = root["hooks"], hooks.kind == .object else { break }
            var did = false
            for m in hooks.members where m.value.kind == .array {
                guard let first = sessionNotchHooks(in: m.value).first else { continue }
                bytes = removeSessionNotchHook(bytes, first, in: m.value)
                if !touched.contains(m.key) { touched.append(m.key) }
                did = true
                break
            }
            if !did { break }
        }
        // Empty containers that the install made.
        while true {
            let root = try JSONText.parse(Data(bytes))
            guard let hooks = root["hooks"], hooks.kind == .object else { break }
            let i = hooks.members.firstIndex { m in
                m.value.kind == .array && m.value.elements.isEmpty && touched.contains(m.key) &&
                    (createdEvents.map { $0.contains(m.key) } ?? true)
            }
            guard let i else { break }
            bytes = remove(bytes, child: i, of: hooks)
        }
        let root = try JSONText.parse(Data(bytes))
        if let hi = root.members.firstIndex(where: { $0.key == "hooks" }), root.members[hi].value.members.isEmpty,
           root.members[hi].value.kind == .object, createdHooks ?? !touched.isEmpty {
            bytes = remove(bytes, child: hi, of: root)
        }
        return (Data(bytes), touched)
    }

    // MARK: - Finding entries

    public struct Found {
        public var groupIndex: Int
        public var hookIndex: Int
        public var groupSize: Int
        public var sessionNotchInGroup: Int
        public var command: JNode
    }

    /// SessionNotch hook commands in one event array, in file order.
    public static func sessionNotchHooks(in arr: JNode) -> [Found] {
        var out: [Found] = []
        for (gi, g) in arr.elements.enumerated() where g.kind == .object {
            guard let hs = g["hooks"], hs.kind == .array else { continue }
            let sn = hs.elements.filter { isSessionNotch($0) }.count
            for (hi, h) in hs.elements.enumerated() where isSessionNotch(h) {
                out.append(Found(groupIndex: gi, hookIndex: hi, groupSize: hs.elements.count, sessionNotchInGroup: sn,
                                 command: h["command"]!))
            }
        }
        return out
    }

    static func isSessionNotch(_ h: JNode) -> Bool {
        guard h.kind == .object, let c = h["command"], c.kind == .string else { return false }
        return c.text.contains(HookSettings.commandMarker)
    }

    /// Removes one SessionNotch hook: its whole matcher group when the group holds only SessionNotch hooks.
    static func removeSessionNotchHook(_ bytes: [UInt8], _ f: Found, in arr: JNode) -> [UInt8] {
        if f.groupSize == f.sessionNotchInGroup && f.sessionNotchInGroup == 1 {
            return remove(bytes, child: f.groupIndex, of: arr)
        }
        let group = arr.elements[f.groupIndex]
        return remove(bytes, child: f.hookIndex, of: group["hooks"]!)
    }

    // MARK: - Text

    static func entryJSON(_ command: String) -> String {
        "{\"hooks\": [{\"type\": \"command\", \"command\": \(JSONText.quote(command)), \"timeout\": \(timeoutSeconds)}]}"
    }

    static func groupText(indent g: String, unit u: String, command: String) -> String {
        "{\n" + g + u + "\"hooks\": [\n" + g + u + u + "{\n" +
            g + u + u + u + "\"type\": \"command\",\n" +
            g + u + u + u + "\"command\": " + JSONText.quote(command) + ",\n" +
            g + u + u + u + "\"timeout\": \(timeoutSeconds)\n" +
            g + u + u + "}\n" + g + u + "]\n" + g + "}"
    }

    static func memberText(event: String, indent m: String, unit u: String, command: String) -> String {
        JSONText.quote(event) + ": [\n" + m + u + groupText(indent: m + u, unit: u, command: command) + "\n" + m + "]"
    }

    // MARK: - Splices

    static func childStart(_ c: JNode, _ k: Int) -> Int { c.kind == .object ? c.members[k].keyStart : c.elements[k].start }
    static func childEnd(_ c: JNode, _ k: Int) -> Int { c.kind == .object ? c.members[k].value.end : c.elements[k].end }
    static func childCount(_ c: JNode) -> Int { c.kind == .object ? c.members.count : c.elements.count }

    /// Inserts `text` (a member or an element, made for the container's child indent) as the last child.
    static func insert(_ bytes: [UInt8], into c: JNode, text: String, unit: String) -> [UInt8] {
        var b = bytes
        let n = childCount(c)
        if n == 0 {
            let ci = childIndent(bytes, c, unit: unit)
            b.insert(contentsOf: Array(("\n" + ci + text).utf8), at: c.start + 1)
        } else {
            let gap = bytes[(c.start + 1)..<childStart(c, 0)]
            let multiline = gap.contains(0x0A)
            let sep = multiline ? "\n" + childIndent(bytes, c, unit: unit) : " "
            b.insert(contentsOf: Array(("," + sep + text).utf8), at: childEnd(c, n - 1))
        }
        return b
    }

    /// Removes child `k` with the separator that `insert` would have added.
    static func remove(_ bytes: [UInt8], child k: Int, of c: JNode) -> [UInt8] {
        var b = bytes
        let n = childCount(c)
        let range: Range<Int>
        if n == 1 { range = (c.start + 1)..<childEnd(c, 0) }
        else if k == n - 1 { range = childEnd(c, k - 1)..<childEnd(c, k) }
        else { range = childStart(c, k)..<childStart(c, k + 1) }
        b.removeSubrange(range)
        return b
    }

    static func lineIndent(_ bytes: [UInt8], _ pos: Int) -> String {
        var s = pos
        while s > 0 && bytes[s - 1] != 0x0A { s -= 1 }
        var e = s
        while e < bytes.count && (bytes[e] == 0x20 || bytes[e] == 0x09) { e += 1 }
        return String(decoding: bytes[s..<e], as: UTF8.self)
    }

    static func childIndent(_ bytes: [UInt8], _ c: JNode, unit: String) -> String {
        if childCount(c) > 0 {
            let gap = Array(bytes[(c.start + 1)..<childStart(c, 0)])
            if let nl = gap.lastIndex(of: 0x0A) {
                return String(decoding: gap[(nl + 1)...].filter { $0 == 0x20 || $0 == 0x09 }, as: UTF8.self)
            }
        }
        return lineIndent(bytes, c.start) + unit
    }

    /// The smallest indent of the file (spaces or one tab); two spaces when the file has no indented line.
    static func indentUnit(_ bytes: [UInt8]) -> String {
        var best: String?
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A {
                var j = i + 1
                while j < bytes.count && (bytes[j] == 0x20 || bytes[j] == 0x09) { j += 1 }
                if j > i + 1, j < bytes.count, bytes[j] != 0x0A {
                    let ws = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                    if ws.hasPrefix("\t") { return "\t" }
                    if best == nil || ws.count < best!.count { best = ws }
                }
            }
            i += 1
        }
        return best ?? "  "
    }
}
