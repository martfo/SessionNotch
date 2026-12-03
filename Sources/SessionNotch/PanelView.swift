import AppKit
import SwiftUI
import SessionNotchCore

enum Palette {
    static let alert = Color.orange
    static let works = Color(red: 0.35, green: 0.65, blue: 1.0)
    static let done = Color(white: 0.6)
    static let unknown = Color(white: 0.45)
    /// W-3: a row that has waited longer than the user's limit.
    static let longWait = Color(red: 1.0, green: 0.36, blue: 0.32)
    /// W-4-3: a wait the user visited: a quiet colour.
    static let seen = Color(red: 0.72, green: 0.62, blue: 0.48)
    static func color(_ s: SessionState) -> Color {
        switch s {
        case .waits: return alert
        case .works: return works
        case .done: return done
        case .unknown: return unknown
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    let metrics: PanelMetrics
    @ObservedObject var layout: PanelLayoutState
    let onToggle: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            if model.expanded { expanded } else { collapsed }
        }
        .clipShape(shape)
    }

    /// A shape flush with the top edge only where the panel meets the top of the screen (notch, menu bar).
    private var flushTop: Bool { metrics.hasNotch || (layout.position == .inMenuBar && (model.expanded || layout.pill != .dot)) }

    private var shape: some Shape {
        let r: CGFloat = layout.pill == .inBar && !model.expanded ? 7 : (layout.pill == .dot && !model.expanded ? 11 : 14)
        return UnevenRoundedRectangle(topLeadingRadius: flushTop && model.expanded ? 0 : r,
                                      bottomLeadingRadius: r, bottomTrailingRadius: r,
                                      topTrailingRadius: flushTop && model.expanded ? 0 : r, style: .continuous)
    }

    // MARK: Collapsed pill (AC1.3-14, S-19, S-24, S-25)

    @ViewBuilder private var collapsed: some View {
        switch layout.pill {
        case .upright: upright
        case .dot: dot
        case .inBar: inBar
        case .normal: horizontal
        }
    }

