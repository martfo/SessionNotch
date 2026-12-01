import CoreGraphics

/// Sizes shared by the view and the panel controller.
public struct PanelMetrics: Equatable, Sendable {
    public var hasNotch: Bool
    public var notchWidth: CGFloat
    public var notchHeight: CGFloat
    /// The largest panel height that stays inside the screen (AC1.3-5).
    public var maxHeight: CGFloat = 800

    public init(hasNotch: Bool, notchWidth: CGFloat, notchHeight: CGFloat, maxHeight: CGFloat = 800) {
        self.hasNotch = hasNotch; self.notchWidth = notchWidth; self.notchHeight = notchHeight; self.maxHeight = maxHeight
    }

    public var collapsedSize: CGSize {
        hasNotch ? CGSize(width: notchWidth + 120, height: notchHeight) : CGSize(width: 150, height: 28)
    }
    public static let expandedWidth: CGFloat = 460
    public static let rowHeight: CGFloat = 46
    public static let headerHeight: CGFloat = 34
    public static let emptyHeight: CGFloat = 58
    public static let visibleRows = 8

    public func expandedSize(rows: Int) -> CGSize {
        let top = hasNotch ? notchHeight : 0
        let body = rows == 0 ? PanelMetrics.emptyHeight : CGFloat(min(rows, PanelMetrics.visibleRows)) * PanelMetrics.rowHeight
        let h = min(maxHeight, top + PanelMetrics.headerHeight + body + 10)
        return CGSize(width: PanelMetrics.expandedWidth, height: h)
    }
}

