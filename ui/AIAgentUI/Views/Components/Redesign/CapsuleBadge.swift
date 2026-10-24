//
//  CapsuleBadge.swift
//  AIAgentUI
//
//  Redesign (T00): a tinted capsule. Height 18–20, padding 0 6–8, radius 9–10,
//  fill color @13–14%, ink text 700 9.5–10.5 pt, tracking .4. The text is
//  drawn verbatim (pass CAPS copy in caps).
//

import SwiftUI

struct CapsuleBadge: View {
    enum Size: Sendable {
        /// Height 18, padding 6, radius 9, fill 13%, 9.5 pt.
        case small
        /// Height 20, padding 8, radius 10, fill 14%, 10.5 pt.
        case regular

        var height: CGFloat { self == .small ? 18 : 20 }
        var horizontalPadding: CGFloat { self == .small ? 6 : 8 }
        var cornerRadius: CGFloat { self == .small ? 9 : 10 }
        var fillPercent: Double { self == .small ? 13 : 14 }
        var font: Font { self == .small ? Theme.Fonts.badgeSmall : Theme.Fonts.badge }
        var iconSize: CGFloat { self == .small ? 9 : 10 }
    }

    static let tracking: CGFloat = 0.4

    let text: String
    let color: Color
    var icon: IconKey?
    var size: Size

    init(_ text: String, color: Color, icon: IconKey? = nil, size: Size = .regular) {
        self.text = text
        self.color = color
        self.icon = icon
        self.size = size
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Icon(icon, size: size.iconSize, weight: .semibold)
            }
            Text(text)
                .font(size.font)
                .tracking(Self.tracking)
                .lineLimit(1)
        }
        .foregroundStyle(color.ink)
        .padding(.horizontal, size.horizontalPadding)
        .frame(height: size.height)
        .background(
            RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                .fill(color.tint(size.fillPercent))
        )
        .fixedSize()
    }
}

#if DEBUG
private struct CapsuleBadgePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                CapsuleBadge("SUCCEEDED", color: Theme.success, icon: .check)
                CapsuleBadge("PARTLY SUCCEEDED", color: Theme.warning, icon: .alert)
                CapsuleBadge("FAILED", color: Theme.danger, icon: .fail)
            }
            HStack(spacing: Theme.Spacing.s) {
                CapsuleBadge("PLAN", color: Theme.accent, size: .small)
                CapsuleBadge("TOOL", color: Theme.statusToolCall, size: .small)
                CapsuleBadge("STOPPED", color: Theme.statusIdle, size: .small)
            }
        }
        .padding(Theme.Spacing.l)
        .glassShell(radius: Theme.Radius.card, depth: .surface)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("CapsuleBadge · Light") { CapsuleBadgePreview().preferredColorScheme(.light) }
#Preview("CapsuleBadge · Dark") { CapsuleBadgePreview().preferredColorScheme(.dark) }
#Preview("CapsuleBadge · Reduce Motion") { CapsuleBadgePreview().forceReducedMotion() }
#endif
