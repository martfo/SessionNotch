import Foundation
import Testing
import SessionNotchCore

/// W-4: the "seen" mark and the shortcut cycle, with made-up times (mono seconds) and made-up ids.
@Suite struct SeenCycleTests {
    let wall = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ t: TimeInterval) -> Now { Now(mono: t, wall: wall.addingTimeInterval(t)) }
    func key(_ name: String) -> String { "local_" + U(name) }

    func ev(_ event: String, _ name: String, tool: String? = nil, note: String? = nil, ts: Double,
            desktop: Bool = true, question: Bool? = nil, textQuestion: Bool? = nil) -> HookEvent {
        HookEvent(event: event, key: desktop ? key(name) : U(name), sessionID: U(name), cwd: "/tmp/demo", tool: tool,
                  notificationType: note, question: question, textQuestion: textQuestion, ts: ts)
    }

    /// A row that starts a turn at t-1 and waits from t (an elicitation dialog waits at once).
    func wait(_ s: inout SessionStore, _ name: String, _ t: TimeInterval, desktop: Bool = true) {
        s.apply(ev("UserPromptSubmit", name, ts: t - 1, desktop: desktop), now: at(t - 1))
        s.apply(ev("Notification", name, note: "elicitation_dialog", ts: t, desktop: desktop), now: at(t))
    }
    func work(_ s: inout SessionStore, _ name: String, _ t: TimeInterval) {
        s.apply(ev("UserPromptSubmit", name, ts: t), now: at(t))
    }
    func rows(_ s: SessionStore, _ t: TimeInterval, outside: Bool = false) -> [Session] {
        s.visible(now: at(t), filter: ListFilter(showOutsideDesktop: outside))
    }
    func row(_ s: SessionStore, _ name: String) -> Session { s.sessions[key(name)]! }

    // MARK: The mark (W-4-2, W-4-3, W-4-9)

    @Test func w4_2_markHoldsForThePresentWaitOnly() {
        var s = SessionStore()
        wait(&s, "a", 100)
        var seen = SeenMarks()
        seen.mark(row(s, "a"))
        #expect(seen.isSeen(row(s, "a")) && seen.count == 1)
        // A later event that keeps the row waiting is the same wait: the mark stays.
        s.apply(ev("Notification", "a", note: "elicitation_dialog", ts: 200), now: at(200))
        #expect(seen.isSeen(row(s, "a")))
        // The user answers (a tool runs): the wait ends, and so does the mark.
        s.apply(ev("PostToolUse", "a", tool: "Bash", ts: 300), now: at(300))
        #expect(!seen.isSeen(row(s, "a")))
        // A new wait of the same session is unseen.
        s.apply(ev("Notification", "a", note: "elicitation_dialog", ts: 400), now: at(400))
        #expect(!seen.isSeen(row(s, "a")))
        seen.prune(s.sessions.values)
        #expect(seen.count == 0)
    }

    @Test func w4_9_endingEventsEndTheMarkAtOnce() {
        for name in ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"] {
            var s = SessionStore()
            wait(&s, "a", 100)
            var seen = SeenMarks()
            seen.mark(row(s, "a"))
            seen.end(on: ev(name, "a", ts: 200))
            #expect(seen.count == 0, "\(name)")
        }
        // An event of another session, or one that does not end a wait, leaves the mark.
        var s = SessionStore()
        wait(&s, "a", 100)
        var seen = SeenMarks()
        seen.mark(row(s, "a"))
        seen.end(on: ev("Stop", "b", ts: 200))
        seen.end(on: ev("Notification", "a", note: "elicitation_dialog", ts: 200))
        #expect(seen.count == 1)
    }

    @Test func w4_2_aRowThatDoesNotWaitGetsNoMark() {
        var s = SessionStore()
        work(&s, "w", 10)
        var seen = SeenMarks()
        seen.mark(row(s, "w"))
        #expect(seen.count == 0 && !seen.isSeen(row(s, "w")))
    }

    @Test func w4_3_w4_7_everyKindOfWaitShowsWaitsSeen() {
        var s = SessionStore()
        // A question tool, an elicitation, a permission request past the wait limit, a D20 and a D21 question.
        s.apply(ev("UserPromptSubmit", "q", ts: 1), now: at(1))
        s.apply(ev("PreToolUse", "q", tool: "AskUserQuestion", ts: 2), now: at(2))
        wait(&s, "e", 10)
        s.apply(ev("UserPromptSubmit", "p", ts: 1), now: at(1))
        s.apply(ev("PermissionRequest", "p", tool: "Bash", ts: 2), now: at(2))
        s.tick(now: at(2 + SessionStore.waitLimit))
        s.apply(ev("UserPromptSubmit", "d", ts: 1), now: at(1))
        s.apply(ev("PreToolUse", "d", tool: HookEvent.wrapUpTool, ts: 2, question: true), now: at(2))
        s.apply(ev("Stop", "d", ts: 3), now: at(3))
        s.apply(ev("UserPromptSubmit", "t", ts: 1), now: at(1))
        s.apply(ev("Stop", "t", ts: 2, textQuestion: true), now: at(2))
        var seen = SeenMarks()
        for name in ["q", "e", "p", "d", "t"] {
            let r = row(s, name)
            #expect(r.state == .waits, "\(name)")
            seen.mark(r)
            // A long wait past the limit still shows the quiet "seen" text, never the long-wait colour.
            let t = RowText.make(r, now: at(5000), longWaitAfter: 600, seen: seen.isSeen(r))
            #expect(t.state == "waits · seen" && t.seen && !t.longWait, "\(name)")
        }
        // Unseen, the same rows keep their own text.
        #expect(RowText.make(row(s, "d"), now: at(10)).state == "question for you")
        #expect(RowText.make(row(s, "e"), now: at(5000), longWaitAfter: 600).longWait)
    }

    @Test func w4_3_thePillCountsUnseenWaitsApart() {
        var s = SessionStore()
        wait(&s, "a", 100)
        wait(&s, "b", 200)
        work(&s, "w", 50)
        var seen = SeenMarks()
        seen.mark(row(s, "a"))
        let c = s.counts(now: at(300), filter: ListFilter(), seen: seen)
        #expect(c.waits == 1 && c.seenWaits == 1 && c.works == 1)
        // Without marks the counts are as before W-4.
        #expect(s.counts(now: at(300), filter: ListFilter()).waits == 2)
    }

    @Test func w4_8_aSeenWaitIsNeverDueForAnAlert() {
        var s = SessionStore()
        wait(&s, "a", 100)
        var seen = SeenMarks()
        seen.mark(row(s, "a"))
        let unseen = rows(s, 900).filter { !seen.isSeen($0) }
        #expect(WaitWatch.due(unseen, now: at(900), after: 180, alerted: [:]).isEmpty)
        #expect(WaitWatch.nextDue(unseen, after: 180, alerted: [:]) == nil)
    }

    // MARK: The cycle (W-4-1, W-4-4, W-4-5, W-4-10)

    @Test func w4_1_w4_4_unseenWaitsFirstThenListOrderWithWrap() {
        var s = SessionStore()
        wait(&s, "a", 100)
        wait(&s, "b", 200)
        work(&s, "w", 50)
        var seen = SeenMarks()
        var pos: String?
        func press() -> String? {
            let list = rows(s, 300)
            guard let r = ShortcutCycle.next(list, seen: seen, after: pos) else { return nil }
            seen.mark(r); pos = r.id
            return r.id
        }
        #expect(rows(s, 300).map(\.id) == [key("a"), key("b"), key("w")])
        #expect(press() == key("a"))   // the oldest unseen wait
        #expect(press() == key("b"))   // the next unseen wait
        #expect(press() == key("w"))   // no unseen wait left: the row after b in the list order, whatever its state
        #expect(press() == key("a"))   // after the last row, the first again
        #expect(press() == key("b"))
        #expect(seen.count == 2)       // the "works" row has no wait to mark
    }

    @Test func w4_5_aNewUnseenWaitGoesToTheFront() {
        var s = SessionStore()
        wait(&s, "a", 100)
        work(&s, "w", 50)
        work(&s, "x", 60)
        var seen = SeenMarks()
        seen.mark(row(s, "a"))
        // The cycle stands on "x"; a new wait of "c" starts.
        wait(&s, "c", 400)
        let first = ShortcutCycle.next(rows(s, 500), seen: seen, after: key("x"))
        #expect(first?.id == key("c"))
        seen.mark(first!)
        // The cycle then continues from "c" in the list order: a, c, x, w (works: newest turn first).
        #expect(rows(s, 500).map(\.id) == [key("a"), key("c"), key("x"), key("w")])
        #expect(ShortcutCycle.next(rows(s, 500), seen: seen, after: key("c"))?.id == key("x"))
    }

    @Test func w4_4_rowsWithoutALinkAreSkipped() {
        var s = SessionStore()
        wait(&s, "cli", 50, desktop: false)
        work(&s, "w", 60)
        let list = rows(s, 100, outside: true)
        #expect(list.count == 2)
        // The CLI wait has no desktop link: the press opens the desktop row, again and again.
        #expect(ShortcutCycle.next(list, seen: SeenMarks(), after: nil)?.id == key("w"))
        #expect(ShortcutCycle.next(list, seen: SeenMarks(), after: key("w"))?.id == key("w"))
    }

    @Test func w4_10_noRowWithALinkGivesNil() {
        var s = SessionStore()
        wait(&s, "cli", 50, desktop: false)
        #expect(ShortcutCycle.next(rows(s, 100, outside: true), seen: SeenMarks(), after: nil) == nil)
        #expect(ShortcutCycle.next([], seen: SeenMarks(), after: "anything") == nil)
    }

    @Test func w4_4_aPositionThatLeftTheListStartsAtTheTop() {
        var s = SessionStore()
        work(&s, "w", 50)
        work(&s, "x", 60)
        let list = rows(s, 100)
        #expect(ShortcutCycle.next(list, seen: SeenMarks(), after: key("gone"))?.id == list[0].id)
    }
}
