// SessionNotch: shows Claude Code sessions in a small panel at the top centre of the screen.
//
// Flags:
//   --sample              show fake sessions; no socket, no snapshot
//   --expanded            start with the list open (for screenshots)
//   --hide-names          start with "Hide names" on (for screenshots)
//   --log-events          print one metadata line per received event to stdout
//   --allow-capture       let screen capture see the panel (screenshots of this build only)
//   --ui-self-test        run the app-level checks, print PASS/FAIL lines and quit (used by ./test.sh)
//   --print-window-info   print the panel window number and frame to stdout after start (for screenshots)
//   --data-dir <folder>   socket, snapshot and lock in this folder (tests); default ~/Library/Application Support/SessionNotch
//   --settings <file>     the Claude settings file to check for hooks; default ~/.claude/settings.json
//   --print-login-item-status   print the login item status that macOS reports and quit (reads only)
//   --install-hooks / --uninstall-hooks: see Installer.swift (no UI)
import AppKit
import ServiceManagement
import SessionNotchCore

struct Options {
    var flags: Set<String> = []
    var values: [String: String] = [:]
    static let valued: Set<String> = ["--data-dir", "--settings", "--bin-dir", "--hook-binary", "--position", "--align"]

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if Options.valued.contains(a), i + 1 < args.count { values[a] = args[i + 1]; i += 2; continue }
            flags.insert(a)
            i += 1
        }
    }
    func has(_ f: String) -> Bool { flags.contains(f) }
}

