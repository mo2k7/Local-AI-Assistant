//
//  NotesDrawerStyle.swift
//  AIAgentUI
//
//  Redesign T08: colours, fonts and small shared pieces of the notes drawer
//  (reference/NotesPanel.anatomy.md). Colours come from `Theme` only.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

enum NotesDrawerStyle {
    // MARK: Sizes (anatomy, variant b)

    static let drawerWidth: CGFloat = 600
    static let listWidth: CGFloat = 228
    static let radius: CGFloat = 16
    static let headerHeight: CGFloat = 48
    static let searchWidth: CGFloat = 200
    static let tagRowMaxHeight: CGFloat = 62
    static let toastBottom: CGFloat = 22
    static let toastDuration: Duration = .seconds(2)

    // MARK: Fonts (anatomy `font:` lines)

    static let title = Font.system(size: 14, weight: .semibold)
    static let count = Font.system(size: 11.5, weight: .medium)
    static let search = Font.system(size: 12.5, weight: .regular)
    static let chip = Font.system(size: 11.5, weight: .medium)
    static let sectionHead = Font.system(size: 10, weight: .semibold)
    static let sectionCount = Font.system(size: 11, weight: .medium)
    static let rowTitle = Font.system(size: 12.5, weight: .semibold)
    static let rowSub = Font.system(size: 11, weight: .regular)
    static let empty = Font.system(size: 12.5, weight: .regular)
    static let typeChip = Font.system(size: 11, weight: .semibold)
    static let readerButton = Font.system(size: 11.5, weight: .semibold)
    static let readerTitle = Font.system(size: 19, weight: .bold)
    static let meta = Font.system(size: 11.5, weight: .regular)
    static let fromLink = Font.system(size: 11.5, weight: .medium)
    static let toast = Font.system(size: 12.5, weight: .medium)
    static let handle = Font.system(size: 11.5, weight: .semibold)
    static let handleCount = Font.system(size: 10.5, weight: .medium).monospaced()

    // MARK: Colours

    /// `--info` (#5856D6 / #5E5CE6) for Comparison notes (`Theme.info`, F1).
    static var info: Color { Theme.info }

    static func toneColor(_ tone: NoteKind.Tone) -> Color {
        switch tone {
        case .accent: return Theme.accent
        case .success: return Theme.statusStreaming
        case .info: return info
        case .warning: return Theme.warning
        case .toolCall: return Theme.statusToolCall
        case .neutral: return Theme.fg2
        }
    }

    /// Logic `tile(t)`: neutral types get `fg-1` 7% and `fg-1` ink; the rest their colour
    /// at 14%, with ink at 72% (warning 62%).
    static func tileBackground(_ kind: NoteKind) -> Color {
        kind.tone == .neutral ? Theme.neutralFill : toneColor(kind.tone).tint(14)
    }

    static func tileForeground(_ kind: NoteKind) -> Color {
        switch kind.tone {
        case .neutral: return Theme.fg1
        case .warning: return Theme.warning.ink(share: 0.62)
        default: return toneColor(kind.tone).ink
        }
    }
}

// MARK: - Line height

extension View {
    /// CSS `line-height` for a single-size font: adds the extra leading SwiftUI
    /// doesn't (`lineHeight − 1.2 × size`, the system font's own leading) between lines,
    /// and half of it above the first and below the last line, as CSS half-leading does.
    /// A block of n lines is then `n × lineHeight × size` tall.
    func notesLineHeight(_ multiple: CGFloat, size: CGFloat) -> some View {
        let extra = max(0, (multiple - 1.2) * size)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}

// MARK: - Hover fill

/// A plain button whose background follows hover (150 ms) and press.
struct NotesHoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 7
    var fill: Color = .clear
    var hoverFill: Color = Theme.fg1.opacity(0.08)
    var foreground: Color = Theme.fg2
    var hoverForeground: Color = Theme.fg1
    var stroke: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, style: self)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let style: NotesHoverButtonStyle
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
            let active = (hovering || configuration.isPressed) && isEnabled
            configuration.label
                .foregroundStyle(active ? style.hoverForeground : style.foreground)
                .background(shape.fill(active ? style.hoverFill : style.fill))
                .overlay {
                    if let stroke = style.stroke {
                        shape.strokeBorder(stroke, lineWidth: Theme.Size.hairline)
                    }
                }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(Motion.hover, value: active)
        }
    }
}

// MARK: - Flow layout

