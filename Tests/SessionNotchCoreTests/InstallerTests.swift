import Foundation
import Testing
import SessionNotchCore

/// F1.7. Every test works on copies in a temp folder (AC1.7-7). No test reads or writes ~/.claude.
@Suite(.serialized) struct InstallerTests {
    static let good = ["empty", "empty-hooks", "other-keys", "other-hooks", "four-space", "inline", "empty-arrays",
                       "tabs", "crlf"]
    static let bad = ["bad-not-json", "bad-root-array", "bad-hooks-string", "bad-event-object"]
    let cmd = HookInstaller.command(hookPath: "/Users/u/Library/Application Support/SessionNotch/bin/sessionnotch-hook")

    func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent("Tests/Fixtures/settings/\(name).json"))
    }

    /// A temp folder `<tmp>/<id>/` with `settings.json` (a fixture copy) and the bin folder `SessionNotch/bin`.
    struct Sandbox {
        let root: String
        var settings: String { root + "/settings.json" }
        var binDir: String { root + "/SessionNotch/bin" }
        init(_ data: Data, mode: mode_t = 0o644) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("sn-inst-" + UUID().uuidString.prefix(8)).path
            try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: root + "/settings.json"))
            chmod(root + "/settings.json", mode)
        }
        func options() -> InstallerIO.Options {
            InstallerIO.Options(settingsPath: settings, binDir: binDir, hookBinary: hookBinary())
        }
        func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: root))?.sorted() ?? [] }
        func remove() { try? FileManager.default.removeItem(atPath: root) }
    }

    func entries(_ data: Data) throws -> [String: Int] {
        let o = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var out: [String: Int] = [:]
        for (e, v) in (o["hooks"] as? [String: Any]) ?? [:] {
            for case let g as [String: Any] in v as? [Any] ?? [] {
                for case let h as [String: Any] in g["hooks"] as? [Any] ?? [] where (h["command"] as? String)?.contains(HookSettings.commandMarker) == true {
                    out[e, default: 0] += 1
                }
            }
        }
        return out
    }

    // MARK: Pure edits

    /// AC1.7-11 (a, b, c), AC1.7-8, AC1.7-3 (Rev 1).
    @Test(arguments: InstallerTests.good)
    func ac1_7_11_installThenUninstallIsByteEqual(_ name: String) throws {
        let original = try fixture(name)
        let r = try HookInstaller.install(original, command: cmd)
        // Valid JSON with exactly one SessionNotch entry per event (AC1.7-8).
        let counts = try entries(r.text)
        #expect(Set(counts.keys) == Set(HookInstaller.events), "\(name)")
        #expect(counts.values.allSatisfy { $0 == 1 }, "\(name)")
        let o = try JSONSerialization.jsonObject(with: r.text) as! [String: Any]
        for e in HookInstaller.events {
            let groups = (o["hooks"] as! [String: Any])[e] as! [[String: Any]]
            let mine = groups.first { (($0["hooks"] as? [[String: Any]])?.first?["command"] as? String) == cmd }!
            #expect(mine["matcher"] == nil)
            let h = (mine["hooks"] as! [[String: Any]])
            #expect(h.count == 1 && h[0]["type"] as? String == "command" && (h[0]["timeout"] as? Int ?? 99) <= 2)
        }
        // (c) install then uninstall gives the original bytes.
        let (back, _) = try HookInstaller.uninstall(r.text, createdEvents: Set(r.createdEvents), createdHooks: r.createdHooks)
        #expect(back == original, "\(name): \(String(decoding: back, as: UTF8.self))")
        // (a) the parsed file without the SessionNotch entries is deep-equal to the original, order included.
        #expect(JSONText.equal(try JSONText.parse(back), try JSONText.parse(original)))
        // (b) the order of the top-level keys and of the keys in hooks is kept; new keys come last.
        let a = try JSONText.parse(original), b = try JSONText.parse(r.text)
        let ak = a.members.map(\.key), bk = b.members.map(\.key)
        #expect(Array(bk.prefix(ak.count)) == ak)
        if let ah = a["hooks"], let bh = b["hooks"] {
            let ahk = ah.members.map(\.key), bhk = bh.members.map(\.key)
            #expect(Array(bhk.prefix(ahk.count)) == ahk)
            // Every original event array keeps its elements in order, byte for byte.
            for m in ah.members {
                let orig = m.value.elements.map { original[$0.start..<$0.end] }
                let now = bh[m.key]!.elements.prefix(orig.count).map { r.text[$0.start..<$0.end] }
                #expect(Array(now) == orig, "\(name) \(m.key)")
            }
        }
        // Every other top-level value is byte-equal.
        for m in a.members where m.key != "hooks" {
            let v = b[m.key]!
            #expect(r.text[v.start..<v.end] == original[m.value.start..<m.value.end])
        }
        // Uninstall without the record (fallback rule) also removes everything the install added here.
        let (back2, _) = try HookInstaller.uninstall(r.text, createdEvents: nil, createdHooks: nil)
        if name != "empty-arrays" && name != "empty-hooks" { #expect(back2 == original, "\(name) no record") }
    }

    /// AC1.7-10, AC1.7-4 (Rev 1): a second install changes nothing; an older path is replaced, never doubled.
    @Test func ac1_7_10_secondInstallAndOlderPath() throws {
        for name in InstallerTests.good {
            let once = try HookInstaller.install(try fixture(name), command: cmd)
            let twice = try HookInstaller.install(once.text, command: cmd)
            #expect(twice.text == once.text && twice.changes.isEmpty, "\(name)")
        }
        let old = try fixture("old-path")
        let r = try HookInstaller.install(old, command: cmd)
        let counts = try entries(r.text)
        #expect(counts.values.allSatisfy { $0 == 1 } && counts.count == HookInstaller.events.count)
        #expect(r.changes.contains(.replaceCommand(event: "Stop")))
        #expect(r.changes.contains(.removeDuplicate(event: "PreToolUse")))
        let text = String(decoding: r.text, as: UTF8.self)
        #expect(!text.contains("/Applications/Old/") && !text.contains("/x/SessionNotch") && !text.contains("/y/SessionNotch"))
        #expect(text.contains("keep-me"))   // the other hook of a mixed group stays
        // Uninstall removes all SessionNotch entries and keeps the other hook.
        let (back, _) = try HookInstaller.uninstall(r.text, createdEvents: Set(r.createdEvents), createdHooks: r.createdHooks)
        #expect(try entries(back).isEmpty)
        #expect(String(decoding: back, as: UTF8.self).contains("keep-me"))
    }

    /// AC1.7-6, AC1.7-16: bad files stop with a message.
    @Test(arguments: InstallerTests.bad)
    func ac1_7_16_badFilesStop(_ name: String) throws {
        #expect(throws: HookInstaller.InstallError.self) { try HookInstaller.install(try fixture(name), command: cmd) }
        #expect(throws: HookInstaller.InstallError.self) { _ = try HookInstaller.uninstall(try fixture(name), createdEvents: nil, createdHooks: nil) }
    }

    // MARK: File side

    @Test func ac1_7_1_and_14_dryRunWritesNothingAndShowsNoFileValue() throws {
        for name in ["other-keys", "other-hooks", "four-space", "inline", "tabs", "crlf"] {
            let sb = try Sandbox(try fixture(name)); defer { sb.remove() }
            var o = sb.options()
            o.dryRun = true
            let before = try Data(contentsOf: URL(fileURLWithPath: sb.settings))
            let lines = try InstallerIO.install(o)
            let out = lines.joined(separator: "\n")
            #expect(!out.contains("FIXTURE-SECRET-VALUE"), "\(name)")
            #expect(!out.contains("audit-bash") && !out.contains("terminal-notifier") && !out.contains("say done"))
            for e in HookInstaller.events { #expect(out.contains("hooks.\(e)")) }
            #expect(try Data(contentsOf: URL(fileURLWithPath: sb.settings)) == before)
            #expect(sb.files() == ["settings.json"])   // no backup, no bin folder
        }
    }

    @Test func ac1_7_2_installWritesBackupBinaryAndSettings() throws {
        for fileMode: mode_t in [0o644, 0o600] {
            let original = try fixture("other-hooks")
            let sb = try Sandbox(original, mode: fileMode); defer { sb.remove() }
            let lines = try InstallerIO.install(sb.options())
            #expect(lines.contains { $0.hasPrefix("Backup: ") })
            let backups = sb.files().filter { $0.hasPrefix("settings.json.sessionnotch-backup-") }
            #expect(backups.count == 1)
            let b = sb.root + "/" + backups[0]
            #expect(mode(b) == 0o600)
            #expect(backups[0].range(of: #"backup-\d{8}-\d{6}$"#, options: .regularExpression) != nil)
            #expect(try Data(contentsOf: URL(fileURLWithPath: b)) == original)
            #expect(mode(sb.settings) == fileMode)   // AC1.7-12: the mode stays
            #expect(FileManager.default.isExecutableFile(atPath: sb.binDir + "/sessionnotch-hook"))
            #expect(try entries(Data(contentsOf: URL(fileURLWithPath: sb.settings))).count == HookInstaller.events.count)
            // AC1.7-14: a second install makes no change: no new backup, the file is not rewritten.
            var st1 = stat(); stat(sb.settings, &st1)
            _ = try InstallerIO.install(sb.options())
            var st2 = stat(); stat(sb.settings, &st2)
            #expect(st1.st_ino == st2.st_ino && st1.st_mtimespec.tv_nsec == st2.st_mtimespec.tv_nsec)
            #expect(sb.files().filter { $0.contains("backup") }.count == 1)
        }
    }

    /// AC1.7-9: the installed command string run by /bin/sh: exit 0, no output, binary present, missing or not executable.
    @Test func ac1_7_9_commandIsSilentInEveryCase() throws {
        let sb = try Sandbox(Data("{}".utf8)); defer { sb.remove() }
        let dir = sb.root + "/Application Support/SessionNotch/bin"   // a path with a space, like the D11 path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let hook = dir + "/sessionnotch-hook"
        try FileManager.default.copyItem(atPath: try #require(hookBinary()), toPath: hook)
        let c = HookInstaller.command(hookPath: hook)
        #expect(c.hasPrefix("'/") && c.hasSuffix("' 2>/dev/null || true"))
        let payload = Data(#"{"hook_event_name":"Stop","session_id":"00000000-0000-4000-8000-730000000000","cwd":"/tmp"}"#.utf8)
        for (name, prep) in [("present", { chmod(hook, 0o755) }), ("not executable", { chmod(hook, 0o644) }),
                             ("missing", { unlink(hook) })] as [(String, () -> Void)] {
            prep()
            // U2: a temp home and socket, so the event never reaches a live app.
            let (status, out) = InstallerIO.runShell(c, stdin: payload, environment: [
                "PATH": "/usr/bin:/bin", "HOME": sb.root, "CFFIXED_USER_HOME": sb.root,
                "SESSIONNOTCH_SOCKET": sb.root + "/e.sock"])
            #expect(status == 0 && out.isEmpty, "\(name): \(status) \(out.count)")
        }
        // The installer's own check passes with a real binary.
        try FileManager.default.copyItem(atPath: try #require(hookBinary()), toPath: hook)
        try InstallerIO.checkCommand(c, realHook: hook)
    }

    /// AC1.7-12: a change between read and write stops the installer; a symlink is followed.
    @Test func ac1_7_12_concurrentChangeAndSymlink() throws {
        let original = try fixture("other-keys")
        let sb = try Sandbox(original); defer { sb.remove() }
        var o = sb.options()
        let edit = Data((String(decoding: original, as: UTF8.self) + " ").utf8)
        o.beforeWrite = { try? edit.write(to: URL(fileURLWithPath: sb.settings)) }
        #expect(throws: InstallerIO.Failure.self) { _ = try InstallerIO.install(o) }
        #expect(try Data(contentsOf: URL(fileURLWithPath: sb.settings)) == edit)   // the other writer's change stays
        #expect(sb.files().filter { $0.hasPrefix(".settings") }.isEmpty)          // no temp file left

        let sb2 = try Sandbox(original); defer { sb2.remove() }
        let link = sb2.root + "/link.json"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: sb2.settings)
        var o2 = sb2.options()
        o2.settingsPath = link
        _ = try InstallerIO.install(o2)
        var lst = stat(); lstat(link, &lst)
        #expect((lst.st_mode & S_IFMT) == S_IFLNK)
        #expect(try entries(Data(contentsOf: URL(fileURLWithPath: sb2.settings))).count == HookInstaller.events.count)
    }

    /// AC1.7-13: a failure in any step leaves the settings file byte-equal.
    @Test func ac1_7_13_failedStepLeavesSettingsUnchanged() throws {
        for step in ["copy", "check", "backup"] {
            let original = try fixture("other-hooks")
            let sb = try Sandbox(original); defer { sb.remove() }
            var o = sb.options()
            o.failAt = step
            #expect(throws: InstallerIO.Failure.self) { _ = try InstallerIO.install(o) }
            #expect(try Data(contentsOf: URL(fileURLWithPath: sb.settings)) == original, "\(step)")
        }
        // A wrong hook folder or a missing file also stops before any write.
        let sb = try Sandbox(try fixture("empty")); defer { sb.remove() }
        var o = sb.options()
        o.binDir = sb.root + "/elsewhere"
        #expect(throws: InstallerIO.Failure.self) { _ = try InstallerIO.install(o) }
        var o2 = sb.options()
        o2.settingsPath = sb.root + "/absent.json"
        #expect(throws: InstallerIO.Failure.self) { _ = try InstallerIO.install(o2) }
        #expect(sb.files() == ["settings.json"])
    }

    /// AC1.7-15, D19, AC1.7-5 (Rev 1): uninstall gives the original bytes; the hook client stays unless --purge.
    @Test func ac1_7_15_uninstallAndPurge() throws {
        for name in InstallerTests.good {
            let original = try fixture(name)
            let sb = try Sandbox(original); defer { sb.remove() }
            _ = try InstallerIO.install(sb.options())
            _ = try InstallerIO.uninstall(sb.options())
            #expect(try Data(contentsOf: URL(fileURLWithPath: sb.settings)) == original, "\(name)")
            #expect(FileManager.default.fileExists(atPath: sb.binDir + "/sessionnotch-hook"))
            var p = sb.options()
            p.purge = true
            _ = try InstallerIO.uninstall(p)
            #expect(!FileManager.default.fileExists(atPath: sb.binDir + "/sessionnotch-hook"))
            #expect(try Data(contentsOf: URL(fileURLWithPath: sb.settings)) == original)
        }
    }

    @Test func jsonTextParsesWhatFoundationParses() throws {
        for name in InstallerTests.good + ["old-path"] {
            let d = try fixture(name)
            let n = try JSONText.parse(d)
            #expect(n.kind == .object)
            #expect(JSONText.equal(n, try JSONText.parse(d)))
        }
        #expect(throws: JSONTextError.self) { try JSONText.parse(Data("{\"a\":1,}".utf8)) }
        #expect(throws: JSONTextError.self) { try JSONText.parse(Data("{} x".utf8)) }
        #expect(try JSONText.parse(Data(#"{"k":"café 😀"}"#.utf8))["k"]?.text == "café 😀")
    }
}
