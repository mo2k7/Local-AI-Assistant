//
//  ApprovalCardView.swift
//  AIAgentUI
//
//  The live approval card (redesign T05, card 1b) for a backend owner approval.
//  Thin on purpose: every decision lives in `ApprovalCardModel`; the layout lives in
//  `ApprovalCardChrome` (ApprovalCard.swift).
//
//  Deny, Allow Once and Always Allow (only when offered) are an `EqualButtonRow`: equal
//  width, one style, no default button. Return does nothing; Esc = Deny is the row's only
//  key binding, and no decision button can take keyboard focus (C19). While Touch ID is
//  up, the inline Touch ID row replaces the buttons; its Cancel (or Esc) returns to them.
//

import SwiftUI

/// Hosts the model for one approval (keyed by `approval_id` at the call site).
///
/// - `init(request:responder:…)` owns a private model (one card, one surface).
/// - `init(model:…)` hosts a model someone else owns: `ApprovalCardRegistry` shares one model
///   per `approval_id` between the timeline, the full window and the plan review window
///   (T04 / T13), so the owner's answer is sent once. A Touch ID prompt in flight is dropped
///   only when the last surface showing the card goes away.
/// - `escapeTriggersDeny`: false on every card but the active one when several are on screen
///   (C19; T06 request 4).
struct ApprovalCardHost: View {
    @StateObject private var model: ApprovalCardModel
    private let style: ApprovalCardStyle
    private let escapeTriggersDeny: Bool
    private let onEditInSettings: ((String) -> Void)?
    private let registry: ApprovalCardRegistry?

    init(
        request: ApprovalCardModel.Request,
        responder: ApprovalResponding,
        authenticator: ApprovalOwnerAuthenticating = ApprovalOwnerAuthenticators.live(),
        style: ApprovalCardStyle = .inline,
        escapeTriggersDeny: Bool = true,
        onEditInSettings: ((String) -> Void)? = nil
    ) {
        _model = StateObject(
            wrappedValue: ApprovalCardModel(
                request: request, authenticator: authenticator, responder: responder))
        self.style = style
        self.escapeTriggersDeny = escapeTriggersDeny
        self.onEditInSettings = onEditInSettings
        self.registry = nil
    }

    /// Hosts a model someone else owns (shared with the plan review window, T04).
    init(
        model: ApprovalCardModel,
        style: ApprovalCardStyle = .inline,
        escapeTriggersDeny: Bool = true,
        onEditInSettings: ((String) -> Void)? = nil,
        registry: ApprovalCardRegistry = .shared
    ) {
        _model = StateObject(wrappedValue: model)
        self.style = style
        self.escapeTriggersDeny = escapeTriggersDeny
        self.onEditInSettings = onEditInSettings
        self.registry = registry
    }

    var body: some View {
        ApprovalCardView(model: model, style: style, escapeTriggersDeny: escapeTriggersDeny,
                         onEditInSettings: onEditInSettings)
            .onAppear { registry?.hostAppeared(model) }
            .onDisappear {
                if let registry {
                    if registry.hostDisappeared(model) { model.cardClosed() }
                } else {
                    model.cardClosed()
                }
            }
    }
}

struct ApprovalCardView: View {
    @ObservedObject var model: ApprovalCardModel
    var style: ApprovalCardStyle = .inline
    /// False on every card but the active one when several are on screen.
    var escapeTriggersDeny = true
    var onEditInSettings: ((String) -> Void)?

    var body: some View {
        let presentation = ApprovalCardPresentation(model: model)
        ApprovalCardChrome(
            presentation: presentation,
            style: style,
            showsKeys: escapeTriggersDeny,
            onEditInSettings: onEditInSettings
        ) {
            decisionArea(presentation)
        }
    }

    @ViewBuilder
    private func decisionArea(_ presentation: ApprovalCardPresentation) -> some View {
        if model.phase == .authenticating {
            TouchIDPromptRow(
                tone: RiskStyle(presentation.level).color,
                title: presentation.authTitle,
                detail: ApprovalCardCopy.authDetail
            ) {
                model.cancelOwnerAuth()
            }
            .transition(.riseIn())
        } else {
            // One row, measured in the same layout pass: on a narrow card (the 300 pt
            // minimum panel) the icons go and the titles may shrink a little, so no
            // title is cut. Same equal widths and style; still exactly one row and one
            // Esc binding (Q-QA-1).
            let specs = presentation.buttons(style: style)
            ApprovalButtonsFitting(specs: specs) { compact in
                EqualButtonRow(
                    specs.map { spec in
                        EqualButtonRow.Item(
                            id: spec.id, title: spec.title, icon: compact ? nil : spec.icon,
                            role: spec.isDeny ? .deny : .neutral,
                            isEnabled: model.buttonsEnabled, help: spec.help
                        ) {
                            model.choose(Self.choice(for: spec.id))
                        }
                    },
                    height: ApprovalCardMetrics.buttonHeight,
                    cornerRadius: ApprovalCardMetrics.buttonRadius,
                    font: Theme.Fonts.buttonLarge,
                    spacing: ApprovalCardMetrics.buttonGap,
                    allowsKeyboardActivation: model.buttonsFocusable,
                    escapeTriggersDeny: escapeTriggersDeny
                )
            }
            .accessibilityIdentifier("approval.buttons")
        }
    }

    /// Button id → the answer it gives. Anything unknown is Deny (fail closed).
    static func choice(for buttonID: String) -> ApprovalChoice {
        switch buttonID {
        case "approval.allowOnce": return .once
        case "approval.alwaysAllow": return .always
        default: return .deny
        }
    }
}
