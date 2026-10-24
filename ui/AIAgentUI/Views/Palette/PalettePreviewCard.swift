//
//  PalettePreviewCard.swift
//  AIAgentUI
//
//  Redesign T03: the preview card that sits beside the panel (anatomy `pvShow`
//  block, variant b: 318 pt wide, max 560 pt, radius 12, input-bg material,
//  floating stroke and shadow). It describes the selected item before you act.
//

#if os(macOS)
import SwiftUI

enum PaletteMetrics {
    /// Panel-side layout (variant b `g`): the list sits 52 pt from the panel top, 10 pt in.
    static let listTop: CGFloat = 52
    static let listInset: CGFloat = 10
    static let listMaxHeight: CGFloat = 560
    static let listRadius: CGFloat = 12
    /// The preview card (`pg`): 318 wide, max 560 tall, 12 pt from the panel's edge.
    static let cardWidth: CGFloat = 318
    static let cardMaxHeight: CGFloat = 560
    static let cardGap: CGFloat = 12
    static let cardRadius: CGFloat = 12
    /// `0 24px 48px rgba(0,0,0,.12)`, the second shadow on the list and the card.
    static let deepShadow = ThemeShadow(y: 24, blur: 48, color: ThemeRGBA(0, 0, 0, 0.12))
    /// The scrim over the panel: `panel-bg` at 55%.
    static let scrimShare: Double = 0.55
    /// The toast sits 118 pt above the panel's bottom.
    static let toastBottom: CGFloat = 118
}

extension PaletteTone {
    var color: Color {
        switch self {
        case .accent: return Theme.accent
        case .toolCall: return Theme.statusToolCall
        case .streaming: return Theme.statusStreaming
        case .info: return Theme.info
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .danger: return Theme.danger
        case .ink: return Theme.fg1
        }
    }
}

/// Tile colours shared by the list rows and the card header:
/// tone at 13% with ink glyph, or `fg-1` at 6% with `fg-2` glyph.
struct PaletteTile: View {
    let icon: IconKey
    let tone: PaletteTone?
    var side: CGFloat = 24
    var radius: CGFloat = 6
    var iconSize: CGFloat = 13

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Icon(icon, size: iconSize, weight: .medium)
            .foregroundStyle(tone.map { $0.color.ink } ?? Theme.fg2)
            .frame(width: side, height: side)
            .background(shape.fill(tone.map { $0.color.tint(13) } ?? Theme.fg1.tint(6)))
    }
}

/// The card's content. Also drawn directly in Previews and snapshots.
struct PalettePreviewCard: View {
    let item: PaletteItem
    /// The options listed for `preview.optionsMenu`.
    var options: PaletteMenu?
    /// Runs the item (`alt` = the ⌘⏎ action).
    var onRun: @MainActor (_ alt: Bool) -> Void = { _ in }

    var body: some View {
        PalettePreviewCardBody(item: item, options: options, onRun: onRun)
            .frame(width: PaletteMetrics.cardWidth, alignment: .topLeading)
            .background(PaletteCardBackground(radius: PaletteMetrics.cardRadius))
    }
}

/// `input-bg` over a material (blur 24 + saturate), 0.5 floating stroke, both shadows.
struct PaletteCardBackground: View {
    let radius: CGFloat
    var showsShadow: Bool = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(.regularMaterial)
            shape.fill(Theme.inputBackground)
            shape.strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline)
        }
        .modifier(PaletteShadows(enabled: showsShadow))
    }
}

private struct PaletteShadows: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.themeShadow(.floating).themeShadow(PaletteMetrics.deepShadow)
        } else {
            content
        }
    }
}

/// CSS line boxes for the palette's text (Palette.anatomy.md `font: … size/line-height`).
enum PaletteText {
    /// The height SwiftUI `Text` gives one line of this font on macOS: the ascender and
    /// descender each rounded up, plus the font's leading (measured: 12 pt → 15, 13 → 16).
    static func naturalLineHeight(_ size: CGFloat, weight: NSFont.Weight = .regular,
                                  monospaced: Bool = false) -> CGFloat {
        let font = monospaced
            ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        return font.ascender.rounded(.up) + (-font.descender).rounded(.up) + font.leading
    }

