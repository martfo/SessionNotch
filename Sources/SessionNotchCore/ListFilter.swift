import Foundation

/// Which rows the list shows (U5, U6). The store keeps every row; the filter decides only what the panel shows
/// and counts.
public struct ListFilter: Equatable, Sendable {
    /// U5: show "done" rows after their short visible time. Off by default.
    public var showDone = false
    /// U6: show sessions with no desktop id (a CLI, headless or scheduled run). Off by default.
    public var showOutsideDesktop = false
    public init(showDone: Bool = false, showOutsideDesktop: Bool = false) {
        self.showDone = showDone; self.showOutsideDesktop = showOutsideDesktop
    }

    /// U5: a row that turns "done" stays visible this long, so the user sees the turn end.
    public static let doneVisibleFor: TimeInterval = 60

    public func shows(_ s: Session, now: Now) -> Bool {
        if !showOutsideDesktop && !s.hasDesktopID { return false }
        if s.state == .done && !showDone { return now.mono - s.stateSinceMono < ListFilter.doneVisibleFor }
        return true
    }
}

/// The counts of the visible rows, for the pill, the header and the menu.
public struct ListCounts: Equatable, Sendable {
    /// `waits` counts the unseen waits only; `seenWaits` the waits the user visited (W-4-3).
    public var waits = 0, works = 0, unknown = 0, done = 0, seenWaits = 0
    public init() {}
}

extension SessionStore {
    /// The rows the panel shows, in the AC1.3-13 order.
    public func visible(now: Now, filter: ListFilter) -> [Session] {
        sorted.filter { filter.shows($0, now: now) }
    }

    public func counts(now: Now, filter: ListFilter, seen: SeenMarks = SeenMarks()) -> ListCounts {
        var c = ListCounts()
        for s in sessions.values where filter.shows(s, now: now) {
            switch s.state {
            case .waits: if seen.isSeen(s) { c.seenWaits += 1 } else { c.waits += 1 }
            case .works: c.works += 1
            case .unknown: c.unknown += 1
            case .done: c.done += 1
            }
        }
        return c
    }

    /// The next mono time at which a "done" row leaves the list (U5). Nil when none is due.
    public func nextVisibilityChange(now: Now, filter: ListFilter) -> TimeInterval? {
        guard !filter.showDone else { return nil }
        return sessions.values
            .filter { $0.state == .done && (filter.showOutsideDesktop || $0.hasDesktopID) }
            .map { $0.stateSinceMono + ListFilter.doneVisibleFor }
            .filter { $0 > now.mono }
            .min()
    }
}
