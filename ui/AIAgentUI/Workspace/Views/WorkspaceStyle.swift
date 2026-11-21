//
//  WorkspaceStyle.swift
//  AIAgentUI
//
//  Session 4. Small shared pieces of the workspace window, all from Theme / Motion tokens:
//  motion constants, run-state colors, chips, the live dot, the step strip, the steer
//  target ring, card surface, buttons and a wrapping chip layout.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

enum WorkspaceMotion {
    /// Layout moves (cards between columns, panels): response 0.4, damping 0.86.
    static let layout = Animation.spring(response: 0.4, dampingFraction: 0.86)
    /// State chips: 0.18 s ease-out.
    static let chip = Animation.easeOut(duration: 0.18)
    /// Staggered list inserts: 30 ms a row, at most six rows deep.
    static func stagger(_ index: Int) -> Double { Double(min(max(index, 0), 6)) * 0.03 }

    static func layout(reduceMotion: Bool) -> Animation { reduceMotion ? Motion.reducedFade : layout }
    static func chip(reduceMotion: Bool) -> Animation { reduceMotion ? Motion.reducedFade : chip }

    static func insert(index: Int, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity.animation(Motion.reducedFade) }
        return .asymmetric(
            insertion: .offset(y: Motion.riseOffset).combined(with: .opacity)
                .animation(layout.delay(stagger(index))),
            removal: .opacity.animation(chip))
    }
}

private struct WorkspaceNowKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// A fixed "now" (Unix ms) for previews and render tests; nil = the live clock.
    var workspaceNowMs: Int? {
        get { self[WorkspaceNowKey.self] }
        set { self[WorkspaceNowKey.self] = newValue }
    }
}

enum RunStateStyle {
    static func color(_ state: RunState) -> Color {
        switch state {
        case .working: return Theme.accent
        case .needsYou: return Theme.warning
        case .done: return Theme.success
        case .failed: return Theme.danger
        case .queued, .paused, .stopped: return Theme.statusIdle
        }
    }
}

extension SteerChip.Tone {
    var color: Color {
        switch self {
        case .accent: return Theme.accent
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .neutral: return Theme.fg2
        case .danger: return Theme.danger
        }
    }
}

struct WorkspaceChip: View {
    let text: String
    let color: Color
    var symbol: String?
    var spinning = false

    init(_ text: String, color: Color, symbol: String? = nil, spinning: Bool = false) {
        self.text = text
        self.color = color
        self.symbol = symbol
        self.spinning = spinning
    }

    init(_ chip: SteerChip) {
        self.init(chip.text, color: chip.tone.color, symbol: chip.symbol, spinning: chip.spinning)
    }

    var body: some View {
        HStack(spacing: 4) {
            if spinning {
                WorkspaceSpinner(size: 10)
            } else if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            }
            Text(verbatim: text).font(Theme.Fonts.badge).lineLimit(1)
        }
        .foregroundStyle(Self.ink(color))
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(color.opacity(Self.washOpacity), in: Capsule())
    }

    static let washOpacity = 0.14
    /// How much of the chip's own color its text keeps; the rest is the palette's text color, so
    /// the text reads at WCAG AA (4.5:1) on the chip's wash in light and dark.
    static let inkShare = 0.45
    @MainActor private static var inks: [Color: Color] = [:]

    /// The chip's text color (cached: chips redraw with their cards).
    @MainActor static func ink(_ color: Color) -> Color {
        if let cached = inks[color] { return cached }
        let ink = color.ink(share: inkShare)
        inks[color] = ink
        return ink
    }
}

/// A small activity spinner; a still symbol in snapshot renders (ImageRenderer can't draw
/// AppKit progress indicators).
struct WorkspaceSpinner: View {
    var size: CGFloat = 16
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        if staticRendering {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: size, height: size)
        } else {
            ProgressView().controlSize(.mini).frame(width: size, height: size)
        }
    }
}

