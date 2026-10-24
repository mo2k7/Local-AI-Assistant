//
//  RiskBand.swift
//  AIAgentUI
//
//  Redesign (T00), shared rule 2: risk is never color alone. Color + CAPS
//  label + icon, together, always. `RiskStyle` is the one mapping; `RiskBand`
//  is the tinted header band from the approval card (variant b).
//

import SwiftUI

/// How a risk level looks. Built from any `String` raw risk (`low` / `medium` /
/// `high`), so it takes the T01 `Risk`, the existing `ApprovalRisk` or a wire
/// string alike. An unknown value reads as HIGH (fail toward caution).
struct RiskStyle: Equatable, Sendable {
    enum Level: String, CaseIterable, Sendable {
        case low
        case medium
        case high
    }

    let level: Level

    init(_ level: Level) {
        self.level = level
    }

    init(rawRisk: String) {
        self.level = Level(rawValue: rawRisk.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .high
    }

    init<R: RawRepresentable>(_ risk: R) where R.RawValue == String {
        self.init(rawRisk: risk.rawValue)
    }

    /// blue / orange / red (tokens.md §3).
    var color: Color {
        switch level {
        case .low: return Theme.accent
        case .medium: return Theme.warning
        case .high: return Theme.danger
        }
    }

    /// Text on this risk's tint (72% toward `fg-1`), computed per appearance.
    var ink: Color {
        switch level {
        case .low: return Theme.ink(\.primaryBlue)
        case .medium: return Theme.ink(\.warning)
        case .high: return Theme.ink(\.danger)
        }
    }

    /// The label as written in the copy (`ApprovalCard.copy.md`); drawn in CAPS.
    var label: String {
        switch level {
        case .low: return "Low risk"
        case .medium: return "Medium risk"
        case .high: return "High risk"
        }
    }

    /// tokens.md §3: `lock.shield` / `exclamationmark.triangle` / `touchid`.
    var icon: IconKey {
        switch level {
        case .low: return .shield
        case .medium: return .alert
        case .high: return .finger
        }
    }

    /// High risk always adds Touch ID inline (shared rule 2). This only ever
    /// ADDS owner auth; the host's `requires_owner_auth` is never lowered by it.
    var addsTouchID: Bool { level == .high }
}

/// Tinted band: icon, CAPS label, `· tool`, then a trailing slot (countdown,
/// close…). Padding 9 12, gap 8, fill color @9% (pass 11/13 to match the
/// approval card), 0.5 bottom edge at color @50% (60% high).
struct RiskBand<Trailing: View>: View {
    let style: RiskStyle
    let tool: String
    var label: String?
    var icon: IconKey?
    var tintPercent: Double
    @ViewBuilder var trailing: () -> Trailing

    init<R: RawRepresentable>(
        risk: R,
        tool: String,
        label: String? = nil,
        icon: IconKey? = nil,
        tintPercent: Double = 9,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) where R.RawValue == String {
        self.init(style: RiskStyle(risk), tool: tool, label: label, icon: icon,
                  tintPercent: tintPercent, trailing: trailing)
    }

    init(
        style: RiskStyle,
        tool: String,
        label: String? = nil,
        icon: IconKey? = nil,
        tintPercent: Double = 9,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.style = style
        self.tool = tool
        self.label = label
        self.icon = icon
        self.tintPercent = tintPercent
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Icon(icon ?? style.icon, size: 12, weight: .semibold)
                .foregroundStyle(style.ink)
            Text((label ?? style.label).uppercased())
                .font(Theme.Fonts.bandLabel)
                .tracking(0.4)
                .foregroundStyle(style.ink)
                .lineLimit(1)
                .fixedSize()
            if !tool.isEmpty {
                Text("· \(tool)")
                    .font(Theme.Fonts.bandDetail)
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(style.color.tint(tintPercent))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(style.color.tint(style.level == .high ? 60 : 50))
                .frame(height: Theme.Size.hairline)
        }
        .accessibilityElement(children: .combine)
    }
}

extension RiskBand where Trailing == EmptyView {
    init<R: RawRepresentable>(risk: R, tool: String, label: String? = nil, icon: IconKey? = nil,
                              tintPercent: Double = 9) where R.RawValue == String {
        self.init(risk: risk, tool: tool, label: label, icon: icon, tintPercent: tintPercent) { EmptyView() }
    }
}

#if DEBUG
private struct RiskBandPreview: View {
    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            ForEach(RiskStyle.Level.allCases, id: \.self) { level in
                RiskBand(risk: level, tool: level == .high ? "Shell" : "Files") {
                    Text("1:42")
                        .font(Theme.Fonts.monoTimer)
                        .foregroundStyle(Theme.fg2)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            }
        }
        .frame(width: 360)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("RiskBand · Light") { RiskBandPreview().preferredColorScheme(.light) }
#Preview("RiskBand · Dark") { RiskBandPreview().preferredColorScheme(.dark) }
#Preview("RiskBand · Reduce Motion") { RiskBandPreview().forceReducedMotion() }
#endif
