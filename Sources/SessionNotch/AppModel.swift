import AppKit
import Combine
import SessionNotchCore

/// Holds the session store for the UI. All mutation happens on the main thread.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    /// W-4-3: the visible waits the user has not visited. `seenWaitsCount` holds the visited ones.
    @Published fileprivate(set) var waitsCount = 0
    @Published fileprivate(set) var seenWaitsCount = 0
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
        didSet { if expanded != oldValue { if expanded { publishRows() }; updateAgeTimer(); scheduleDeadline() } }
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
    /// W-1 to W-3: alerts, the long-wait colour and the shortcut. Saved only by the user's own action.
    @Published private(set) var waitSettings = WaitSettings.read(
        alertOn: UserDefaults.standard.object(forKey: "alertOn") as? Bool,
        alertAfterMin: UserDefaults.standard.object(forKey: "alertAfterMin") as? Int,
        sound: UserDefaults.standard.object(forKey: "alertSound") as? Bool,
        notification: UserDefaults.standard.object(forKey: "alertNotification") as? Bool,
        longWaitAfterMin: UserDefaults.standard.object(forKey: "longWaitAfterMin") as? Int,
        shortcutOn: UserDefaults.standard.object(forKey: "shortcutOn") as? Bool,
        possibleQuestionAsWait: UserDefaults.standard.object(forKey: "possibleQuestionAsWait") as? Bool)
    /// W-1: plays the sound and posts the notification. Set by the app delegate; nil in the core tests.
    var alerter: WaitAlerter?
    /// W-1: the wait start already alerted, per row key, so each wait alerts once.
    private var alerted: [String: TimeInterval] = [:]
    /// W-1: false in sample, self-test and probe runs, so they never make a sound.
    var alertsEnabledForRun = true
    /// W-2: called when the shortcut finds no waiting session to open (the delegate opens the list).
    var showList: (() -> Void)?

    func setWaitSettingsFromUser(_ w: WaitSettings) {
        let old = waitSettings
        waitSettings = w
        let d = UserDefaults.standard
        d.set(w.alertOn, forKey: "alertOn")
        d.set(Int(w.alertAfter / 60), forKey: "alertAfterMin")
        d.set(w.sound, forKey: "alertSound")
        d.set(w.notification, forKey: "alertNotification")
        d.set(Int(w.longWaitAfter / 60), forKey: "longWaitAfterMin")
        d.set(w.shortcutOn, forKey: "shortcutOn")
        d.set(w.possibleQuestionAsWait, forKey: "possibleQuestionAsWait")
        if w.possibleQuestionAsWait != old.possibleQuestionAsWait { applyPossibleQuestionMode() }
        if w.notification && !old.notification { alerter?.requestNotificationPermission() }
        if w.shortcutOn != old.shortcutOn { refreshShortcut() }
        displayNow = .system()
        scheduleDeadline()
    }

    /// For the UI self-test: changes the wait settings for this run only (never saved).
    func setWaitSettingsForRun(_ w: WaitSettings) {
        let modeChanged = w.possibleQuestionAsWait != waitSettings.possibleQuestionAsWait
        waitSettings = w
        if modeChanged { applyPossibleQuestionMode() }
        scheduleDeadline()
    }

    /// D21 (U10-5): gives the store the user's switch; rows with a possible question move at once.
    private func applyPossibleQuestionMode() {
        if store.setPossibleQuestionAsWait(waitSettings.possibleQuestionAsWait, now: .system()) { publish() }
    }
    /// W-2: the key combination, saved only when the user records one in Settings.
    @Published private(set) var shortcutCombo = ShortcutCombo.read(
        keyCode: UserDefaults.standard.object(forKey: "shortcutKeyCode") as? Int,
        modifiers: UserDefaults.standard.object(forKey: "shortcutModifiers") as? Int,
        keyLabel: UserDefaults.standard.string(forKey: "shortcutKeyLabel"))
    /// W-2: the result of the last registration, for the Settings window. Nil in test runs.
    @Published private(set) var shortcutResult: GlobalShortcut.Result?
    /// W-2: registers the combination (nil removes the shortcut). Set by the delegate for the live instance only.
    var applyShortcut: ((ShortcutCombo?) -> GlobalShortcut.Result?)?

    func setShortcutComboFromUser(_ c: ShortcutCombo) {
        guard c.problem == nil else { return }
        shortcutCombo = c
        let d = UserDefaults.standard
        d.set(Int(c.keyCode), forKey: "shortcutKeyCode")
        d.set(c.modifiers.rawValue, forKey: "shortcutModifiers")
        d.set(c.keyLabel, forKey: "shortcutKeyLabel")
        refreshShortcut()
    }

    /// W-2: (re)registers the saved combination when the shortcut is on, or removes it.
    func refreshShortcut() {
        shortcutResult = applyShortcut?(waitSettings.shortcutOn ? shortcutCombo : nil)
    }

    /// W-2: while Settings records a new combination, the old one must not fire.
    func pauseShortcut() { _ = applyShortcut?(nil) }

    /// W-4: the waits the user visited, in memory only (never in the snapshot).
    private(set) var seen = SeenMarks()
    /// W-4-4: the row the shortcut or a click opened last. In memory only.
    private(set) var cyclePosition: String?

    /// W-2, W-4: opens the oldest unseen waiting session; with none left, the next row with a link in the list
    /// order; with no row that has a link, opens or closes the list (W-4-10).
    func jumpToOldestWait() {
        if let s = ShortcutCycle.next(store.visible(now: .system(), filter: filter), seen: seen, after: cyclePosition) {
            open(s)
        } else {
            showList?()
        }
    }

    /// W-1: alerts once per wait for each visible row past the limit. Several rows due at once give one alert.
    private func checkAlerts(now: Now) {
        // W-4-8: a seen wait gives no alert.
        let rows = store.visible(now: now, filter: filter).filter { !seen.isSeen($0) }
        let waiting = Set(rows.compactMap { WaitWatch.waitStart($0) != nil ? $0.id : nil })
        alerted = alerted.filter { waiting.contains($0.key) }
        let w = waitSettings
        guard w.alertOn else { return }
        let due = WaitWatch.due(rows, now: now, after: w.alertAfter, alerted: alerted)
        guard !due.isEmpty else { return }
        for s in due { alerted[s.id] = WaitWatch.waitStart(s) }
        guard alertsEnabledForRun else { return }
        let longest = rows.compactMap { WaitWatch.waited($0, now: now) }.max() ?? w.alertAfter
        let text = WaitWatch.alertText(count: waiting.count, longest: longest)
        alerter?.alert(sound: w.sound, notification: w.notification, title: text.title, body: text.body)
    }

    /// For the UI self-test: the number of rows already alerted.
    var alertedCount: Int { alerted.count }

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
        setWaitSettingsFromUser(.defaults)
        setShortcutComboFromUser(.defaults)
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
            print("event \(event.event) key=\(event.key) tool=\(event.tool ?? "-") note=\(event.notificationType ?? "-") mode=\(event.permissionMode ?? "-")"
                  + (event.textQuestion.map { " text_question=\($0)" } ?? ""))
            fflush(stdout)
        }
        if rejectTestIDs && (HookEvent.isTestID(event.key) || HookEvent.isTestID(event.sessionID)) { return }
        lastHookEventWall = Date()
        let now = Now.system()
        var changed = store.tick(now: now)
        changed = store.apply(event, now: now) || changed
        seen.end(on: event)   // W-4-9
        if changed { publish() }
        scheduleDeadline()
    }

    /// One-shot timer for the next wait-limit promotion or "done" expiry. No timer runs when nothing is due.
    private func scheduleDeadline() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        let now = Now.system()
        checkAlerts(now: now)
        let rows = store.visible(now: now, filter: filter).filter { !seen.isSeen($0) }
        let w = waitSettings
        let ds = [store.nextDeadline(), store.nextVisibilityChange(now: now, filter: filter),
                  w.alertOn ? WaitWatch.nextDue(rows, after: w.alertAfter, alerted: alerted) : nil,
                  expanded ? WaitWatch.nextLongWait(rows, now: now, after: w.longWaitAfter) : nil].compactMap { $0 }
        guard let d = ds.min() else { return }
        let delay = max(0.05, d - ProcessInfo.processInfo.systemUptime)
        deadlineTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let changed = self.store.tick(now: .system())
                self.publish(save: changed)
                if self.expanded { self.displayNow = .system() }
                self.scheduleDeadline()
            }
        }
    }

    /// Publishes the store to the view. The row list goes to SwiftUI only while the list is open (the pill needs
    /// only the counts), and each value only when it changed, so a closed panel costs little per event (AC1.8-9).
    func publish(save: Bool = true) {
        if save { snapshotChanged() }
        let now = Now.system()
        seen.prune(store.sessions.values)   // W-4-9: a mark ends with its wait
        let c = store.counts(now: now, filter: filter, seen: seen)
        let visibleCount = c.waits + c.works + c.unknown + c.done
        rowCount = visibleCount
        if expanded || sessions.isEmpty != (visibleCount == 0) { publishRows() }
        set(\.waitsCount, c.waits)
        set(\.seenWaitsCount, c.seenWaits)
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
        // W-4-2, W-4-6: the app sends the link now, so the present wait counts as visited. The app cannot see
        // whether the desktop app shows the session.
        markSeen(session)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.markCouldNotOpen(key) }
        }
    }

    /// W-4: marks the row's present wait as seen and makes it the cycle position.
    func markSeen(_ session: Session) {
        cyclePosition = session.id
        guard let row = store.sessions[session.id] else { return }
        seen.mark(row)
        publish(save: false)
        scheduleDeadline()
    }

    func markCouldNotOpen(_ key: String) {
        couldNotOpen.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.couldNotOpen.remove(key) }
    }

    // MARK: Row text and the age clock

    func text(for s: Session) -> RowText {
        var t = RowText.make(s, now: displayNow, hideNames: hideNames, longWaitAfter: waitSettings.longWaitAfter,
                             seen: seen.isSeen(s))
        if couldNotOpen.contains(s.id) { t.state = "could not open" }
        return t
    }

    private func ageStrings(_ now: Now) -> [String] {
        sessions.map {
            let t = RowText.make($0, now: now, hideNames: hideNames, longWaitAfter: waitSettings.longWaitAfter,
                                 seen: seen.isSeen($0))
            return t.age + t.state + (t.longWait ? "!" : "")
        }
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
        store.setPossibleQuestionAsWait(waitSettings.possibleQuestionAsWait, now: .system())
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
        // D21 (U10): one sample turn that ended with a question mark in plain text.
        let pk = "local_00000000-0000-4000-8000-000000000009", ps = "sample-0009"
        for (i, (name, tq)) in [("UserPromptSubmit", nil), ("Stop", true)].enumerated() as EnumeratedSequence<[(String, Bool?)]> {
            let t = base - 120 + Double(i)
            store.apply(HookEvent(event: name, key: pk, sessionID: ps, cwd: "/Users/demo/Scripts/garden", title: "Plan the beds",
                                  textQuestion: tq, ts: Double(i + 1)),
                        now: Now(mono: t, wall: Date().addingTimeInterval(t - base)))
        }
        store.setPossibleQuestionAsWait(waitSettings.possibleQuestionAsWait, now: Now(mono: base, wall: Date()))
        store.tick(now: Now(mono: base, wall: Date()))   // the silent sample row turns "unknown" (DF-3)
        // W-4: the user visited the question row 0001, so it shows "waits · seen".
        if let row = store.sessions["local_00000000-0000-4000-8000-000000000001"] { seen.mark(row) }
        publish(save: false)
    }
}
