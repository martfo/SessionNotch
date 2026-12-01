import Foundation
import SessionNotchCore

/// `SessionNotch --install-hooks [--dry-run] [--settings <file>] [--bin-dir <folder>] [--hook-binary <file>]`
/// `SessionNotch --uninstall-hooks [--dry-run] [--purge] [--settings <file>] [--bin-dir <folder>]`
///
/// Defaults: `~/.claude/settings.json` and `~/Library/Application Support/SessionNotch/bin` (D11, D12). The real
/// Run it with --dry-run first. Exit 0 on success, 1 with a message.
enum InstallerCommand {
    static func run(options: Options) -> Int32 {
        var o = InstallerIO.Options(
            settingsPath: options.values["--settings"] ?? (NSHomeDirectory() as NSString).appendingPathComponent(".claude/settings.json"),
            binDir: options.values["--bin-dir"] ?? SocketPaths.defaultDirectory.appendingPathComponent("bin").path,
            hookBinary: options.values["--hook-binary"])
        o.dryRun = options.has("--dry-run")
        o.purge = options.has("--purge")
        do {
            let lines = options.has("--install-hooks") ? try InstallerIO.install(o) : try InstallerIO.uninstall(o)
            for l in lines { print(l) }
            return 0
        } catch {
            FileHandle.standardError.write(Data("SessionNotch: \(error)\n".utf8))
            return 1
        }
    }
}
