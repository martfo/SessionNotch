import CoreGraphics

/// Where the panel sits (S-3). Raw values are saved; an unknown value falls back to `belowMenuBar` (Rev 2, change 6).
public enum PanelPosition: String, CaseIterable, Sendable {
    case inMenuBar, belowMenuBar, bottom, left, right
    public static let defaultValue = PanelPosition.belowMenuBar

    public var title: String {
        switch self {
        case .inMenuBar: return "In the menu bar"
        case .belowMenuBar: return "Below the menu bar"
        case .bottom: return "Bottom"
        case .left: return "Left edge"
        case .right: return "Right edge"
        }
    }

    /// Left and right stand the pill upright (S-19).
    public var isSide: Bool { self == .left || self == .right }
}

/// Alignment along the edge (Rev 2, change 3). Start = left on horizontal edges, top on vertical edges.
public enum PanelAlignment: String, CaseIterable, Sendable {
    case start, centre, end
    public static let defaultValue = PanelAlignment.centre
    public func title(for p: PanelPosition) -> String {
        switch (self, p.isSide) {
        case (.start, false): return "Left"
        case (.start, true): return "Top"
        case (.centre, _): return "Centre"
        case (.end, false): return "Right"
        case (.end, true): return "Bottom"
        }
    }
}

public enum DockEdge: String, Sendable { case bottom, left, right }

/// The Dock as read from its own settings (read-only) and the visible frame (S-15).
public struct DockInfo: Equatable, Sendable {
    public var edge: DockEdge
    public var autohide: Bool
    public var tileSize: CGFloat
    /// The Dock's span along its edge (x range for the bottom, y range for a side), when it can be estimated.
    /// Nil means "unknown": then the clearance applies along the whole edge (S-14 wide rule).
    public var span: ClosedRange<CGFloat>?
    public init(edge: DockEdge, autohide: Bool, tileSize: CGFloat, span: ClosedRange<CGFloat>? = nil) {
        self.edge = edge; self.autohide = autohide; self.tileSize = tileSize; self.span = span
    }

    /// S-14: the room an auto-hidden Dock needs when it shows.
    public var clearance: CGFloat { tileSize + 16 }
}

/// Everything the placement needs, in screen coordinates (origin bottom left, as AppKit).
public struct PlacementInput: Equatable, Sendable {
    public var position: PanelPosition
    public var alignment: PanelAlignment
    public var screen: CGRect
    public var visible: CGRect
    /// The menu bar height of this display (also when the bar hides itself).
    public var menuBarHeight: CGFloat
    public var hasNotch: Bool
    public var dock: DockInfo?
    /// Frames of other apps' status items in the menu bar (S-25), in screen coordinates.
    public var statusItems: [CGRect]
    public var size: CGSize
    public var expanded: Bool

    public init(position: PanelPosition, alignment: PanelAlignment, screen: CGRect, visible: CGRect,
                menuBarHeight: CGFloat, hasNotch: Bool, dock: DockInfo?, statusItems: [CGRect] = [],
                size: CGSize, expanded: Bool) {
        self.position = position; self.alignment = alignment; self.screen = screen; self.visible = visible
        self.menuBarHeight = menuBarHeight; self.hasNotch = hasNotch; self.dock = dock
        self.statusItems = statusItems; self.size = size; self.expanded = expanded
    }
}

/// The result: the window frame and how the pill must draw itself.
public struct Placement: Equatable, Sendable {
    public enum PillStyle: Equatable, Sendable { case normal, upright, inBar, dot }
    public var frame: CGRect
    public var pill: PillStyle
    /// The position in effect (S-25: "In the menu bar" may step below the bar).
    public var effective: PanelPosition
    /// A clear strip at the top of the expanded panel (the notch, or the menu bar in S-23).
    public var topInset: CGFloat
    /// Why "In the menu bar" did not use the bar (S-25, S-28). Nil when the pill sits in the bar or another
    /// position was chosen.
    public var steppedBelow: StepBelowReason? = nil

    public enum StepBelowReason: String, Equatable, Sendable {
        /// S-25: status items or app menus leave no room in the bar centre, not even for the dot.
        case noSpace = "no space"
        /// S-28: a camera notch takes the bar centre, so the pill wraps it.
        case notch
    }
}

public enum PanelPlacement {
    /// S-13: the margin to the visible frame.
    public static let margin: CGFloat = 6
    /// S-24: the widest pill inside the menu bar, and the dot of S-25.
    public static let inBarWidth: CGFloat = 80
    public static let dotWidth: CGFloat = 22
    /// The gap the pill keeps to a status item (S-25).
    public static let statusGap: CGFloat = 8

