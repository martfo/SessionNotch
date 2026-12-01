import CoreGraphics
import Foundation
import Testing
import SessionNotchCore

/// S-20, S-21: placement with made-up geometry (AppKit coordinates: origin bottom left).
@Suite struct PlacementTests {
    // A plain 1920 x 1080 display with a 30 pt menu bar and no visible Dock.
    let plain = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    var plainVisible: CGRect { CGRect(x: 0, y: 0, width: 1920, height: 1050) }
    let pill = CGSize(width: 150, height: 28)
    let list = CGSize(width: 460, height: 300)

    func input(_ p: PanelPosition, _ a: PanelAlignment = .centre, screen: CGRect? = nil, visible: CGRect? = nil,
               notch: Bool = false, dock: DockInfo? = nil, items: [CGRect] = [], expanded: Bool = false) -> PlacementInput {
        let size = expanded ? list : PanelPlacement.collapsedSize(p, base: pill)
        return PlacementInput(position: p, alignment: a, screen: screen ?? plain, visible: visible ?? plainVisible,
                              menuBarHeight: 30, hasNotch: notch, dock: dock, statusItems: items, size: size, expanded: expanded)
    }

    func inside(_ r: CGRect, _ v: CGRect) -> Bool { v.insetBy(dx: -0.5, dy: -0.5).contains(r) }

    @Test func s10_belowMenuBarIsTodaysPosition() {
        let p = PanelPlacement.place(input(.belowMenuBar))
        #expect(p.frame == CGRect(x: 885, y: 1046 - 28, width: 150, height: 28))   // centre, 4 pt below the bar
        #expect(p.effective == .belowMenuBar && p.pill == .normal)
        // S-16 / S-28: a notched display: the pill wraps the notch at the very top.
        let n = PanelPlacement.place(input(.belowMenuBar, notch: true))
        #expect(n.frame.maxY == 1080)
        let start = PanelPlacement.place(input(.belowMenuBar, .start))
        #expect(start.frame.minX == 6)
        let end = PanelPlacement.place(input(.belowMenuBar, .end))
        #expect(end.frame.maxX == 1914)
    }

    @Test func s23_s24_inMenuBar() {
        let p = PanelPlacement.place(input(.inMenuBar))
        #expect(p.frame == CGRect(x: 920, y: 1050, width: 80, height: 30))          // inside the bar, centred
        #expect(p.pill == .inBar && p.effective == .inMenuBar)
        let e = PanelPlacement.place(input(.inMenuBar, expanded: true))
        #expect(e.frame.maxY == 1080 && e.frame.height == 330 && e.topInset == 30)  // opens down, bar strip kept
        #expect(e.frame.midX == 960)
        // S-28: a camera notch: wrap the notch as today.
        let n = PanelPlacement.place(input(.inMenuBar, notch: true))
        #expect(n.frame.maxY == 1080 && n.effective == .belowMenuBar)
        // S-27: a bar that hides itself (the visible frame reaches the top): the same strip.
        let h = PanelPlacement.place(input(.inMenuBar, visible: plain))
        #expect(h.frame == p.frame)
    }

    @Test func s25_statusItemsShrinkThePillThenStepBelow() {
        // A status item that reaches into the 80 pt pill, but not the 22 pt dot.
        let near = CGRect(x: 985, y: 1050, width: 40, height: 30)
        let dot = PanelPlacement.place(input(.inMenuBar, items: [near]))
        #expect(dot.pill == .dot && dot.frame.width == 22 && dot.frame.midX == 960)
        // Items over the centre: step below the bar.
        let over = CGRect(x: 950, y: 1050, width: 30, height: 30)
        let below = PanelPlacement.place(input(.inMenuBar, items: [over]))
        #expect(below.effective == .belowMenuBar && below.frame.maxY <= 1046)
        // Items far to the right change nothing.
        let far = PanelPlacement.place(input(.inMenuBar, items: [CGRect(x: 1700, y: 1050, width: 200, height: 30)]))
        #expect(far.pill == .inBar)
    }

