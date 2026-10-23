//
//  ApprovalCardView.swift
//  AIAgentUI
//
//  The inline chat card for a backend owner approval (replaces the T0 alert).
//  Thin on purpose: every decision lives in `ApprovalCardModel`.
//
//  Allow once, Always allow (only when offered) and Deny share one button
//  style, so none outweighs the others. No button is the default action.
//

import SwiftUI

/// Owns the model for one approval (keyed by `approval_id` at the call site).
struct ApprovalCardHost: View {
    @StateObject private var model: ApprovalCardModel

    init(
        request: ApprovalCardModel.Request,
        responder: ApprovalResponding,
        authenticator: ApprovalOwnerAuthenticating = ApprovalOwnerAuthenticators.live()
    ) {
        _model = StateObject(
            wrappedValue: ApprovalCardModel(
                request: request, authenticator: authenticator, responder: responder))
    }

    var body: some View {
        ApprovalCardView(model: model)
            .onDisappear { model.cardClosed() }
    }
}

struct ApprovalCardView: View {
    @ObservedObject var model: ApprovalCardModel

    static let detailMaxHeight: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
            header
            detailBox
            if !model.reasons.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.displayReasons.enumerated()), id: \.offset) { _, reason in
                        Text(verbatim: "• \(reason)")
                            .font(.caption)
                            .foregroundColor(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            buttons
            if let note = model.alwaysNote {
                Text(verbatim: note)
                    .font(.caption2)
                    .foregroundColor(.textTertiary)
            }
            if let note = model.ownerAuthNote {
                Text(verbatim: note)
                    .font(.caption2)
                    .foregroundColor(.textTertiary)
            }
            if let status = model.statusText {
                Text(verbatim: status)
                    .font(.caption)
                    .foregroundColor(model.errorMessage == nil ? .textSecondary : .danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(ThemeConstants.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusMedium)
                .strokeBorder(riskColor.opacity(0.6), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Approval needed: \(model.displayTitle)")
        .accessibilityIdentifier("approval.card")
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: ThemeConstants.spacingS) {
            Image(systemName: "hand.raised.fill")
                .foregroundColor(riskColor)
            Text(verbatim: model.displayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(riskLabel)
                .font(.caption2.weight(.semibold))
                .foregroundColor(riskColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(riskColor.opacity(0.14)))
        }
    }

    /// The whole detail, scrollable and monospaced, never shortened.
    private var detailBox: some View {
        ScrollView {
            Text(verbatim: model.detail.isEmpty ? "(no details given)" : model.displayDetail)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .scrollIndicators(.visible)
        .frame(maxHeight: Self.detailMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        // Layout direction only fixes the box's own flow. It does NOT neutralise Unicode bidi
        // controls inside the text: `displayDetail` draws those (and zero-width and other
        // invisible characters) as visible ⟨U+XXXX⟩ escapes instead.
        .environment(\.layoutDirection, .leftToRight)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        .accessibilityIdentifier("approval.detail")
    }

    private var buttons: some View {
        HStack(spacing: ThemeConstants.spacingS) {
            decisionButton("Allow once", id: "approval.allowOnce") { model.choose(.once) }
            if model.showsAlways {
                decisionButton("Always allow", id: "approval.alwaysAllow") { model.choose(.always) }
            }
            decisionButton("Deny", id: "approval.deny") { model.choose(.deny) }
        }
    }

    private func decisionButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.18)))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .focusable(model.buttonsFocusable)      // high risk: no keyboard focus
        .disabled(!model.buttonsEnabled)
        .opacity(model.buttonsEnabled ? 1 : 0.45)
        .accessibilityIdentifier(id)
        // Deliberately no `.keyboardShortcut`: no key approves or denies a card.
    }

    private var riskColor: Color {
        switch model.risk {
        case .low: return .success
        case .medium: return .warning
        case .high: return .danger
        }
    }

    private var riskLabel: String {
        switch model.risk {
        case .low: return "Low risk"
        case .medium: return "Medium risk"
        case .high: return "High risk"
        }
    }
}