/// Wrapping row (CSS `flex-wrap: wrap`). With `maxHeight`, lines that don't fit
/// are placed below the bounds; the caller clips them (the tag row's `max-height: 62px`).
struct NotesFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat? = nil
    var maxHeight: CGFloat? = nil
    var alignment: VerticalAlignment = .center

    private func lines(for subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var lines: [[(index: Int, size: CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append((index, CGSize(width: min(size.width, width), height: size.height)))
            x += size.width + spacing
        }
        return lines
    }

    private func visibleHeight(_ lines: [[(index: Int, size: CGSize)]]) -> CGFloat {
        var height: CGFloat = 0
        let gap = lineSpacing ?? spacing
        for (i, line) in lines.enumerated() {
            let lineHeight = line.map(\.size.height).max() ?? 0
            let next = height + (i > 0 ? gap : 0) + lineHeight
            if let maxHeight, next > maxHeight { break }
            height = next
        }
        return height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = lines(for: subviews, width: width)
        // Keep the arithmetic concrete: the nested key-path/map/reduce expression
        // exceeds the stable compiler's inference budget on the full app target.
        let lineWidths: [CGFloat] = lines.map { line -> CGFloat in
            let itemWidths: [CGFloat] = line.map { item in item.size.width }
            let itemWidth = itemWidths.reduce(CGFloat.zero, +)
            let gapWidth = spacing * CGFloat(max(0, line.count - 1))
            return itemWidth + gapWidth
        }
        let usedWidth: CGFloat = lineWidths.max() ?? 0
        return CGSize(width: proposal.width ?? usedWidth, height: visibleHeight(lines))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = lines(for: subviews, width: bounds.width)
        let gap = lineSpacing ?? spacing
        var y = bounds.minY
        for line in lines {
            let lineHeight = line.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in line {
                let dy: CGFloat
                switch alignment {
                case .top: dy = 0
                case .bottom: dy = lineHeight - item.size.height
                default: dy = (lineHeight - item.size.height) / 2
                }
                subviews[item.index].place(at: CGPoint(x: x, y: y + dy), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += lineHeight + gap
        }
    }
}

// MARK: - Fraction columns

/// CSS grid columns in `fr` units (`minmax(0,1.1fr) minmax(0,1fr) …`): each cell
/// gets its share of the width; the row is as tall as its tallest cell.
struct NotesFractionRow: Layout {
    var fractions: [CGFloat]
    var spacing: CGFloat = 0

    private func widths(_ total: CGFloat, count: Int) -> [CGFloat] {
        let fr = (0..<count).map { $0 < fractions.count ? fractions[$0] : 1 }
        let sum = fr.reduce(0, +)
        let available = max(0, total - spacing * CGFloat(max(0, count - 1)))
        return fr.map { sum > 0 ? available * $0 / sum : 0 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 400
        let w = widths(total, count: subviews.count)
        let height = subviews.indices.map { subviews[$0].sizeThatFits(ProposedViewSize(width: w[$0], height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width, count: subviews.count)
        var x = bounds.minX
        for index in subviews.indices {
            subviews[index].place(at: CGPoint(x: x, y: bounds.minY),
                                  proposal: ProposedViewSize(width: w[index], height: bounds.height))
            x += w[index] + spacing
        }
    }
}

// MARK: - Vertical text

/// Lays out one subview with its width and height swapped, for text the caller
/// rotates 90° (CSS `writing-mode: vertical-rl; transform: rotate(180deg)`).
struct NotesVerticalTextLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let first = subviews.first else { return .zero }
        let size = first.sizeThatFits(.unspecified)
        return CGSize(width: size.height, height: size.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        let size = first.sizeThatFits(.unspecified)
        first.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(size))
    }
}

// MARK: - Toast

/// The drawer's confirmation pill (anatomy `toast`): height 30, capsule, `input-bg`,
/// floating stroke and shadow, check in `success`. Hides after 2 s (presentation only).
struct NotesToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Icon(.check, size: 12, weight: .semibold)
                .foregroundStyle(Theme.success)
            Text(text)
                .font(NotesDrawerStyle.toast)
                .foregroundStyle(Theme.fg1)
                .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 30)
        .background(Capsule().fill(Theme.inputBackground))
        .overlay(Capsule().strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
        .themeShadow(.floating)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Scroll (snapshot-safe)

/// A vertical scroll view, or a clipped stack when rendering a static snapshot
/// (`ImageRenderer` can't draw `ScrollView`).
struct NotesScroll<Content: View>: View {
    @Environment(\.staticSnapshotRendering) private var staticRendering
    @ViewBuilder var content: () -> Content

    var body: some View {
        if staticRendering {
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView(.vertical) { content() }
                .scrollIndicators(.automatic)
        }
    }
}