    @Test func s23_stepBelowReason() {
        #expect(PanelPlacement.place(input(.inMenuBar)).steppedBelow == nil)
        let over = CGRect(x: 950, y: 1050, width: 30, height: 30)
        #expect(PanelPlacement.place(input(.inMenuBar, items: [over])).steppedBelow == .noSpace)
        #expect(PanelPlacement.place(input(.inMenuBar, notch: true)).steppedBelow == .notch)
        #expect(PanelPlacement.place(input(.belowMenuBar)).steppedBelow == nil)
    }

    @Test func s23_checkPassesInTheBarWithRoom() {
        let i = input(.inMenuBar)
        let v = MenuBarCheck.verify(i, frame: PanelPlacement.place(i).frame)
        #expect(v.ok && v.note.hasPrefix("room: 80 pt"))
        // The dot when only the dot fits.
        let d = input(.inMenuBar, items: [CGRect(x: 985, y: 1050, width: 40, height: 30)])
        #expect(MenuBarCheck.verify(d, frame: PanelPlacement.place(d).frame).ok)
    }

    @Test func s23_checkPassesBelowWithNoSpace() {
        // Another 80 pt pill in the bar centre (as a second SessionNotch that sits in the bar).
        let other = CGRect(x: 920, y: 1050, width: 80, height: 30)
        let i = input(.inMenuBar, items: [other])
        let p = PanelPlacement.place(i)
        #expect(p.effective == .belowMenuBar && p.steppedBelow == .noSpace)
        let v = MenuBarCheck.verify(i, frame: p.frame)
        #expect(v.ok && v.note.hasPrefix("no space"))
    }

    @Test func s23_checkFailsBelowAlthoughRoomExists() {
        let i = input(.inMenuBar)
        let wrong = PanelPlacement.place(input(.belowMenuBar)).frame
        let v = MenuBarCheck.verify(i, frame: wrong)
        #expect(!v.ok && v.note.contains("not in the bar"))
    }

    @Test func s23_checkFailsInTheBarAlthoughItOverlaps() {
        let other = CGRect(x: 920, y: 1050, width: 80, height: 30)
        let i = input(.inMenuBar, items: [other])
        let wrong = CGRect(x: 920, y: 1050, width: 80, height: 30)
        #expect(!MenuBarCheck.verify(i, frame: wrong).ok)
        // Room for the dot only, but the 80 pt pill is shown and meets the item.
        let near = CGRect(x: 985, y: 1050, width: 40, height: 30)
        let j = input(.inMenuBar, items: [near])
        let v = MenuBarCheck.verify(j, frame: CGRect(x: 920, y: 1050, width: 80, height: 30))
        #expect(!v.ok && v.note.contains("overlaps"))
    }

    @Test func s13_bottomAboveAVisibleDock() {
        // A visible Dock at the bottom takes 70 pt: the visible frame starts at 70.
        let vis = CGRect(x: 0, y: 70, width: 1920, height: 980)
        let p = PanelPlacement.place(input(.bottom, visible: vis, dock: DockInfo(edge: .bottom, autohide: false, tileSize: 48)))
        #expect(p.frame.minY == 76 && inside(p.frame, vis))
        let e = PanelPlacement.place(input(.bottom, visible: vis, expanded: true))
        #expect(e.frame.minY == 76 && e.frame.height == 300)                      // grows up
    }

    @Test func s14_autoHiddenDockClearanceOnlyWhereSpansOverlap() {
        let span: ClosedRange<CGFloat> = 660...1260   // a centred Dock 600 pt wide
        let dock = DockInfo(edge: .bottom, autohide: true, tileSize: 48, span: span)
        let centre = PanelPlacement.place(input(.bottom, dock: dock))
        #expect(centre.frame.minY == 64)                                            // 48 + 16 above the edge
        let corner = PanelPlacement.place(input(.bottom, .start, dock: dock))
        #expect(corner.frame.minY == 6 && corner.frame.minX == 6)                   // beside the Dock, at the edge
        #expect(!span.overlaps(corner.frame.minX...corner.frame.maxX))
        // Unknown span: the wide rule.
        let wide = PanelPlacement.place(input(.bottom, .start, dock: DockInfo(edge: .bottom, autohide: true, tileSize: 48)))
        #expect(wide.frame.minY == 64)
        // A Dock on another edge does not move a bottom panel.
        let other = PanelPlacement.place(input(.bottom, dock: DockInfo(edge: .left, autohide: true, tileSize: 48)))
        #expect(other.frame.minY == 6)
    }