    public static func place(_ i: PlacementInput) -> Placement {
        switch i.position {
        case .inMenuBar: return inMenuBar(i)
        case .belowMenuBar: return belowMenuBar(i)
        case .bottom: return bottom(i)
        case .left, .right: return side(i)
        }
    }

    // MARK: Positions

    /// S-23 to S-28.
    static func inMenuBar(_ i: PlacementInput) -> Placement {
        // S-28: on a notched display the centre of the bar is the notch, so the pill wraps it as today.
        if i.hasNotch {
            var p = belowMenuBar(PlacementInputWith(i, position: .belowMenuBar, alignment: .centre))
            p.steppedBelow = .notch
            return p
        }
        let barBottom = i.screen.maxY - i.menuBarHeight   // S-27: the same strip when the bar hides itself
        let mid = i.screen.midX
        guard let style = barRoom(i) else {
            // S-25: no room even for the dot: step below the bar.
            var p = belowMenuBar(PlacementInputWith(i, position: .belowMenuBar, alignment: .centre))
            p.effective = .belowMenuBar
            p.steppedBelow = .noSpace
            return p
        }
        let width = style == .inBar ? inBarWidth : dotWidth
        if i.expanded {
            // The list hangs from the top of the bar and keeps the bar strip clear, so the pointer stays inside.
            let h = i.size.height + i.menuBarHeight
            return Placement(frame: round(CGRect(x: mid - i.size.width / 2, y: i.screen.maxY - h, width: i.size.width, height: h)),
                             pill: style, effective: .inMenuBar, topInset: i.menuBarHeight)
        }
        return Placement(frame: round(CGRect(x: mid - width / 2, y: barBottom, width: width, height: i.menuBarHeight)),
                         pill: style, effective: .inMenuBar, topInset: 0)
    }

    /// The bar strip of a display (S-27: the same strip when the bar hides itself).
    public static func barStrip(_ i: PlacementInput) -> CGRect {
        CGRect(x: i.screen.minX, y: i.screen.maxY - i.menuBarHeight, width: i.screen.width, height: i.menuBarHeight)
    }

    /// The room for a pill of width `w` in the bar centre, with the status gap on both sides.
    public static func centreSlot(_ i: PlacementInput, width w: CGFloat) -> CGRect {
        let strip = barStrip(i)
        return CGRect(x: i.screen.midX - w / 2 - statusGap, y: strip.minY, width: w + 2 * statusGap, height: strip.height)
    }

    /// S-24, S-25: the pill that fits in the bar centre (the 80 pt pill, else the dot), or nil for "no space".
    public static func barRoom(_ i: PlacementInput) -> Placement.PillStyle? {
        func fits(_ w: CGFloat) -> Bool { !i.statusItems.contains { $0.intersects(centreSlot(i, width: w)) } }
        if fits(inBarWidth) { return .inBar }
        if fits(dotWidth) { return .dot }
        return nil
    }

    /// S-10 (today's top position) with S-16 and the Rev 2 alignment.
    static func belowMenuBar(_ i: PlacementInput) -> Placement {
        let wrapsNotch = i.hasNotch && i.alignment == .centre
        let top = wrapsNotch ? i.screen.maxY : i.visible.maxY - 4
        let x = alongX(i, width: i.size.width)
        return Placement(frame: round(CGRect(x: x, y: top - i.size.height, width: i.size.width, height: i.size.height)),
                         pill: .normal, effective: .belowMenuBar, topInset: 0)
    }

    /// S-11, S-13, S-14: the list grows up from the bottom.
    static func bottom(_ i: PlacementInput) -> Placement {
        let x = alongX(i, width: i.size.width)
        let y = i.visible.minY + margin
        let f = clearOfDock(i, CGRect(x: x, y: y, width: i.size.width, height: i.size.height))
        return Placement(frame: round(f), pill: .normal, effective: .bottom, topInset: 0)
    }

    /// S-11, S-19: an upright pill at a side; the list opens toward the centre.
    static func side(_ i: PlacementInput) -> Placement {
        let h = min(i.size.height, i.visible.height - 2 * margin)
        let y = alongY(i, height: h)
        let x = i.position == .left ? i.visible.minX + margin : i.visible.maxX - margin - i.size.width
        let f = clearOfDock(i, CGRect(x: x, y: y, width: i.size.width, height: h))
        return Placement(frame: round(f), pill: i.expanded ? .normal : .upright, effective: i.position, topInset: 0)
    }

