import AppKit
import Combine
import SwiftUI
import SessionNotchCore

/// A borderless panel that never takes focus from the app the user works in.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A hosting view with an always-active tracking area, so hover works while another app is active.
final class HoverHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The alert pulse (AC1.5-1): a Core Animation stroke over the pill. The animation runs in the window server,
/// so a pulse costs the app almost no CPU. It never takes mouse events.
final class PulseView: NSView {
    private let shape = CAShapeLayer()
    var hasNotch = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = nil
        shape.strokeColor = NSColor.systemOrange.cgColor
        shape.lineWidth = 2.5
        shape.opacity = 0
        layer?.addSublayer(shape)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        shape.frame = bounds
        let r = bounds.insetBy(dx: 1.25, dy: 1.25)
        shape.path = CGPath(roundedRect: r, cornerWidth: min(14, r.height / 2), cornerHeight: min(14, r.height / 2), transform: nil)
    }

    func pulse() {
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 0]
        a.keyTimes = [0, 0.4, 1]
        a.duration = 1.0
        shape.add(a, forKey: "pulse")
    }
}

/// What the view needs to draw the pill for the current placement.
@MainActor
final class PanelLayoutState: ObservableObject {
    @Published var pill: Placement.PillStyle = .normal
    @Published var topInset: CGFloat = 0
    @Published var position: PanelPosition = .belowMenuBar
}

@MainActor
final class PanelController {
    let model: AppModel
    private var panel: NotchPanel!
    private var metrics = PanelMetrics(hasNotch: false, notchWidth: 0, notchHeight: 0)
    private let layoutState = PanelLayoutState()
    private var pinnedOpen = false
    private var collapseWork: DispatchWorkItem?
    private var openWork: DispatchWorkItem?
    private var pulseView: PulseView?
    private var bag = Set<AnyCancellable>()
    private var statusTimer: Timer?

    let allowCapture: Bool
    init(model: AppModel, allowCapture: Bool = false) { self.model = model; self.allowCapture = allowCapture }

    /// S-12: the chosen display when it is present, else the display with the menu bar.
    func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let ids = screens.map { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
        return screens[model.panelSettings.displayIndex(available: ids)]
    }