    /// S-19: the counts stacked on a side edge.
    private var upright: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold))
            Text(verbatim: "\(model.worksCount)").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .accessibilityLabel("\(model.worksCount) sessions work")
            if model.waitsCount > 0 {
                Circle().fill(Palette.alert).frame(width: 8, height: 8)
                Text(verbatim: "\(model.waitsCount)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.alert)
                    .accessibilityLabel("\(model.waitsCount) sessions wait for you")
            }
            seenCount(12)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }

    /// W-4-3: the visited waits, after the unseen ones, in the quiet colour. Nothing when there are none.
    @ViewBuilder private func seenCount(_ size: CGFloat) -> some View {
        if model.seenWaitsCount > 0 {
            Text(verbatim: "\(model.seenWaitsCount)").font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.seen)
                .accessibilityLabel("\(model.seenWaitsCount) seen sessions wait")
        }
    }

    /// S-24: a compact pill inside the menu bar.
    private var inBar: some View {
        HStack(spacing: 5) {
            Text(verbatim: "\(model.worksCount)").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .accessibilityLabel("\(model.worksCount) sessions work")
            if model.waitsCount > 0 {
                Circle().fill(Palette.alert).frame(width: 7, height: 7)
                Text(verbatim: "\(model.waitsCount)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.alert)
                    .accessibilityLabel("\(model.waitsCount) sessions wait for you")
            }
            seenCount(11)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }

    /// S-25: a dot when status items crowd the centre: orange while a session waits.
    private var dot: some View {
        Circle().fill(model.waitsCount > 0 ? Palette.alert : (model.worksCount > 0 ? Palette.works : Palette.done))
            .frame(width: 10, height: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .accessibilityLabel("\(model.waitsCount) sessions wait, \(model.worksCount) work")
    }

    private var horizontal: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold))
            Text(verbatim: "\(model.worksCount)").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .accessibilityLabel("\(model.worksCount) sessions work")
            if metrics.hasNotch { Spacer(minLength: metrics.notchWidth) } else { Spacer(minLength: 4) }
            if model.waitsCount > 0 {
                HStack(spacing: 3) {
                    Circle().fill(Palette.alert).frame(width: 8, height: 8)
                    Text(verbatim: "\(model.waitsCount)").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(Palette.alert)
                .accessibilityLabel("\(model.waitsCount) sessions wait for you")
            }
            seenCount(11)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }

    // MARK: Expanded list

    private var expanded: some View {
        VStack(spacing: 0) {
            if metrics.hasNotch { Color.clear.frame(height: metrics.notchHeight) }
            if layout.topInset > 0 { Color.clear.frame(height: layout.topInset) }   // S-23: the menu bar strip
            header
            if model.sessions.isEmpty {
                empty
            } else if model.sessions.count > PanelMetrics.visibleRows {
                ScrollView(.vertical, showsIndicators: true) { rows }   // AC1.3-5
            } else {
                rows
            }
            Spacer(minLength: 0)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(verbatim: "Claude Code sessions").font(.system(size: 12, weight: .semibold))
            Spacer()
            if model.waitsCount > 0 {
                Text(verbatim: "\(model.waitsCount) wait").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.alert)
            }
            if model.seenWaitsCount > 0 {
                Text(verbatim: "\(model.seenWaitsCount) seen").font(.system(size: 11)).foregroundStyle(Palette.seen)
            }
            // U5: "done" is counted only while done rows are shown.
            Text(verbatim: "\(model.worksCount) work" + (model.unknownCount > 0 ? " · \(model.unknownCount) unknown" : "")
                 + (model.filter.showDone ? " · \(model.doneCount) done" : "")).font(.system(size: 11)).foregroundStyle(.secondary)
            if model.captureAllowedUntil != nil {
                // U8: a clear mark while the panel can be captured.
                Text(verbatim: "● screenshots on").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.red)
            }
            // S-7: the same menu as the menu bar item, at the right end of the header in every position.
            Button(action: { model.showMenu?() }) {
                Image(systemName: "ellipsis.circle").font(.system(size: 14)).foregroundStyle(Color.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("SessionNotch menu")
            .help("SessionNotch menu")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: PanelMetrics.headerHeight)
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
    }

    private var empty: some View {
        VStack(spacing: 3) {
            // U5: with no visible row, say so plainly.
            Text(verbatim: model.lastHookEventWall == nil && model.rowCountAll == 0
                 ? "No event since \(RowText.hhmm(model.startWall))" : "No session works or waits").font(.system(size: 12))
            if model.hooksInstalled == false {
                Text(verbatim: "Hooks not installed").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.alert)
            }
        }
        .foregroundStyle(Color.white.opacity(0.7))
        .frame(maxWidth: .infinity)
        .frame(height: PanelMetrics.emptyHeight)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(model.sessions) { s in
                Row(session: s, text: model.text(for: s), clickable: s.hasDesktopID,
                    onOpen: { model.open(s) }, onHide: { model.hide(s) })
            }
        }
    }
}

private struct Row: View {
    let session: Session
    let text: RowText
    let clickable: Bool
    let onOpen: () -> Void
    let onHide: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(text.seen ? Palette.seen : text.longWait ? Palette.longWait : Palette.color(session.state))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                // Text(verbatim:) never parses Markdown or links (AC1.4-5).
                if let p = text.primary { Text(verbatim: p).font(.system(size: 12.5, weight: .medium)).lineLimit(1) }
                if let s = text.secondary {
                    Text(verbatim: s).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: text.state).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(text.state == "could not open" ? Color.red : text.seen ? Palette.seen
                                     : text.longWait ? Palette.longWait : Palette.color(session.state))
                // W-3: a waiting row's age is its waiting time; past the limit it takes the long-wait colour.
                Text(verbatim: text.age).font(.system(size: 10.5, weight: text.longWait ? .semibold : .regular))
                    .foregroundStyle(text.longWait ? Palette.longWait : Color.white.opacity(0.5)).monospacedDigit()
                    .accessibilityLabel(text.longWait ? "long wait, " + text.age : text.age)
            }
            Button(action: onHide) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.45))
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .accessibilityLabel("Hide this row")
            .help("Hide this row")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: PanelMetrics.rowHeight)
        .background(hovering && clickable ? Color.white.opacity(0.07) : Color.clear)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            // AC1.4-2: only a row with a desktop id changes the pointer.
            guard clickable else { return }
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onTapGesture { if clickable { onOpen() } }
    }
}