    // MARK: Helpers

    static func alongX(_ i: PlacementInput, width: CGFloat) -> CGFloat {
        let lo = i.visible.minX + margin, hi = i.visible.maxX - margin - width
        let x: CGFloat
        switch i.alignment {
        case .start: x = lo
        case .centre: x = i.screen.midX - width / 2
        case .end: x = hi
        }
        return min(max(x, lo), max(lo, hi))
    }

    static func alongY(_ i: PlacementInput, height: CGFloat) -> CGFloat {
        let lo = i.visible.minY + margin, hi = i.visible.maxY - margin - height
        let y: CGFloat
        switch i.alignment {
        case .start: y = hi                          // top
        case .centre: y = i.visible.midY - height / 2
        case .end: y = lo                            // bottom
        }
        return min(max(y, lo), max(lo, hi))
    }

    /// S-14: the strip an auto-hidden Dock takes when it shows, on any edge. A panel that meets it moves away from
    /// that edge, so the Dock can still open and does not cover the panel.
    static func clearOfDock(_ i: PlacementInput, _ f: CGRect) -> CGRect {
        guard let d = i.dock, d.autohide else { return f }
        let s = i.screen, c = d.clearance
        let strip: CGRect
        switch d.edge {
        case .bottom:
            let span = d.span ?? s.minX...s.maxX
            strip = CGRect(x: span.lowerBound, y: s.minY, width: span.upperBound - span.lowerBound, height: c)
        case .left, .right:
            let span = d.span ?? s.minY...s.maxY
            strip = CGRect(x: d.edge == .left ? s.minX : s.maxX - c, y: span.lowerBound, width: c,
                           height: span.upperBound - span.lowerBound)
        }
        guard f.intersects(strip) else { return f }
        var g = f
        switch d.edge {
        case .bottom: g.origin.y = strip.maxY
        case .left: g.origin.x = strip.maxX
        case .right: g.origin.x = strip.minX - f.width
        }
        return g
    }

    /// S-14: an unknown Dock span overlaps everything (wide rule).
    static func overlaps(_ span: ClosedRange<CGFloat>?, _ r: ClosedRange<CGFloat>) -> Bool {
        guard let span else { return true }
        return span.overlaps(r)
    }

    static func round(_ r: CGRect) -> CGRect {
        CGRect(x: r.origin.x.rounded(), y: r.origin.y.rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    static func PlacementInputWith(_ i: PlacementInput, position: PanelPosition, alignment: PanelAlignment) -> PlacementInput {
        var j = i; j.position = position; j.alignment = alignment; return j
    }

    /// The collapsed pill size for a position (S-19, S-24).
    public static func collapsedSize(_ p: PanelPosition, base: CGSize) -> CGSize {
        p.isSide ? CGSize(width: 40, height: 112) : base
    }
}

/// The saved settings, read with fallbacks (Rev 2, change 6): an unknown value or a display that is gone never
/// crashes and gives the default.
public struct PanelSettings: Equatable, Sendable {
    public var position: PanelPosition
    public var alignment: PanelAlignment
    /// The chosen display (CGDirectDisplayID), or nil for the display with the menu bar (S-12).
    public var displayID: UInt32?

    public init(position: PanelPosition = .defaultValue, alignment: PanelAlignment = .defaultValue, displayID: UInt32? = nil) {
        self.position = position; self.alignment = alignment; self.displayID = displayID
    }

    public static func read(position: String?, alignment: String?, displayID: Int?) -> PanelSettings {
        PanelSettings(position: position.flatMap(PanelPosition.init(rawValue:)) ?? .defaultValue,
                      alignment: alignment.flatMap(PanelAlignment.init(rawValue:)) ?? .defaultValue,
                      displayID: displayID.flatMap { $0 > 0 && $0 <= Int(UInt32.max) ? UInt32($0) : nil })
    }

    /// S-12: the display to use: the chosen one when it is present, else the menu-bar display (index 0).
    public func displayIndex(available: [UInt32]) -> Int {
        guard let id = displayID, let i = available.firstIndex(of: id) else { return 0 }
        return i
    }

    /// Rev 2, change 4: "Reset to defaults" (not Hide names).
    public static let defaults = PanelSettings()
}

/// S-26 (Rev 3): menu bar geometry from the Accessibility API. Only frames, never titles; nothing is stored.
public enum MenuGeometry {
    /// Accessibility frames have their origin at the top left of the main display; AppKit's is at the bottom left.
    public static func appKitRect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, mainHeight: CGFloat) -> CGRect {
        CGRect(x: x, y: mainHeight - y - height, width: width, height: height)
    }

    /// The span of the front app's menus as one obstacle: from the leftmost to the rightmost menu item in the
    /// menu bar of `screen`. Nil when there is no item there.
    public static func menuExtent(_ items: [CGRect], screen: CGRect, menuBarHeight: CGFloat) -> CGRect? {
        let bar = CGRect(x: screen.minX, y: screen.maxY - menuBarHeight, width: screen.width, height: menuBarHeight)
        let inBar = items.filter { $0.width > 0 && $0.intersects(bar) }
        guard let minX = inBar.map(\.minX).min(), let maxX = inBar.map(\.maxX).max() else { return nil }
        return CGRect(x: minX, y: bar.minY, width: maxX - minX, height: menuBarHeight)
    }
}

/// S-23 check for a running app: is the pill frame shown true for the input the app used?
/// It passes when the pill is in the bar and room exists, and when the pill steps below and there is no room.
/// It fails when the pill steps below although room exists, or sits in the bar although it overlaps an obstacle.
public enum MenuBarCheck {
    public struct Verdict: Equatable, Sendable {
        public var ok: Bool
        /// One line of geometry for the test output: room, pill width, the rule that decided.
        public var note: String
    }

