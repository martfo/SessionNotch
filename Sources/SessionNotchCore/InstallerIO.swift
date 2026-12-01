import Foundation

/// The file side of the hook installer (F1.7). The app's `--install-hooks` and `--uninstall-hooks` call this.
/// The tests call it with copies in a temp folder only (AC1.7-7).
public enum InstallerIO {
    public static let hookFileName = "sessionnotch-hook"
    public static let recordFileName = "install-record.json"

    public struct Options {
        public var settingsPath: String
        public var binDir: String
        public var hookBinary: String?
        public var dryRun = false
        public var purge = false
        /// Test seam: runs between the read and the write (AC1.7-12 race test).
        public var beforeWrite: (() -> Void)?
        /// Test seam: makes a step fail (AC1.7-13): "copy", "check", "backup".
        public var failAt: String?
        public init(settingsPath: String, binDir: String, hookBinary: String? = nil) {
            self.settingsPath = settingsPath; self.binDir = binDir; self.hookBinary = hookBinary
        }
    }

    public struct Failure: Error, CustomStringConvertible { public let description: String }

    struct Record: Codable {
        var version = 1
        var settings: String
        var createdEvents: [String]
        var createdHooks: Bool
    }

    /// Returns the lines to print. Throws `Failure` with a message; then nothing in the settings file changed.
    public static func install(_ o: Options) throws -> [String] {
        let binDir = (o.binDir as NSString).standardizingPath
        guard (binDir + "/" + hookFileName).contains(HookSettings.commandMarker) else {
            throw Failure(description: "the hook folder must end with /SessionNotch/bin (it is \(binDir))")
        }
        let target = try settingsTarget(o.settingsPath)
        let (original, st) = try readSettings(target)
        let hookPath = binDir + "/" + hookFileName
        let command = HookInstaller.command(hookPath: hookPath)
        let result: HookInstaller.InstallResult
        do { result = try HookInstaller.install(original, command: command) }
        catch { throw Failure(description: "\(error)") }

        var out = ["Settings file: \(target)", "Hook client: \(hookPath)"]
        if o.dryRun {
            out.insert("Dry run: nothing is written.", at: 0)
            out += result.changes.isEmpty ? ["No change: the SessionNotch entries are in place."]
                                          : result.changes.map { "Would \($0)" }
            out.append("Would copy the hook client to \(hookPath).")
            if !result.changes.isEmpty { out.append("Would write a backup beside the settings file first.") }
            return out
        }

        // AC1.7-13: hook client (temp name, rename), check, backup, settings.
        guard let source = o.hookBinary ?? defaultHookBinary() else {
            throw Failure(description: "the hook client binary was not found; give --hook-binary <path>")
        }
        if o.failAt == "copy" { throw Failure(description: "test failure at copy") }
        try copyHook(from: source, toDir: binDir)
        if o.failAt == "check" { throw Failure(description: "test failure at check") }
        try checkCommand(command, realHook: hookPath)
        if result.changes.isEmpty {
            out.append("No change: the SessionNotch entries are in place. The settings file was not written.")
            return out
        }
        if o.failAt == "backup" { throw Failure(description: "test failure at backup") }
        let backup = try writeBackup(original, beside: target)
        o.beforeWrite?()
        try writeSettings(result.text, to: target, expect: original, stat: st)
        var rec = (try? readRecord(binDir)) ?? Record(settings: target, createdEvents: [], createdHooks: false)
        if rec.settings != target { rec = Record(settings: target, createdEvents: [], createdHooks: false) }
        rec.createdEvents = Array(Set(rec.createdEvents).union(result.createdEvents)).sorted()
        rec.createdHooks = rec.createdHooks || result.createdHooks
        try writeRecord(rec, binDir)
        out += result.changes.map { "Did \($0)" }
        out.append("Backup: \(backup)")
        out.append("Hooks written. The menu shows \"Hooks live\" after the first event from a session.")
        return out
    }

    public static func uninstall(_ o: Options) throws -> [String] {
        let binDir = (o.binDir as NSString).standardizingPath
        let target = try settingsTarget(o.settingsPath)
        let (original, st) = try readSettings(target)
        let rec = (try? readRecord(binDir)).flatMap { $0.settings == target ? $0 : nil }
        let (text, touched): (Data, [String])
        do {
            (text, touched) = try HookInstaller.uninstall(original, createdEvents: rec.map { Set($0.createdEvents) },
                                                          createdHooks: rec?.createdHooks)
        } catch { throw Failure(description: "\(error)") }
        var out = ["Settings file: \(target)"]
        if o.dryRun {
            out.insert("Dry run: nothing is written.", at: 0)
            out += touched.isEmpty ? ["No SessionNotch entry found."] : touched.map { "Would remove the SessionNotch entry in hooks.\($0)" }
            return out
        }
        if text != original {
            let backup = try writeBackup(original, beside: target)
            o.beforeWrite?()
            try writeSettings(text, to: target, expect: original, stat: st)
            out += touched.map { "Removed the SessionNotch entry in hooks.\($0)" }
            out.append("Backup: \(backup)")
        } else {
            out.append("No SessionNotch entry found. The settings file was not written.")
        }
        unlink(binDir + "/" + recordFileName)
        if o.purge {
            unlink(binDir + "/" + hookFileName)
            out.append("Removed the hook client.")
        } else {
            out.append("The hook client stays at \(binDir)/\(hookFileName) (a running session can still call it). Use --purge to remove it.")
        }
        return out
    }