let options = Options(Array(CommandLine.arguments.dropFirst()))

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("SessionNotch: " + message + "\n").utf8))
    exit(1)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = AppModel()
    var panel: PanelController!
    var statusItem: NSStatusItem!
    let dataDir: URL
    var instanceLock: InstanceLock?
    /// W-2: the global shortcut (live instance only).
    var shortcut: GlobalShortcut?

    override init() {
        if let d = options.values["--data-dir"] {
            dataDir = URL(fileURLWithPath: d, isDirectory: true)
        } else {
            dataDir = SocketPaths.defaultDirectory
        }
        super.init()
    }

    var socketPath: String {
        options.values["--data-dir"] != nil ? dataDir.appendingPathComponent(SocketPaths.socketName).path
                                            : SocketPaths.socketPath()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)   // no Dock icon (Info.plist also sets LSUIElement)
        installSignalHandlers()
        if let s = options.values["--settings"] { model.settingsPath = s }
        if options.has("--hide-names") { model.hideNames = true }
        // S-22: `--position` and `--align` set the position for this run only; the user's setting does not change.
        if options.values["--position"] != nil || options.values["--align"] != nil {
            var s = model.panelSettings
            if let p = options.values["--position"].flatMap(PanelPosition.init(rawValue:)) { s.position = p }
            if let a = options.values["--align"].flatMap(PanelAlignment.init(rawValue:)) { s.alignment = a }
            model.setPanelSettingsForRun(s)
        }
        // W-1, W-2: only the live instance (default data folder, real sessions) alerts and owns the shortcut.
        let live = options.values["--data-dir"] == nil && !options.has("--sample") && !options.has("--ui-self-test")
        model.alertsEnabledForRun = live
        model.alerter = WaitAlerter()
        if options.has("--sample") {
            model.loadSample()
            model.serverStatus = "sample data (no socket)"
        } else {
            guard makeUnixAddress(socketPath) != nil else {
                fail("the socket path is longer than \(SocketPaths.maxPathBytes) bytes: \(socketPath)")   // AC1.1-9
            }
            do { try EventServer.prepareDirectory(dataDir.path) } catch { fail("data folder: \(error)") }
            // AC1.8-6: one instance per data folder. The second start exits 0 before it touches the socket.
            do {
                guard let lock = try InstanceLock.acquire(in: dataDir) else {
                    FileHandle.standardError.write(Data("SessionNotch: another instance runs; this one exits\n".utf8))
                    exit(0)
                }
                instanceLock = lock
            } catch { fail("lock file: \(error)") }
            model.logEvents = options.has("--log-events")
            model.rejectTestIDs = options.values["--data-dir"] == nil
            model.loadSnapshot(from: dataDir.appendingPathComponent(Snapshot.fileName))
            do { try model.startServer(socketPath: socketPath) }
            catch { fail("the socket server did not start: \(error)") }
        }
        model.refreshHooksStatus()
        panel = PanelController(model: model, allowCapture: options.has("--allow-capture"))
        panel.show()
        if options.has("--expanded") { panel.setExpanded(true) }
        setUpStatusItem()
        // L-1-8: only the live instance may register or remove the login item.
        settingsWindow = SettingsWindowController(model: model, loginItemAllowed: live)
        model.openSettings = { [weak self] in self?.settingsWindow?.show() }
        model.showMenu = { [weak self] in
            guard let menu = self?.statusItem.menu else { return }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        model.showList = { [weak self] in self?.panel.setExpanded(!(self?.model.expanded ?? false)) }
        shortcut = GlobalShortcut(action: { [weak self] in self?.model.jumpToOldestWait() })
        if live {
            model.applyShortcut = { [weak self] combo in
                guard let sc = self?.shortcut else { return nil }
                guard let combo else { sc.unregister(); return nil }
                return sc.register(combo)
            }
        }
        model.refreshShortcut()
        if options.has("--open-settings") { settingsWindow?.show() }
        if options.has("--ui-self-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in UISelfTest.run(delegate: self) }
        }
        if options.has("--print-window-info") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
                let f = panel.frame
                print("window=\(panel.windowNumber) frame=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height)) pid=\(getpid())"
                      + (settingsWindow?.contentWindow.map { $0.isVisible ? " settings=\($0.windowNumber)" : "" } ?? ""))
                fflush(stdout)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopServer()
        model.writeSnapshotNow()
    }

    /// SIGTERM and SIGINT quit through NSApp, so the socket is removed and the snapshot written (AC1.8-2).
    private var signalSources: [DispatchSourceSignal] = []
    func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
    }

    // MARK: Menu (AC1.8-10)

    private let countsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let hooksItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let hideNamesItem = NSMenuItem(title: "Hide names", action: #selector(toggleHideNames), keyEquivalent: "")
    var settingsWindow: SettingsWindowController?
    private let captureItem = NSMenuItem(title: "Allow screenshots for 60 seconds", action: #selector(allowCapture),
                                         keyEquivalent: "")

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                           accessibilityDescription: "SessionNotch")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        countsItem.isEnabled = false
        hooksItem.isEnabled = false
        menu.addItem(countsItem)
        menu.addItem(hooksItem)
        menu.addItem(.separator())
        hideNamesItem.target = self
        menu.addItem(hideNamesItem)
        captureItem.target = self
        menu.addItem(captureItem)
        menu.addItem(.separator())
        // S-1: everything else lives in the Settings window.
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit SessionNotch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refreshHooksStatus()
        countsItem.title = "\(model.waitsCount) wait · " + (model.seenWaitsCount > 0 ? "\(model.seenWaitsCount) seen · " : "")
            + "\(model.worksCount) work · \(model.unknownCount) unknown"
            + (model.filter.showDone ? " · \(model.doneCount) done" : "")
        hooksItem.title = model.hookStatusText
        hideNamesItem.state = model.hideNames ? .on : .off
        captureItem.state = model.captureAllowedUntil != nil ? .on : .off
    }

    @objc func toggleHideNames() { model.setHideNamesFromMenu(!model.hideNames) }
    @objc func clearDone() { model.clearDone() }
    @objc func openSettings() { settingsWindow?.show() }
    @objc func allowCapture() { model.allowCapture() }
}

/// `--replay <wire.jsonl>`: applies wire lines through the pure reducer (client ts as the clock) and prints
/// `key state folder title` per row, sorted by key. Used by the load test (AC1.8-9). No UI, no socket.
if let i = CommandLine.arguments.firstIndex(of: "--replay"), i + 1 < CommandLine.arguments.count {
    guard let text = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) else { fail("cannot read the file") }
    var store = SessionStore()
    for line in text.split(separator: "\n") {
        guard let e = HookEvent.decodeLine(Data(line.utf8)) else { continue }
        let now = Now(mono: e.ts, wall: Date(timeIntervalSince1970: e.ts))
        store.tick(now: now)
        store.apply(e, now: now)
    }
    for s in store.sessions.values.sorted(by: { $0.id < $1.id }) {
        print("\(s.id) \(s.state.rawValue) \(s.folderName) \(s.title ?? "-")")
    }
    exit(0)
}

/// `--print-login-item-status`: prints the status that macOS reports for this app's login item and quits (L-1-9).
/// It only reads; it never registers or removes the item. No UI, no socket.
if options.has("--print-login-item-status") {
    let s = MainActor.assumeIsolated { LoginItemMonitor.describe(SMAppService.mainApp.status) }
    print("login item status: \(s)")
    exit(0)
}

if options.has("--install-hooks") || options.has("--uninstall-hooks") {
    exit(InstallerCommand.run(options: options))
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