    @Test func s11_s19_sides() {
        let l = PanelPlacement.place(input(.left))
        #expect(l.pill == .upright && l.frame.minX == 6 && l.frame.width == 40)
        #expect(abs(l.frame.midY - 525) <= 1)
        let r = PanelPlacement.place(input(.right, .start))
        #expect(r.frame.maxX == 1914 && r.frame.maxY == 1044)                       // top of the right edge
        let le = PanelPlacement.place(input(.left, expanded: true))
        #expect(le.frame.minX == 6 && le.frame.width == 460 && le.pill == .normal)  // opens toward the centre
        // An auto-hidden Dock on the left: clearance.
        let d = PanelPlacement.place(input(.left, dock: DockInfo(edge: .left, autohide: true, tileSize: 64)))
        #expect(d.frame.minX == 80)
        // A visible Dock on the right: the visible frame ends before it.
        let vis = CGRect(x: 0, y: 0, width: 1840, height: 1050)
        let rv = PanelPlacement.place(input(.right, visible: vis, dock: DockInfo(edge: .right, autohide: false, tileSize: 64)))
        #expect(rv.frame.maxX == 1834 && inside(rv.frame, vis))
    }

    @Test func s12_secondDisplayAndFullScreen() {
        // A second display left of the main one (negative x).
        let second = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let p = PanelPlacement.place(input(.bottom, .end, screen: second, visible: CGRect(x: -1440, y: 0, width: 1440, height: 870)))
        #expect(p.frame.maxX == -6 && p.frame.minY == 6)
        // Full screen: no menu bar and no Dock in the visible frame: the 6 pt margin holds.
        let f = PanelPlacement.place(input(.bottom, visible: plain))
        #expect(f.frame.minY == 6)
    }

    @Test func s13_everyPositionStaysInsideTheVisibleFrame() {
        let vis = CGRect(x: 64, y: 0, width: 1856, height: 1050)   // a visible Dock on the left
        for p in PanelPosition.allCases where p != .inMenuBar {
            for a in PanelAlignment.allCases {
                for ex in [false, true] {
                    let r = PanelPlacement.place(input(p, a, visible: vis, dock: DockInfo(edge: .left, autohide: false, tileSize: 48),
                                                       expanded: ex)).frame
                    #expect(inside(r, vis), "\(p) \(a) \(ex) \(r)")
                }
            }
        }
    }

    @Test func change6_invalidSavedValuesFallBack() {
        let s = PanelSettings.read(position: "floating-from-a-newer-build", alignment: "diagonal", displayID: 99)
        #expect(s.position == .belowMenuBar && s.alignment == .centre)
        #expect(s.displayIndex(available: [1, 2]) == 0)                 // display gone: the menu-bar display
        #expect(PanelSettings.read(position: nil, alignment: nil, displayID: nil) == PanelSettings.defaults)
        #expect(PanelSettings.read(position: "bottom", alignment: "end", displayID: 2).displayIndex(available: [1, 2]) == 1)
        #expect(PanelSettings.read(position: nil, alignment: nil, displayID: -5).displayID == nil)
        // Change 7: the default is today's position.
        #expect(PanelSettings.defaults.position == .belowMenuBar && PanelSettings.defaults.alignment == .centre)
    }
}