    /// The extra space a CSS `line-height` adds over the natural line.
    static func extraLeading(_ multiple: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular,
                             monospaced: Bool = false) -> CGFloat {
        max(0, multiple * size - naturalLineHeight(size, weight: weight, monospaced: monospaced))
    }

    /// A `line-height:1` box: the font size plus its vertical padding (e.g. `11px/1` with
    /// `padding:4px` is 19 pt). SwiftUI would otherwise use the taller natural line.
    static func box(_ size: CGFloat, padding: CGFloat) -> CGFloat { size + 2 * padding }
}

extension View {
    /// A CSS `line-height` on a palette text: the extra leading between lines, plus half of
    /// it above and below, so single lines keep their half-leading too (Q-03-3).
    func paletteLineHeight(_ multiple: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular,
                           monospaced: Bool = false) -> some View {
        let extra = PaletteText.extraLeading(multiple, size: size, weight: weight, monospaced: monospaced)
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }
}

/// The card's padded column (`padding:14px; gap:12px`).
struct PalettePreviewCardBody: View {
    let item: PaletteItem
    var options: PaletteMenu?
    var onRun: @MainActor (_ alt: Bool) -> Void = { _ in }

    private var preview: PalettePreview { item.preview }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let chip = item.chip {
                Text(chip.text)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(chip.tone.color.ink)
                    .padding(.horizontal, 8)
                    .frame(height: PaletteText.box(11, padding: 4))
                    .background(Capsule().fill(chip.tone.color.tint(14)))
            }
            if let thumb = preview.thumb { thumbView(thumb) }
            if let quote = preview.quote {
                Text(quote)
                    .font(.system(size: 13))
                    .paletteLineHeight(1.45, size: 13)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fg1.tint(5)))
            }
            if let desc = preview.desc ?? item.unavailableReason {
                Text(desc)
                    .font(.system(size: 12.5))
                    .paletteLineHeight(1.5, size: 12.5)
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let options, !options.items.isEmpty { optionsView(options) }
            if !preview.facts.isEmpty { factsView }
            if !preview.list.isEmpty { listView }
            if let mono = preview.mono { monoView(mono) }
            if let note = preview.note { noteView(note) }
            // `<div style="flex:1">` (Palette.anatomy.md:206): a zero-height item in a
            // content-sized column, so it adds one more 12 pt gap above the buttons.
            Color.clear.frame(height: 0).accessibilityHidden(true)
            buttons
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            PaletteTile(icon: item.icon, tone: item.tone, side: 32, radius: 8, iconSize: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(preview.title ?? item.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .paletteLineHeight(1.25, size: 14.5, weight: .semibold)
                    .tracking(-0.1)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                if let sub = preview.subtitle ?? item.subtitle {
                    Text(sub)
                        .font(.system(size: 12))
                        .paletteLineHeight(1.35, size: 12)
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 1)
        }
    }

    // MARK: Blocks

    private func thumbView(_ label: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            PaletteStripes()
                .clipShape(shape)
            Text(label)
                .font(.system(size: 10.5, weight: .medium).monospaced())
                .foregroundStyle(Theme.fg2)
                .padding(.horizontal, 6)
                .frame(height: PaletteText.box(10.5, padding: 3))
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.inputBackground))
                .padding(8)
        }
        .frame(height: 112)
        .frame(maxWidth: .infinity)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private func optionsView(_ menu: PaletteMenu) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(spacing: 2) {
            ForEach(menu.items) { option in
                HStack(spacing: 8) {
                    Group {
                        if option.isCurrent {
                            Icon(.check, size: 12, weight: .bold)
                        } else {
                            Color.clear
                        }
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(width: 14, height: 12, alignment: .leading)
                    Text(option.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.fg1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let key = option.shortcut {
                        Text(key)
                            .font(.system(size: 11).monospaced())
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(option.isCurrent ? Theme.accent.tint(8) : Theme.clear))
            }
        }
        .padding(3)
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private var factsView: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(Array(preview.facts.enumerated()), id: \.offset) { _, fact in
                GridRow {
                    Text(fact.key)
                        .font(.system(size: 12))
                        .paletteLineHeight(1.4, size: 12)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                        .frame(minWidth: 72, alignment: .leading)
                    Text(fact.value)
                        .font(fact.isMono ? .system(size: 11.5).monospaced() : .system(size: 12))
                        .paletteLineHeight(1.4, size: fact.isMono ? 11.5 : 12, monospaced: fact.isMono)
                        .foregroundStyle(Theme.fg1)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var listView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = preview.listTitle {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.fg2)
                    .padding(.bottom, 5)
            }
            ForEach(Array(preview.list.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    Icon(row.icon, size: 11, weight: .semibold)
                        .foregroundStyle(row.tone?.color ?? Theme.fg2)
                        .frame(width: 14)
                    Text(row.text)
                        .font(.system(size: 12))
                        .paletteLineHeight(1.35, size: 12)
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !row.meta.isEmpty {
                        Text(row.meta)
                            .font(.system(size: 11).monospaced())
                            .foregroundStyle(Theme.fg2)
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func monoView(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .font(.system(size: 11.5).monospaced())
                .paletteLineHeight(1.6, size: 11.5, monospaced: true)
                .foregroundStyle(Theme.fg1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Theme.fg1.tint(6)))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
    }

    private func noteView(_ note: PaletteNote) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Icon(note.icon, size: 12, weight: .semibold)
                .foregroundStyle(note.tone?.color ?? Theme.fg2)
                .padding(.top, 2)
            Text(note.text)
                .font(.system(size: 12))
                .paletteLineHeight(1.45, size: 12)
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        PaletteWrapLayout(spacing: 6) {
            Button { onRun(false) } label: {
                PaletteButtonLabel(label: item.verb, key: PaletteCopy.returnKey)
            }
            .buttonStyle(PaletteCardButtonStyle(primary: true))
            .focusable(false)
            .disabled(!item.isEnabled)
            if let alt = item.alt {
                Button { onRun(true) } label: {
                    PaletteButtonLabel(label: alt.label, key: PaletteCopy.commandReturnKey)
                }
                .buttonStyle(PaletteCardButtonStyle(primary: false))
                .focusable(false)
                .disabled(!item.isEnabled)
            }
        }
    }
}

private struct PaletteButtonLabel: View {
    let label: String
    let key: String

    var body: some View {
        HStack(spacing: 7) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Text(key)
                .font(.system(size: 10.5, weight: .medium).monospaced())
                .opacity(0.7)
        }
        .fixedSize()
    }
}

/// `display:flex; flex-wrap:wrap; gap:6px`: buttons keep their width and wrap.
struct PaletteWrapLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// Card buttons: height 28, padding 0 11, radius 7. Primary: blue fill, white text.
/// Secondary: `fg-1` 7% fill, 0.5 glass stroke. Not keyboard-focusable: the keyboard
/// path is ⏎ / ⌘⏎ in the search field.
private struct PaletteCardButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .foregroundStyle(primary ? Theme.onFill : Theme.fg1)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(shape.fill(primary ? Theme.accent : Theme.neutralFill))
            .overlay(shape.strokeBorder(primary ? Theme.clear : Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? Motion.pressScale : 1)
            .contentShape(shape)
    }
}

/// `repeating-linear-gradient(135deg, fg-1 4% 0 8px, transparent 8px 16px)`.
private struct PaletteStripes: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 16
            let band: CGFloat = 8 * 2.squareRoot()
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + band, y: size.height))
                path.addLine(to: CGPoint(x: x + band + size.height, y: 0))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                path.closeSubpath()
                context.fill(path, with: .color(Theme.fg1.tint(4)))
                x += step * 2.squareRoot()
            }
        }
    }
}
#endif
