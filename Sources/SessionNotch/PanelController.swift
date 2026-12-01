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

@MainActor
final class PanelController {
    let model: AppModel
    private var panel: NotchPanel!
    private var metrics = PanelMetrics(hasNotch: false, notchWidth: 0, notchHeight: 0)
    private var pinnedOpen = false
    private var collapseWork: DispatchWorkItem?
    private var openWork: DispatchWorkItem?
    private var pulseView: PulseView?
    private var bag = Set<AnyCancellable>()

    let allowCapture: Bool
    init(model: AppModel, allowCapture: Bool = false) { self.model = model; self.allowCapture = allowCapture }

    /// The screen that holds the menu bar (AC1.3-15).
    static func targetScreen() -> NSScreen? { NSScreen.screens.first }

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
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        // D18, AC1.3-12: excluded from screen capture where macOS honours it. `--allow-capture` is for the
        // build session's own screenshots only.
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
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    private func rebuild() {
        guard let screen = PanelController.targetScreen() else { return }
        metrics = PanelController.metrics(for: screen)
        let host = HoverHostingView(rootView: PanelView(model: model, metrics: metrics, onToggle: { [weak self] in self?.toggle() }))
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
    }

    private func frame(on screen: NSScreen) -> NSRect {
        let size = model.expanded ? metrics.expandedSize(rows: model.rowCount) : metrics.collapsedSize
        let x = screen.frame.midX - size.width / 2
        let top = metrics.hasNotch ? screen.frame.maxY : screen.visibleFrame.maxY - 4   // below the menu bar
        return NSRect(x: x.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)
    }

    private func layout(animated: Bool) {
        guard let screen = PanelController.targetScreen() else { return }
        panel.setFrame(frame(on: screen), display: true, animate: animated)
    }

    private func toggle() {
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
            let w = DispatchWorkItem { [weak self] in self?.model.expanded = false }
            collapseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + PanelController.closeDelay, execute: w)
        }
    }

    /// The panel window, for the UI self-test.
    var window: NSPanel { panel }

    /// The panel's window number, for `screencapture -l`.
    var windowNumber: Int { panel.windowNumber }
    var frame: NSRect { panel.frame }

    func setExpanded(_ on: Bool) { pinnedOpen = on; model.expanded = on }
}