/// "⌘1": the run's number.
struct KeyHint: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(Theme.Fonts.badgeSmall)
            .foregroundStyle(Theme.fg2)
            .padding(.horizontal, 4)
            .frame(height: 16)
            .background(Theme.neutralFillSmall, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

/// A run's state dot; a working run's dot pulses. The pulse is an SF Symbol effect, drawn by
/// the system rather than re-running the view every frame, so eight live dots cost nothing
/// per frame (tokens.md: breathing dot → `.symbolEffect(.pulse)`). Reduce Motion: still.
/// A run's status dot. A live one pulses on a Core Animation layer, so the pulse costs no SwiftUI
/// update and no layout per frame. (A repeating symbol effect inside a run card's 1 s TimelineView
/// rebuilt and laid out every live card on every frame and blanked the window.) Still under
/// Reduce Motion and in snapshots.
struct LiveDot: View {
    let color: Color
    var live = false
    var size: CGFloat = 8
    @ReducedMotion private var reduceMotion
    @Environment(\.staticSnapshotRendering) private var staticRendering

    var body: some View {
        Group {
            #if os(macOS)
            if live && !reduceMotion && !staticRendering {
                PulsingDotLayer(color: NSColor(color))
            } else {
                Circle().fill(color)
            }
            #else
            Circle().fill(color)
            #endif
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

#if os(macOS)
/// The live dot's pulse: an opacity animation the render server runs on the dot's own layer.
struct PulsingDotLayer: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> PulsingDotView { PulsingDotView() }
    func updateNSView(_ view: PulsingDotView, context: Context) { view.color = color }
}

final class PulsingDotView: NSView {
    static let pulseKey = "aiagent.pulse"

    var color: NSColor = .controlAccentColor {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.cgColor }
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let layer, layer.animation(forKey: Self.pulseKey) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: Self.pulseKey)
    }

    /// Clicks go to the card under the dot.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif

/// One segment per step so far; the last one pulses while the run works.
struct StepStrip: View {
    let count: Int
    let live: Bool

    var body: some View {
        HStack(spacing: 2) {
            if count == 0 {
                Capsule().fill(Theme.emptyTrack).frame(height: 3)
            }
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == count - 1 && live ? Theme.accent.opacity(0.45) : Theme.accent)
                    .frame(height: 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// The card surface, with the 2 pt blue ring on the steer target.
struct WorkspaceCardSurface: ViewModifier {
    var isTarget = false
    var isSelected = false
    var radius: CGFloat = Theme.Radius.group
    @Environment(\.colorScheme) private var scheme
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let shadow = Theme.palette(for: scheme).depthSurfaceShadow
        content
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(isTarget ? Theme.accent : (isSelected ? Theme.depthFloatingStroke : Theme.depthSurfaceStroke),
                                  lineWidth: isTarget ? 2 : Theme.Size.hairline)
            }
            .shadow(color: isTarget ? Theme.focusRing : shadow.color.color, radius: isTarget ? 4 : shadow.radius,
                    y: isTarget ? 0 : shadow.y)
            .animation(WorkspaceMotion.chip(reduceMotion: reduceMotion), value: isTarget)
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    enum Kind { case neutral, accent, danger }
    var kind: Kind = .neutral
    var small = true
    /// Stretch to share a row equally (card actions); false keeps the label's width.
    var fill = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(small ? Theme.Fonts.buttonSmall : Theme.Fonts.button)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Self.labelColor(kind))
            .padding(.horizontal, small ? 8 : 12)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: small ? Theme.Size.smallButton - 2 : Theme.Size.button)
            .background(fill(pressed: configuration.isPressed),
                        in: RoundedRectangle(cornerRadius: small ? Theme.Radius.smallButton : Theme.Radius.button))
            .scaleEffect(configuration.isPressed ? Motion.pressScale : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }

    /// The danger label is the chip ink (AA on the neutral fill), not the raw risk color.
    @MainActor static func labelColor(_ kind: Kind) -> Color {
        kind == .accent ? Theme.onFill : (kind == .danger ? WorkspaceChip.ink(Theme.danger) : Theme.fg1)
    }

    private func fill(pressed: Bool) -> Color {
        switch kind {
        case .accent: return pressed ? Theme.accent.opacity(0.85) : Theme.accent
        case .neutral, .danger: return pressed ? Theme.neutralFillHover : Theme.neutralFill
        }
    }
}

/// Chips that wrap onto more lines.
struct ChipFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        if let width = proposal.width, width.isFinite {
            return CGSize(width: width, height: height)
        }
        // A maximum-size probe asks for our widest row, even when its proposed width is infinite.
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = clamped(subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    /// A chip never grows past the row: its text truncates instead.
    private func clamped(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard width.isFinite, ideal.width > width else { return ideal }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = clamped(subviews[index], width: width)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