    static func metrics(for screen: NSScreen) -> PanelMetrics {
        let top = screen.safeAreaInsets.top
        let maxHeight = max(120, screen.visibleFrame.height - 24)
        guard top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
            return PanelMetrics(hasNotch: false, notchWidth: 0, notchHeight: 0, maxHeight: maxHeight)
        }
        let notchWidth = screen.frame.width - left.width - right.width
        return PanelMetrics(hasNotch: true, notchWidth: max(0, notchWidth), notchHeight: top, maxHeight: maxHeight)
    }

    /// The wait before the list opens on hover, and before it closes when the pointer leaves.
    static let openDwell: TimeInterval = 0.2
    static let closeDelay: TimeInterval = 0.5

    func show() {
        let p = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        // S-24: the status bar level is above the menu bar (main menu level). The window takes clicks only inside
        // its own frame, so every other click reaches the menus and the status items.
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        // D18, AC1.3-12, S-18: excluded from screen capture in every position.
        p.sharingType = allowCapture ? .readOnly : .none
        panel = p
        rebuild()
        p.orderFrontRegardless()

        model.$expanded.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.layout(animated: true) }
        }.store(in: &bag)
        model.$expanded.removeDuplicates().filter { !$0 }.sink { [weak self] _ in
            DispatchQueue.main.async { self?.pinnedOpen = false }
        }.store(in: &bag)
        model.$pulseToken.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.pulseView?.pulse() }
        }.store(in: &bag)
        // U8: the menu lifts the exclusion for 60 s; then it returns by itself. `--allow-capture` keeps it lifted.
        model.$captureAllowedUntil.removeDuplicates().sink { [weak self] until in
            DispatchQueue.main.async {
                guard let self, let p = self.panel else { return }
                p.sharingType = (self.allowCapture || until != nil) ? .readOnly : .none
            }
        }.store(in: &bag)
        model.rowCountChanged.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.layout(animated: false) }
        }.store(in: &bag)
        // S-8: a settings change takes effect at once.
        model.$panelSettings.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuild() }
        }.store(in: &bag)
        // S-12, S-15: displays, the Dock and the menu bar change the screen parameters.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        // The Dock grows and shrinks with running apps (its span, S-14).
        // didActivate: a new front app brings its own menus (S-26).
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout(animated: false) }
            }
        }
    }

    private func rebuild() {
        guard let screen = targetScreen() else { return }
        let base = PanelController.metrics(for: screen)
        let s = model.panelSettings
        // The notch shapes only a centred top position (S-16, S-28).
        let wraps = base.hasNotch && s.alignment == .centre && (s.position == .belowMenuBar || s.position == .inMenuBar)
        metrics = PanelMetrics(hasNotch: wraps, notchWidth: base.notchWidth, notchHeight: base.notchHeight,
                               maxHeight: base.maxHeight)
        let host = HoverHostingView(rootView: PanelView(model: model, metrics: metrics, layout: layoutState,
                                                        onToggle: { [weak self] in self?.toggle() }))
        host.onHover = { [weak self] inside in self?.hover(inside) }
        let container = NSView()
        host.autoresizingMask = [.width, .height]
        let pulse = PulseView()
        pulse.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.addSubview(pulse)
        pulseView = pulse
        panel.contentView = container
        host.frame = container.bounds
        pulse.frame = container.bounds
        layout(animated: false)
        // S-25: in the menu bar, look at the status items now and then (frames only).
        statusTimer?.invalidate()
        statusTimer = nil
        if s.position == .inMenuBar {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.layout(animated: false) }
            }
        }
    }

    /// The placement input for the current state.
    func placementInput(on screen: NSScreen) -> PlacementInput {
        let s = model.panelSettings
        let base = model.expanded ? metrics.expandedSize(rows: model.rowCount) : metrics.collapsedSize
        let size = model.expanded ? base : PanelPlacement.collapsedSize(s.position, base: base)
        let bar = min(44, max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY))
        var obstacles: [CGRect] = []
        if s.position == .inMenuBar {
            obstacles = StatusItems.frames(on: screen)
            // S-26 (Rev 3): with the user's Accessibility grant, long app menus count too.
            if let menus = MenuDetection.menuExtent(on: screen, menuBarHeight: bar) { obstacles.append(menus) }
        }
        return PlacementInput(position: s.position, alignment: s.alignment, screen: screen.frame,
                              visible: screen.visibleFrame, menuBarHeight: bar,
                              hasNotch: screen.safeAreaInsets.top > 0, dock: DockReader.read(screen: screen),
                              statusItems: obstacles,
                              size: size, expanded: model.expanded)
    }

    private func layout(animated: Bool) {
        guard let screen = targetScreen() else { return }
        let p = PanelPlacement.place(placementInput(on: screen))
        if layoutState.pill != p.pill { layoutState.pill = p.pill }
        if layoutState.topInset != p.topInset { layoutState.topInset = p.topInset }
        if layoutState.position != p.effective { layoutState.position = p.effective }
        panel.setFrame(p.frame, display: true, animate: animated)
    }

    private func toggle() {
        collapseWork?.cancel()
        pinnedOpen.toggle()
        model.expanded = pinnedOpen
    }

    private func hover(_ inside: Bool) {
        collapseWork?.cancel()
        openWork?.cancel()
        if inside {
            guard !model.expanded else { return }
            let w = DispatchWorkItem { [weak self] in self?.model.expanded = true }
            openWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + PanelController.openDwell, execute: w)
        } else if !pinnedOpen {
            // The pin can change before the close runs (a click, or --expanded): check it again then.
            let w = DispatchWorkItem { [weak self] in
                guard let self, !self.pinnedOpen else { return }
                self.model.expanded = false
            }
            collapseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + PanelController.closeDelay, execute: w)
        }
    }

    /// The panel window, for the UI self-test.
    var window: NSPanel { panel }

    /// The panel's window number, for `screencapture -l`.
    var windowNumber: Int { panel.windowNumber }
    var frame: NSRect { panel.frame }
    var pillStyle: Placement.PillStyle { layoutState.pill }

    func setExpanded(_ on: Bool) { collapseWork?.cancel(); openWork?.cancel(); pinnedOpen = on; model.expanded = on }
}