    public static func verify(_ i: PlacementInput, frame f: CGRect) -> Verdict {
        let strip = PanelPlacement.barStrip(i)
        let inBar = abs(f.maxY - strip.maxY) <= 1 && abs(f.minY - strip.minY) <= 1
        let below = f.maxY <= strip.minY + 1
        let blockers = i.statusItems.filter { $0.intersects(PanelPlacement.centreSlot(i, width: PanelPlacement.dotWidth)) }
        func g(_ r: CGRect) -> String { "(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width)), \(Int(r.height)))" }
        if i.hasNotch {
            return Verdict(ok: abs(f.maxY - i.screen.maxY) <= 1, note: "notch: the pill wraps it, frame \(g(f))")
        }
        switch PanelPlacement.barRoom(i) {
        case .some(let style):
            let width = style == .inBar ? PanelPlacement.inBarWidth : PanelPlacement.dotWidth
            let overlaps = i.statusItems.filter { $0.intersects(f) }
            if !inBar {
                return Verdict(ok: false, note: "room for \(Int(width)) pt exists, but the pill is not in the bar: frame \(g(f))")
            }
            if !overlaps.isEmpty {
                return Verdict(ok: false, note: "the pill is in the bar but overlaps \(overlaps.map(g).joined(separator: " ")): frame \(g(f))")
            }
            return Verdict(ok: true, note: "room: \(Int(width)) pt pill in the bar, frame \(g(f))")
        case .none:
            if !below {
                return Verdict(ok: false, note: "no space, but the pill stays in the bar: frame \(g(f))")
            }
            return Verdict(ok: true, note: "no space: the centre slot \(g(PanelPlacement.centreSlot(i, width: PanelPlacement.dotWidth))) "
                + "meets \(blockers.map(g).joined(separator: " ")); the pill steps below: frame \(g(f))")
        }
    }
}

/// S-26: what the Settings window shows for menu detection, from the trust state macOS gives.
/// The button is always clickable: a click while off asks macOS (the prompt shows only once per app signature)
/// and then opens the Accessibility pane, so every click has a visible result. While on, it opens the pane only.
public struct MenuDetectionUI: Equatable, Sendable {
    public var status: String
    public var buttonTitle: String
    public var buttonEnabled: Bool
    /// Call AXIsProcessTrustedWithOptions with the prompt option before the pane opens.
    public var asksMacOS: Bool
    public var opensPane: Bool

    public static let paneURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    public static let help = "If SessionNotch is not in the list, click \"+\" and add build/SessionNotch.app."
    /// How often the window re-reads the state while it shows (seconds).
    public static let refreshInterval: Double = 1

    public static func state(granted: Bool) -> MenuDetectionUI {
        granted
            ? MenuDetectionUI(status: "Menu detection: on (Accessibility allowed)", buttonTitle: "Open Accessibility settings",
                              buttonEnabled: true, asksMacOS: false, opensPane: true)
            : MenuDetectionUI(status: "Menu detection: off (Accessibility not allowed)", buttonTitle: "Allow menu detection…",
                              buttonEnabled: true, asksMacOS: true, opensPane: true)
    }
}