    // MARK: - Steps

    /// AC1.7-12: a symlink is followed to its target. The file must exist (AC1.7-16).
    static func settingsTarget(_ path: String) throws -> String {
        guard FileManager.default.fileExists(atPath: path) else {
            throw Failure(description: "the settings file does not exist: \(path)")
        }
        guard let r = realpath(path, nil) else { throw Failure(description: "cannot resolve \(path)") }
        defer { free(r) }
        return String(cString: r)
    }

    static func readSettings(_ path: String) throws -> (Data, stat) {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw Failure(description: "the settings file is not a regular file: \(path)")
        }
        guard let d = FileManager.default.contents(atPath: path) else { throw Failure(description: "cannot read \(path)") }
        return (d, st)
    }

    static func defaultHookBinary() -> String? {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidates = [
            exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/\(hookFileName)").path,
            exe.deletingLastPathComponent().appendingPathComponent(hookFileName).path,
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func copyHook(from source: String, toDir dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard let data = FileManager.default.contents(atPath: source) else { throw Failure(description: "cannot read \(source)") }
        let tmp = dir + "/.\(hookFileName).\(getpid()).tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o755]),
              rename(tmp, dir + "/" + hookFileName) == 0 else {
            unlink(tmp)
            throw Failure(description: "cannot write the hook client to \(dir)")
        }
    }

    /// AC1.7-9: `/bin/sh -c <command>` exits 0 with no output when the binary is present, missing or not executable.
    /// The three cases run against a copy in a temp folder whose path holds a space; then the real command runs.
    public static func checkCommand(_ command: String, realHook: String) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("SessionNotch check \(getpid())").path
        try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fake = base + "/bin/" + hookFileName
        try? FileManager.default.createDirectory(atPath: base + "/bin", withIntermediateDirectories: true)
        let fakeCommand = HookInstaller.command(hookPath: fake)
        try? FileManager.default.copyItem(atPath: realHook, toPath: fake)
        let cases: [(String, () -> Void, String)] = [
            ("binary present", { chmod(fake, 0o755) }, fakeCommand),
            ("binary not executable", { chmod(fake, 0o644) }, fakeCommand),
            ("binary missing", { unlink(fake) }, fakeCommand),
            ("installed command", {}, command),
        ]
        for (name, prepare, cmd) in cases {
            prepare()
            let (status, output) = runShell(cmd, stdin: Data("{}".utf8))
            guard status == 0, output.isEmpty else {
                throw Failure(description: "the hook command check failed (\(name)): exit \(status), \(output.count) bytes of output")
            }
        }
    }

    public static func runShell(_ command: String, stdin: Data, environment: [String: String]? = nil) -> (Int32, Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        if let environment { p.environment = environment }
        p.arguments = ["-c", command]
        let i = Pipe(), o = Pipe()
        p.standardInput = i
        p.standardOutput = o
        p.standardError = o
        do { try p.run() } catch { return (-1, Data()) }
        try? i.fileHandleForWriting.write(contentsOf: stdin)
        try? i.fileHandleForWriting.close()
        let out = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    /// AC1.7-14: mode 0600, a timestamp to the second, never replaces a file.
    static func writeBackup(_ data: Data, beside target: String) throws -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        for n in 0..<100 {
            let path = target + ".sessionnotch-backup-" + stamp + (n == 0 ? "" : "-\(n)")
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            if fd < 0 { if errno == EEXIST { continue }; break }
            let ok = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) == $0.count } && fsync(fd) == 0
            close(fd)
            if ok { return path }
            unlink(path)
            break
        }
        throw Failure(description: "cannot write the backup beside \(target)")
    }

    /// AC1.7-12: stops when the file changed since the read; temp file in the same folder, atomic rename, same mode.
    static func writeSettings(_ data: Data, to target: String, expect original: Data, stat before: stat) throws {
        var now = stat()
        guard stat(target, &now) == 0, now.st_size == before.st_size,
              now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              FileManager.default.contents(atPath: target) == original else {
            throw Failure(description: "the settings file changed while the installer ran; nothing was written. Run the command again.")
        }
        let tmp = (target as NSString).deletingLastPathComponent + "/.\((target as NSString).lastPathComponent).sessionnotch.\(getpid()).tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure(description: "cannot write a temp file beside \(target)") }
        let ok = fchmod(fd, before.st_mode & 0o7777) == 0 &&
            data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) == $0.count } && fsync(fd) == 0
        close(fd)
        guard ok, rename(tmp, target) == 0 else {
            unlink(tmp)
            throw Failure(description: "cannot replace \(target)")
        }
    }

    static func readRecord(_ binDir: String) throws -> Record {
        try JSONDecoder().decode(Record.self, from: Data(contentsOf: URL(fileURLWithPath: binDir + "/" + recordFileName)))
    }

    static func writeRecord(_ r: Record, _ binDir: String) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let path = binDir + "/" + recordFileName
        try enc.encode(r).write(to: URL(fileURLWithPath: path), options: .atomic)
        chmod(path, 0o600)
    }
}