/// S-14 on every edge: an auto-hidden Dock on one edge also clears panels on the other edges where they meet it.
@Suite struct DockCornerTests {
    @Test func s14_sidePanelInTheCornerOfABottomDock() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080), vis = CGRect(x: 0, y: 0, width: 1920, height: 1050)
        func place(_ p: PanelPosition, _ a: PanelAlignment, span: ClosedRange<CGFloat>?) -> CGRect {
            PanelPlacement.place(PlacementInput(position: p, alignment: a, screen: screen, visible: vis, menuBarHeight: 30,
                                                hasNotch: false, dock: DockInfo(edge: .bottom, autohide: true, tileSize: 48, span: span),
                                                size: CGSize(width: 460, height: 300), expanded: true)).frame
        }
        #expect(place(.right, .end, span: nil).minY == 64)            // unknown span: wide rule
        #expect(place(.right, .end, span: 660...1260).minY == 6)      // a narrow Dock does not reach the corner
        #expect(place(.left, .end, span: 0...1920).minY == 64)
        // A left Dock and a bottom panel at the start.
        let b = PanelPlacement.place(PlacementInput(position: .bottom, alignment: .start, screen: screen, visible: vis,
                                                    menuBarHeight: 30, hasNotch: false,
                                                    dock: DockInfo(edge: .left, autohide: true, tileSize: 48),
                                                    size: CGSize(width: 150, height: 28), expanded: false)).frame
        #expect(b.minX == 64)
    }
}

/// S-26 (Rev 3): long app menus count as an obstacle, like status items.
@Suite struct MenuDetectionTests {
    let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    @Test func flipAndExtent() {
        // An item at the top left in Accessibility coordinates: y 0, height 30, on a 1080 pt main display.
        let r = MenuGeometry.appKitRect(x: 10, y: 0, width: 40, height: 30, mainHeight: 1080)
        #expect(r == CGRect(x: 10, y: 1050, width: 40, height: 30))
        let items = [CGRect(x: 10, y: 1050, width: 40, height: 30), CGRect(x: 50, y: 1050, width: 900, height: 30),
                     CGRect(x: 0, y: 500, width: 10, height: 10)]   // not in the bar
        #expect(MenuGeometry.menuExtent(items, screen: screen, menuBarHeight: 30) == CGRect(x: 10, y: 1050, width: 940, height: 30))
        #expect(MenuGeometry.menuExtent([], screen: screen, menuBarHeight: 30) == nil)
    }

    @Test func longMenusMakeThePillYield() {
        func place(menuMaxX: CGFloat) -> Placement {
            let menus = MenuGeometry.menuExtent([CGRect(x: 10, y: 1050, width: menuMaxX - 10, height: 30)], screen: screen,
                                                menuBarHeight: 30)!
            return PanelPlacement.place(PlacementInput(position: .inMenuBar, alignment: .centre, screen: screen,
                                                       visible: CGRect(x: 0, y: 0, width: 1920, height: 1050),
                                                       menuBarHeight: 30, hasNotch: false, dock: nil, statusItems: [menus],
                                                       size: CGSize(width: 150, height: 28), expanded: false))
        }
        #expect(place(menuMaxX: 600).pill == .inBar)          // short menus: the full pill
        #expect(place(menuMaxX: 935).pill == .dot)            // reaches the 80 pt pill, not the 22 pt dot
        #expect(place(menuMaxX: 1200).effective == .belowMenuBar)
    }
}

/// S-26: the menu detection controls in Settings (made-up trust states).
@Suite struct MenuDetectionUITests {
    @Test func offIsAlwaysClickableAndAsksThenOpensThePane() {
        let s = MenuDetectionUI.state(granted: false)
        #expect(s.buttonEnabled && s.asksMacOS && s.opensPane)
        #expect(s.status.contains("off") && s.buttonTitle == "Allow menu detection…")
    }

    @Test func onOpensThePaneWithoutAsking() {
        let s = MenuDetectionUI.state(granted: true)
        #expect(s.buttonEnabled && !s.asksMacOS && s.opensPane)
        #expect(s.status.contains("on (") && s.buttonTitle == "Open Accessibility settings")
    }

    @Test func aRemovedGrantShowsOffAgain() {
        // The entry is removed while the app runs: the next read gives false, and the state follows it.
        let reads = [true, false]
        let states = reads.map(MenuDetectionUI.state(granted:))
        #expect(states.last == MenuDetectionUI.state(granted: false) && states.first != states.last)
    }

    @Test func paneURLAndHelp() {
        #expect(MenuDetectionUI.paneURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(MenuDetectionUI.help.contains("build/SessionNotch.app") && MenuDetectionUI.refreshInterval <= 2)
    }
}
