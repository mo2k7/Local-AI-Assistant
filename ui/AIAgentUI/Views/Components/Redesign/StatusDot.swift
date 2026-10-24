//
//  StatusDot.swift
//  AIAgentUI
//
//  Redesign (T00): a 6–8 pt status dot that breathes while running
//  (scale 1 → 1.15, opacity .7 → 1). Still under Reduce Motion.
//

import SwiftUI

struct StatusDot: View {
    /// What the dot shows. Built from any `String` raw status, so it takes the
    /// T01 `StepStatus` (`pending`, `running`, `waiting`, `ok`, `warn`, `fail`,
    /// `stopped`, `denied`, `notRun`, `undone`) directly.
    enum Tone: Equatable, Sendable {
        case running
        case waiting
        case success
        case warning
        case failure
        case idle

        init(rawStatus: String) {
            switch rawStatus {
            case "running": self = .running
            case "waiting": self = .waiting
            case "ok", "succeeded", "complete", "done": self = .success
            case "warn", "skipped": self = .warning
            case "fail", "failed", "error": self = .failure
            default: self = .idle      // pending, stopped, denied, notRun, undone, unknown
            }
        }

        var color: Color {
            switch self {
            case .running: return Theme.statusThinking
            case .waiting, .warning: return Theme.warning
            case .success: return Theme.statusComplete
            case .failure: return Theme.danger
            case .idle: return Theme.statusIdle
            }
        }

        var breathes: Bool { self == .running }
    }

    let tone: Tone
    var size: CGFloat

    init(tone: Tone, size: CGFloat = 7) {
        self.tone = tone
        self.size = min(max(size, 6), 8)
    }

    init<S: RawRepresentable>(_ status: S, size: CGFloat = 7) where S.RawValue == String {
        self.init(tone: Tone(rawStatus: status.rawValue), size: size)
    }

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: size, height: size)
            .breathing(tone.breathes)
            .accessibilityHidden(true)
    }
}

#if DEBUG
private struct StatusDotPreview: View {
    private let tones: [(String, StatusDot.Tone)] = [
        ("Running", .running), ("Waiting", .waiting), ("Done", .success),
        ("Skipped", .warning), ("Failed", .failure), ("Stopped", .idle),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            ForEach(tones, id: \.0) { title, tone in
                HStack(spacing: Theme.Spacing.s) {
                    StatusDot(tone: tone)
                    Text(verbatim: title)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.fg1)
                }
            }
        }
        .padding(Theme.Spacing.l)
        .glassShell(radius: Theme.Radius.card, depth: .surface)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("StatusDot · Light") { StatusDotPreview().preferredColorScheme(.light) }
#Preview("StatusDot · Dark") { StatusDotPreview().preferredColorScheme(.dark) }
#Preview("StatusDot · Reduce Motion") { StatusDotPreview().forceReducedMotion() }
#endif
