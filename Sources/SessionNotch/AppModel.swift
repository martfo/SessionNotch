import AppKit
import Combine
import SessionNotchCore

/// Holds the session store for the UI. All mutation happens on the main thread.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published fileprivate(set) var waitsCount = 0
    @Published fileprivate(set) var worksCount = 0
    @Published fileprivate(set) var doneCount = 0
    @Published fileprivate(set) var unknownCount = 0
    /// The sum of "waits" entries of all rows (AC1.5-1). The value at start is the baseline (AC1.6-5).
    private(set) var waitEntriesTotal = 0
    /// Rises when the pill must pulse. Entries within `pulseGap` of the last pulse share it, so a burst of
    /// sessions that start to wait gives one pulse, not a running animation (AC1.5-1, AC1.8-9).
    @Published private(set) var pulseToken = 0
    static let pulseGap: TimeInterval = 2
    private var lastPulseMono: TimeInterval = -.infinity
    @Published var expanded = false {
        didSet { if expanded != oldValue { if expanded { publishRows() }; updateAgeTimer() } }
    }
    /// Only the menu item saves this setting (`setHideNamesFromMenu`). `--hide-names` and the UI self-test change it
    /// for this run only, so a screenshot run never changes the user's setting.
    @Published var hideNames: Bool
    /// U5, U6: what the list shows. Only the menu items save it.
    @Published private(set) var filter = ListFilter(
        showDone: UserDefaults.standard.bool(forKey: "showDone"),
        showOutsideDesktop: UserDefaults.standard.bool(forKey: "showOutsideDesktop"))
    /// S-3, S-12, Rev 2: where the panel sits. Read with fallbacks; saved only by the user's own action (S-8).
    @Published private(set) var panelSettings = PanelSettings.read(
        position: UserDefaults.standard.string(forKey: "position"),
        alignment: UserDefaults.standard.string(forKey: "alignment"),
        displayID: UserDefaults.standard.object(forKey: "displayID") as? Int)
    /// S-7: the panel's "⋯" button shows the same menu as the menu bar item. Set by the app delegate.
    var showMenu: (() -> Void)?
    /// Opens the Settings window. Set by the app delegate.
    var openSettings: (() -> Void)?

    func setPanelSettingsFromUser(_ s: PanelSettings) {
        panelSettings = s
        let d = UserDefaults.standard
        d.set(s.position.rawValue, forKey: "position")
        d.set(s.alignment.rawValue, forKey: "alignment")
        if let id = s.displayID { d.set(Int(id), forKey: "displayID") } else { d.removeObject(forKey: "displayID") }
    }

    /// `--position`, `--align` and the UI self-test: for this run only, never saved (S-22).
    func setPanelSettingsForRun(_ s: PanelSettings) { panelSettings = s }

    /// Rev 2, change 4: position, display and list switches go back to their defaults. Hide names stays.
    func resetToDefaults() {
        setPanelSettingsFromUser(.defaults)
        setShowDoneFromMenu(false)
        setShowOutsideDesktopFromMenu(false)
    }

    /// U8: the capture exclusion is lifted until this time (mono). Never saved: every start is excluded.
    @Published private(set) var captureAllowedUntil: TimeInterval?
    nonisolated static let captureAllowFor: TimeInterval = 60
    /// The clock that the row texts use. It moves only while the list is open, and only when an age string
    /// changes (AC1.3-15).
    @Published private(set) var displayNow = Now.system()
    /// Keys whose open call failed in the last 3 s (AC1.4-6).
    @Published private(set) var couldNotOpen: Set<String> = []
    @Published var serverStatus = "not started"
    @Published private(set) var hooksInstalled: Bool?

    let startWall = Date()
    private let startMono = ProcessInfo.processInfo.systemUptime
    private(set) var lastHookEventWall: Date?
    /// All rows in the store, hidden ones included (for the empty-list text).
    var rowCountAll: Int { store.count }
    var settingsPath: String = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/settings.json")

    private(set) var store = SessionStore()
    private var server: EventServer?
    private var deadlineTimer: Timer?
    private var ageTimer: Timer?

    init() {
        hideNames = UserDefaults.standard.bool(forKey: "hideNames")
    }

    /// For the UI self-test: changes the filter for this run only (never saved).
    func setFilterForRun(_ f: ListFilter) { filter = f; publish(save: false) }

    func setShowDoneFromMenu(_ on: Bool) {
        filter.showDone = on
        UserDefaults.standard.set(on, forKey: "showDone")
        publish(save: false); scheduleDeadline()
    }

    func setShowOutsideDesktopFromMenu(_ on: Bool) {
        filter.showOutsideDesktop = on
        UserDefaults.standard.set(on, forKey: "showOutsideDesktop")
        publish(save: false); scheduleDeadline()
    }

    /// U8: lifts the capture exclusion for `seconds` (60 from the menu). The panel controller follows the value.
    private var captureTimer: Timer?
    func allowCapture(for seconds: TimeInterval = AppModel.captureAllowFor) {
        captureAllowedUntil = ProcessInfo.processInfo.systemUptime + seconds
        captureTimer?.invalidate()
        captureTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureAllowedUntil = nil }
        }
    }

    func setHideNamesFromMenu(_ on: Bool) {
        hideNames = on
        UserDefaults.standard.set(on, forKey: "hideNames")
    }

    /// U4: the live instance (default data folder) drops made-up test ids. Set by main when no `--data-dir` is given.
    var rejectTestIDs = false

    // MARK: Server and events

    func startServer(socketPath: String) throws {
        let server = EventServer(socketPath: socketPath) { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        try server.start()
        self.server = server
        serverStatus = "listening"
    }

    func stopServer() { server?.stop(); server = nil }

    /// `--log-events`: print one metadata line per event to stdout (never written to a file).
    var logEvents = false

    func receive(_ event: HookEvent) {
        if logEvents {
            print("event \(event.event) key=\(event.key) tool=\(event.tool ?? "-") note=\(event.notificationType ?? "-") mode=\(event.permissionMode ?? "-")")
            fflush(stdout)
        }
        if rejectTestIDs && (HookEvent.isTestID(event.key) || HookEvent.isTestID(event.sessionID)) { return }
        lastHookEventWall = Date()
        let now = Now.system()
        var changed = store.tick(now: now)
        changed = store.apply(event, now: now) || changed
        if changed { publish() }
        scheduleDeadline()
    }

    /// One-shot timer for the next wait-limit promotion or "done" expiry. No timer runs when nothing is due.
    private func scheduleDeadline() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        let now = Now.system()
        let ds = [store.nextDeadline(), store.nextVisibilityChange(now: now, filter: filter)].compactMap { $0 }
        guard let d = ds.min() else { return }
        let delay = max(0.05, d - ProcessInfo.processInfo.systemUptime)
        deadlineTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let changed = self.store.tick(now: .system())
                self.publish(save: changed)
                self.scheduleDeadline()
            }
        }
    }

    /// Publishes the store to the view. The row list goes to SwiftUI only while the list is open (the pill needs
    /// only the counts), and each value only when it changed, so a closed panel costs little per event (AC1.8-9).
    func publish(save: Bool = true) {
        if save { snapshotChanged() }
        let now = Now.system()
        let c = store.counts(now: now, filter: filter)
        let visibleCount = c.waits + c.works + c.unknown + c.done
        rowCount = visibleCount
        if expanded || sessions.isEmpty != (visibleCount == 0) { publishRows() }
        set(\.waitsCount, c.waits)
        set(\.worksCount, c.works)
        set(\.doneCount, c.done)
        set(\.unknownCount, c.unknown)
        // U6: a hidden session outside the desktop app does not pulse.
        let total = store.sessions.values.filter { filter.showOutsideDesktop || $0.hasDesktopID }
            .reduce(0) { $0 + $1.waitEntries }
        if total > waitEntriesTotal && pulseBaselineSet {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastPulseMono >= AppModel.pulseGap { lastPulseMono = now; pulseToken += 1 }
        }
        waitEntriesTotal = total
        pulseBaselineSet = true
    }

    /// The number of rows, for the panel size. Not published: the controller reads it on layout.
    private(set) var rowCount = 0 { didSet { if rowCount != oldValue { rowCountChanged.send(rowCount) } } }
    let rowCountChanged = PassthroughSubject<Int, Never>()

    private func publishRows() {
        let sorted = store.visible(now: .system(), filter: filter)
        if sorted != sessions {
            if expanded && sorted.map(\.id) != sessions.map(\.id) { displayNow = .system() }
            sessions = sorted
        }
    }

    /// False until the first publish: restored or sample rows never pulse at start (AC1.6-5).
    private var pulseBaselineSet = false

    private func set(_ kp: ReferenceWritableKeyPath<AppModel, Int>, _ v: Int) {
        if self[keyPath: kp] != v { self[keyPath: kp] = v }
    }

    // MARK: User actions

    func hide(_ s: Session) { store.hide(s.id); publish() }
    func clearDone() { store.clearDone(); publish() }

    /// Opens the session in the Claude desktop app (D3, AC1.4-1, -4, -6).
    func open(_ session: Session) {
        guard let url = SessionLink.url(forKey: session.id) else { return }
        expanded = false
        let key = session.id
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.markCouldNotOpen(key) }
        }
    }

    func markCouldNotOpen(_ key: String) {
        couldNotOpen.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.couldNotOpen.remove(key) }
    }

    // MARK: Row text and the age clock

    func text(for s: Session) -> RowText {
        var t = RowText.make(s, now: displayNow, hideNames: hideNames)
        if couldNotOpen.contains(s.id) { t.state = "could not open" }
        return t
    }

    private func ageStrings(_ now: Now) -> [String] {
        sessions.map { RowText.make($0, now: now, hideNames: hideNames).age + RowText.make($0, now: now).state }
    }

    /// Runs only while the list is open. It moves `displayNow` only when a row's age string would change.
    private func updateAgeTimer() {
        ageTimer?.invalidate()
        ageTimer = nil
        guard expanded else { return }
        displayNow = .system()
        ageTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Now.system()
                if self.ageStrings(now) != self.ageStrings(self.displayNow) { self.displayNow = now }
            }
        }
    }

    var ageTimerRunning: Bool { ageTimer != nil }

    // MARK: Hook status (AC1.3-14, AC1.7-17)

    func refreshHooksStatus() {
        guard let data = FileManager.default.contents(atPath: settingsPath) else { hooksInstalled = false; return }
        hooksInstalled = HookSettings.containsSessionNotchEntry(data)
    }

    /// The hook line of the menu.
    var hookStatusText: String {
        if lastHookEventWall != nil { return "Hooks live" }
        if hooksInstalled == false { return "Hooks not installed" }
        if ProcessInfo.processInfo.systemUptime - startMono >= 600 { return "No hook event received" }
        return "Hooks installed, waiting for the first event"
    }

    // MARK: Snapshot (F1.6)

    private var snapshotURL: URL?
    private var schedule = SnapshotSchedule()
    private var snapshotTimer: Timer?

    func loadSnapshot(from url: URL) {
        snapshotURL = url
        store = Snapshot.read(from: url, now: .system())
        if rejectTestIDs { store.removeRows { HookEvent.isTestID($0.id) || HookEvent.isTestID($0.sessionID) } }
        publish(save: false)
        scheduleDeadline()
    }

    /// Writes now (quit, SIGTERM, SIGINT: AC1.8-2).
    func writeSnapshotNow() {
        guard let url = snapshotURL else { return }
        snapshotTimer?.invalidate()
        snapshotTimer = nil
        do { try Snapshot.write(store, to: url, now: .system()) }
        catch { NSLog("SessionNotch: snapshot write failed: \(error)") }
        schedule.wrote(at: ProcessInfo.processInfo.systemUptime)
    }

    private func snapshotChanged() {
        guard snapshotURL != nil, snapshotTimer == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let due = schedule.changed(at: now)
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: max(0.01, due - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeSnapshotNow() }
        }
    }

    // MARK: Sample data

    /// Fake sessions for `--sample`. No real session data.
    func loadSample() {
        let base = ProcessInfo.processInfo.systemUptime
        let rows: [(String, String, String?, [String], TimeInterval)] = [
            ("local_00000000-0000-4000-8000-000000000001", "/Users/demo/Work/Acme/Flows", "Fix the approval flow", ["UserPromptSubmit", "PreToolUse:AskUserQuestion"], 95),
            ("local_00000000-0000-4000-8000-000000000002", "/Users/demo/Scripts/menu-app", "Release notes", ["UserPromptSubmit", "PreToolUse:Bash"], 40),
            ("local_00000000-0000-4000-8000-000000000003", "/Users/demo/Scripts/net-monitor", nil, ["UserPromptSubmit", "Notification:elicitation_dialog"], 600),
            ("local_00000000-0000-4000-8000-000000000004", "/Users/demo/Work/Hub", "Weekly review", ["UserPromptSubmit", "Stop"], 1800),
            ("local_00000000-0000-4000-8000-000000000005", "/Users/demo/Scripts/sensor-log", "Chart the sensor data", ["UserPromptSubmit", "PostToolUse:Bash"], 300),
            ("local_00000000-0000-4000-8000-000000000006", "/Users/demo/Work/Notes", nil, ["SessionStart"], 7200),
            ("local_00000000-0000-4000-8000-000000000007", "/Users/demo/Scripts/build-tools", "Long refactor", ["UserPromptSubmit", "PostToolUse:Edit"], 900),
        ]
        for (key, cwd, title, events, age) in rows {
            for (i, name) in events.enumerated() {
                let parts = name.split(separator: ":").map(String.init)
                let isNote = parts[0] == "Notification"
                let e = HookEvent(event: parts[0], key: key, sessionID: "sample-\(key.suffix(4))", cwd: cwd,
                                  permissionMode: "default", tool: isNote ? nil : parts.count > 1 ? parts[1] : nil,
                                  notificationType: isNote ? parts[1] : nil,
                                  source: parts[0] == "SessionStart" ? "startup" : nil, title: title, ts: Double(i + 1))
                let t = base - age + Double(i)
                store.apply(e, now: Now(mono: t, wall: Date().addingTimeInterval(t - base)))
            }
        }
        // D20 (U9): one sample turn that ended with a wrap-up question.
        let qk = "local_00000000-0000-4000-8000-000000000008", qs = "sample-0008"
        for (i, (name, tool, q)) in [("UserPromptSubmit", nil, nil), ("PreToolUse", HookEvent.wrapUpTool, true),
                                    ("Stop", nil, nil)].enumerated() as EnumeratedSequence<[(String, String?, Bool?)]> {
            let t = base - 200 + Double(i)
            store.apply(HookEvent(event: name, key: qk, sessionID: qs, cwd: "/Users/demo/Scripts/site", tool: tool,
                                  title: "Plan the release", question: q, ts: Double(i + 1)),
                        now: Now(mono: t, wall: Date().addingTimeInterval(t - base)))
        }
        store.tick(now: Now(mono: base, wall: Date()))   // the silent sample row turns "unknown" (DF-3)
        publish(save: false)
    }
}
