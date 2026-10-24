//
//  SegmentedPill.swift
//  AIAgentUI
//
//  Redesign (T00): the prototypes' segmented control. Track `fg-1` 7%,
//  padding 2, radius 7, gap 2. Segment height 22, padding 0 9, radius 5,
//  600 11.5 pt. Selected = `input-bg` + shadow 0 1 2 @13%, `fg-1` text;
//  others `fg-2`. A disabled segment is at 35% with a tooltip and can't be
//  chosen. The selection slides (150 ms snappy; a fade under Reduce Motion).
//
//  Options (additive, defaults unchanged):
//  - `Segment.badge`: a quieter trailing count, 500 weight `fg-2`, 5 pt after the title.
//  - `metrics: .tall`: 26 pt segments, radius 6 in an 8 pt track (Receipt tabs).
//  - `fillsWidth`: segments share the row (`flex: 1 0 auto`), never below their natural width.
//

import SwiftUI

struct SegmentedPill<Value: Hashable>: View {
    struct Segment: Identifiable {
        let value: Value
        let title: String
        var icon: IconKey?
        var isDisabled: Bool
        /// Tooltip; for a disabled segment, why it can't be chosen.
        var help: String?
        /// A quieter trailing count ("48"), drawn 500 weight in `fg-2`.
        var badge: String?

        var id: Value { value }

        init(_ value: Value, title: String, icon: IconKey? = nil, isDisabled: Bool = false, help: String? = nil,
             badge: String? = nil) {
            self.value = value
            self.title = title
            self.icon = icon
            self.isDisabled = isDisabled
            self.help = help
            self.badge = badge
        }
    }

    /// Segment height and radii.
    enum Metrics: Hashable, Sendable {
        /// 22 pt segments, radius 5 in a 7 pt track (the default).
        case regular
        /// 26 pt segments, radius 6 in an 8 pt track (Receipt.anatomy.md tabs).
        case tall

        var height: CGFloat {
            switch self {
            case .regular: return Theme.Size.segment
            case .tall: return 26
            }
        }

        var segmentRadius: CGFloat {
            switch self {
            case .regular: return Theme.Radius.segment
            case .tall: return 6
            }
        }

        var trackRadius: CGFloat {
            switch self {
            case .regular: return Theme.Radius.segmentTrack
            case .tall: return 8
            }
        }
    }

    @Binding var selection: Value
    let segments: [Segment]
    var metrics: Metrics
    var fillsWidth: Bool
    @Namespace private var thumb
    @ReducedMotion private var reduceMotion

    init(selection: Binding<Value>, segments: [Segment], metrics: Metrics = .regular, fillsWidth: Bool = false) {
        self._selection = selection
        self.segments = segments
        self.metrics = metrics
        self.fillsWidth = fillsWidth
    }

    /// Choosing a disabled segment does nothing (pure, tested).
    static func select(_ segment: Segment, current: Value) -> Value {
        segment.isDisabled ? current : segment.value
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                segmentButton(segment)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: metrics.trackRadius, style: .continuous)
                .fill(Theme.segmentTrack)
        )
    }

    /// VoiceOver label: the title, then the badge ("Changes, 48").
    static func accessibilityLabel(for segment: Segment) -> String {
        guard let badge = segment.badge, !badge.isEmpty else { return segment.title }
        return "\(segment.title), \(badge)"
    }

    private func segmentButton(_ segment: Segment) -> some View {
        let selected = segment.value == selection
        let shape = RoundedRectangle(cornerRadius: metrics.segmentRadius, style: .continuous)
        return Button {
            let next = Self.select(segment, current: selection)
            guard next != selection else { return }
            withAnimation(Motion.resolved(Motion.segment, reduceMotion: reduceMotion)) {
                selection = next
            }
        } label: {
            HStack(spacing: segment.badge == nil ? 4 : 5) {
                if let icon = segment.icon {
                    Icon(icon, size: 11)
                }
                Text(segment.title)
                    .lineLimit(1)
                if let badge = segment.badge {
                    Text(badge)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(1)
                }
            }
            .font(Theme.Fonts.buttonSmall)
            .foregroundStyle(selected ? Theme.fg1 : Theme.fg2)
            .padding(.horizontal, 9)
            .fixedSize(horizontal: fillsWidth, vertical: false)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: metrics.height)
            .background {
                if selected {
                    if reduceMotion {
                        shape.fill(Theme.inputBackground)
                            .themeShadow(Theme.selectedSegmentShadow)
                    } else {
                        shape.fill(Theme.inputBackground)
                            .themeShadow(Theme.selectedSegmentShadow)
                            .matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(segment.isDisabled ? 0.35 : 1)
        .help(segment.help ?? "")
        .modifier(SegmentBadgeAccessibility(label: segment.badge == nil ? nil : Self.accessibilityLabel(for: segment)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(segment.isDisabled ? (segment.help ?? "") : "")
    }
}

/// Reads a badged segment as "Changes, 48"; a segment with no badge keeps its default label.
private struct SegmentBadgeAccessibility: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(Text(verbatim: label))
        } else {
            content
        }
    }
}

#if DEBUG
private struct SegmentedPillPreview: View {
    @State private var view = "list"
    @State private var level = "ask"
    @State private var tab = "changes"

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            SegmentedPill(selection: $view, segments: [
                .init("list", title: "List", icon: .list),
                .init("tree", title: "Tree", icon: .tree),
            ])
            SegmentedPill(selection: $level, segments: [
                .init("allow", title: "Allow", isDisabled: true, help: "High-risk actions always ask with Touch ID"),
                .init("ask", title: "Ask First"),
                .init("never", title: "Never"),
            ])
            SegmentedPill(selection: $tab, segments: [
                .init("changes", title: "Changes", badge: "48"),
                .init("commands", title: "Commands", badge: "4"),
                .init("usage", title: "Usage"),
            ], metrics: .tall, fillsWidth: true)
            .frame(width: 360)
        }
        .padding(Theme.Spacing.l)
        .glassShell(radius: Theme.Radius.card, depth: .surface)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("SegmentedPill · Light") { SegmentedPillPreview().preferredColorScheme(.light) }
#Preview("SegmentedPill · Dark") { SegmentedPillPreview().preferredColorScheme(.dark) }
#Preview("SegmentedPill · Reduce Motion") { SegmentedPillPreview().forceReducedMotion() }
#endif
