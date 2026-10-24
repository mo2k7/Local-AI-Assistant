//
//  ApprovalCardPreviews.swift
//  AIAgentUI
//
//  Redesign T05: Previews for every state of the prototype's demo switcher (Waiting,
//  Touch ID, Last 20 s, Allowed Once, Always Allowed, Denied, Timed Out), at the three
//  risk levels and in the three styles, light, dark and Reduce Motion. DEBUG only:
//  fixtures never reach the live path.
//

#if DEBUG
import SwiftUI

/// The prototype's STATE switcher.
enum ApprovalCardDemo: String, CaseIterable, Sendable {
    case waiting, noDeadline, touchID, last20, once, always, denied, timedOut
}

/// One card in one demo state, drawn with static data (no model, no authenticator).
struct ApprovalCardDemoView: View {
    var key: String = "rm"
    var demo: ApprovalCardDemo = .waiting
    var style: ApprovalCardStyle = .inline
    var now = Date()

    var body: some View {
        let presentation = Self.presentation(key: key, demo: demo, now: now)
        ApprovalCardChrome(presentation: presentation, style: style, onEditInSettings: { _ in }) {
            switch presentation.state {
            case .authenticating:
                TouchIDPromptRow(tone: RiskStyle(presentation.level).color, title: presentation.authTitle,
                                 detail: ApprovalCardCopy.authDetail) {}
            case .pending, .sending:
                let specs = presentation.buttons(style: style)
                ApprovalButtonsFitting(specs: specs) { compact in
                    EqualButtonRow(
                        specs.map { spec in
                            EqualButtonRow.Item(id: spec.id, title: spec.title, icon: compact ? nil : spec.icon,
                                                role: spec.isDeny ? .deny : .neutral, help: spec.help) {}
                        },
                        height: ApprovalCardMetrics.buttonHeight, cornerRadius: ApprovalCardMetrics.buttonRadius,
                        font: Theme.Fonts.buttonLarge, spacing: ApprovalCardMetrics.buttonGap,
                        escapeTriggersDeny: false)
                }
            case .resolved:
                EmptyView()
            }
        }
    }

    static func presentation(key: String, demo: ApprovalCardDemo, now: Date) -> ApprovalCardPresentation {
        let base = RedesignFixtures.approvals[key] ?? RedesignFixtures.approvals["rm"]!
        let deadline: Date?
        switch demo {
        case .waiting, .touchID: deadline = now.addingTimeInterval(116)
        case .last20: deadline = now.addingTimeInterval(17)
        case .noDeadline, .once, .always, .denied, .timedOut: deadline = nil
        }
        // Always Allow is shown on every demo card, as in the prototype (C17 still applies live).
        let request = base.previewCopy(deadline: deadline, offersAlways: true)
        var presentation = ApprovalCardPresentation(request: request)
        switch demo {
        case .waiting, .noDeadline, .last20: presentation.state = .pending
        case .touchID: presentation.state = .authenticating(always: false)
        case .once:
            presentation.state = .resolved(.allowOnce)
            presentation.waited = 14
        case .always:
            presentation.state = .resolved(.alwaysAllow)
            presentation.waited = 9
        case .denied:
            presentation.state = .resolved(.deny)
            presentation.waited = 6
        case .timedOut:
            presentation.state = .resolved(.timedOut)
            presentation.waited = 60
        }
        presentation.viaOwnerAuth = presentation.needsOwnerAuth
        return presentation
    }
}

private extension ApprovalRequest {
    func previewCopy(deadline: Date?, offersAlways: Bool) -> ApprovalRequest {
        ApprovalRequest(
            id: id, risk: risk, tool: tool, icon: icon, title: title, sentence: sentence,
            verbatim: verbatim, target: target, whatHappens: whatHappens, undo: undo,
            permission: permission, why: why, askedBy: askedBy, deadline: deadline,
            offersAlways: offersAlways, requiresOwnerAuth: requiresOwnerAuth)
    }
}

private struct ApprovalCardStatesPreview: View {
    var key = "rm"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(ApprovalCardDemo.allCases, id: \.self) { demo in
                    ApprovalCardDemoView(key: key, demo: demo)
                        .frame(width: ApprovalCardMetrics.prototypeWidth)
                }
            }
            .padding(Theme.Spacing.xl)
        }
        .redesignPreviewCanvas()
    }
}

private struct ApprovalCardRisksPreview: View {
    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.xl) {
            ForEach(["mkdir", "move", "rm"], id: \.self) { key in
                ApprovalCardDemoView(key: key, demo: .waiting)
                    .frame(width: ApprovalCardMetrics.prototypeWidth)
            }
        }
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

private struct ApprovalCardStylesPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            ApprovalCardDemoView(key: "trash", demo: .waiting, style: .bare)
                .frame(width: 360)
            ApprovalCardDemoView(key: "trash", demo: .noDeadline, style: .bare)
                .frame(width: 360)
            ApprovalCardDemoView(key: "buy", demo: .waiting, style: .floating)
        }
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

/// The 300 × 400 minimum panel leaves the card 268 pt (Q-QA-1).
private struct ApprovalCardMinimumPreview: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach([ApprovalCardDemo.noDeadline, .last20, .touchID], id: \.self) { demo in
                    ApprovalCardDemoView(key: "rm", demo: demo)
                        .frame(width: ApprovalCardMetrics.minimumWidth)
                }
            }
            .padding(Theme.Spacing.l)
        }
        .redesignPreviewCanvas()
    }
}

#Preview("Approval 1b · States · Light") { ApprovalCardStatesPreview().preferredColorScheme(.light) }
#Preview("Approval 1b · States · Dark") { ApprovalCardStatesPreview().preferredColorScheme(.dark) }
#Preview("Approval 1b · States · Reduce Motion") { ApprovalCardStatesPreview().forceReducedMotion() }
#Preview("Approval 1b · Medium · Light") { ApprovalCardStatesPreview(key: "move").preferredColorScheme(.light) }
#Preview("Approval 1b · Low · Dark") { ApprovalCardStatesPreview(key: "mkdir").preferredColorScheme(.dark) }
#Preview("Approval 1b · Risks · Light") { ApprovalCardRisksPreview().preferredColorScheme(.light) }
#Preview("Approval 1b · Risks · Dark") { ApprovalCardRisksPreview().preferredColorScheme(.dark) }
#Preview("Approval 1b · Bare + Floating · Light") { ApprovalCardStylesPreview().preferredColorScheme(.light) }
#Preview("Approval 1b · Bare + Floating · Dark") { ApprovalCardStylesPreview().preferredColorScheme(.dark) }
#Preview("Approval 1b · Bare + Floating · Reduce Motion") { ApprovalCardStylesPreview().forceReducedMotion() }
#Preview("Approval 1b · Minimum width · Light") { ApprovalCardMinimumPreview().preferredColorScheme(.light) }
#Preview("Approval 1b · Minimum width · Dark") { ApprovalCardMinimumPreview().preferredColorScheme(.dark) }
#Preview("Approval 1b · Minimum width · Reduce Motion") { ApprovalCardMinimumPreview().forceReducedMotion() }
#endif
