import AppKit
import SwiftUI
import SessionNotchCore

enum Palette {
    static let alert = Color.orange
    static let works = Color(red: 0.35, green: 0.65, blue: 1.0)
    static let done = Color(white: 0.6)
    static let unknown = Color(white: 0.45)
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
    let onToggle: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            if model.expanded { expanded } else { collapsed }
        }
        .clipShape(shape)
    }

    private var shape: some Shape {
        UnevenRoundedRectangle(topLeadingRadius: metrics.hasNotch ? 0 : 14,
                               bottomLeadingRadius: 14, bottomTrailingRadius: 14,
                               topTrailingRadius: metrics.hasNotch ? 0 : 14, style: .continuous)
    }

    // MARK: Collapsed pill (AC1.3-14)

    private var collapsed: some View {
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
            // U5: "done" is counted only while done rows are shown.
            Text(verbatim: "\(model.worksCount) work" + (model.unknownCount > 0 ? " · \(model.unknownCount) unknown" : "")
                 + (model.filter.showDone ? " · \(model.doneCount) done" : "")).font(.system(size: 11)).foregroundStyle(.secondary)
            if model.captureAllowedUntil != nil {
                // U8: a clear mark while the panel can be captured.
                Text(verbatim: "● screenshots on").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.red)
            }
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
            Circle().fill(Palette.color(session.state)).frame(width: 9, height: 9)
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
                    .foregroundStyle(text.state == "could not open" ? Color.red : Palette.color(session.state))
                Text(verbatim: text.age).font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.5)).monospacedDigit()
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