/// S-15: the Dock's edge, auto-hide and tile size from its own settings (read-only), and an estimate of its span.
enum DockReader {
    static func read(screen: NSScreen) -> DockInfo? {
        let app = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(app)
        func value(_ k: String) -> Any? { CFPreferencesCopyAppValue(k as CFString, app) }
        let edge = DockEdge(rawValue: (value("orientation") as? String) ?? "bottom") ?? .bottom
        let autohide = (value("autohide") as? Bool) ?? ((value("autohide") as? Int) == 1)
        let tile = CGFloat((value("tilesize") as? NSNumber)?.doubleValue ?? 48)
        // The span: every Dock item is about one tile. Running regular apps plus kept apps over-counts, which is the
        // safe side; a 25 % margin covers separators and spacing. The Dock is centred on its edge.
        let kept = (value("persistent-apps") as? [Any])?.count ?? 0
        let others = (value("persistent-others") as? [Any])?.count ?? 0
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.count
        let recents = ((value("show-recents") as? Bool) ?? true) ? 3 : 0
        let items = CGFloat(kept + running + others + recents + 2)
        let length = items * tile * 1.25 + 32
        let f = screen.frame
        let mid = edge == .bottom ? f.midX : f.midY
        let full = edge == .bottom ? f.width : f.height
        let span: ClosedRange<CGFloat>? = length >= full ? nil : (mid - length / 2)...(mid + length / 2)
        return DockInfo(edge: edge, autohide: autohide, tileSize: tile, span: span)
    }
}

/// S-25: the frames of other apps' status items in the menu bar of `screen` (window frames only; no names).
enum StatusItems {
    static func frames(on screen: NSScreen) -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let level = Int(CGWindowLevelForKey(.statusWindow))
        let barTop = screen.frame.maxY
        var out: [CGRect] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == level,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            // Window list frames have their origin top left of the main display; turn them into AppKit coordinates.
            let flipped = CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
            if flipped.maxY >= barTop - 1 && flipped.minY >= barTop - 50 && screen.frame.intersects(flipped) {
                out.append(flipped)
            }
        }
        return out
    }
}

/// S-26 (Rev 3): the front app's menu bar extent through the Accessibility API. It asks for the permission only
/// on the user's action in Settings, never at start. It reads only positions and sizes of the menu bar items,
/// never titles or content, and keeps nothing.
@MainActor
enum MenuDetection {
    static var granted: Bool { AXIsProcessTrusted() }

    /// Shows the standard system prompt. The user grants the permission in System Settings.
    static func request() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// S-26: the click in Settings. It asks macOS while off (the prompt shows once per app signature), then opens
    /// the Accessibility pane, so each click has a visible result. The user grants the permission there.
    static func userClicked() {
        let ui = MenuDetectionUI.state(granted: granted)
        if ui.asksMacOS { request() }
        if ui.opensPane, let url = URL(string: MenuDetectionUI.paneURL) { NSWorkspace.shared.open(url) }
    }

    static func menuExtent(on screen: NSScreen, menuBarHeight: CGFloat) -> CGRect? {
        guard granted, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXMenuBarAttribute as CFString, &bar) == .success, let bar,
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        var frames: [CGRect] = []
        for item in items {
            var pos: CFTypeRef?, size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &pos) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                  let pos, let size else { continue }
            var p = CGPoint.zero, s = CGSize.zero
            guard AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { continue }
            frames.append(MenuGeometry.appKitRect(x: p.x, y: p.y, width: s.width, height: s.height, mainHeight: mainHeight))
        }
        return MenuGeometry.menuExtent(frames, screen: screen.frame, menuBarHeight: menuBarHeight)
    }
}
