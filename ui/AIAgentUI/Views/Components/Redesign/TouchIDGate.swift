//
//  TouchIDGate.swift
//  AIAgentUI
//
//  Redesign (T00): wraps an action behind device-owner authentication (Touch ID,
//  login password fallback) and shows the inline Touch ID state.
//
//  Security (CLAUDE.md, CONFLICTS.md C1):
//  - The gate never decides on its own whether auth is needed. The CALLER says
//    so on every call (`requiresOwnerAuth`): the host's `requires_owner_auth`,
//    or the computer-use `owner_auth` categories (shell, credential, purchase,
//    delete, permission, settings), whatever the design's risk tier. A caller
//    may add auth (e.g. design high risk) but never lowers a host requirement.
//  - It reuses the repo's owner authenticator (`ApprovalOwnerAuthenticating`,
//    live = `LAOwnerAuthenticator`: fresh `LAContext` per attempt, no reuse of
//    an earlier unlock). No second `LAContext` path. Injected, so previews and
//    tests never prompt.
//  - The action runs only after a successful authentication. Failure, cancel
//    or a stale reply never runs it. One prompt at a time.
//  - The `reason` shown by the system prompt must be fixed app copy, never
//    agent-authored text.
//

import Observation
import SwiftUI

@MainActor
@Observable
final class TouchIDGateModel {
    enum Phase: Equatable, Sendable {
        case idle
        /// The system prompt is up; the action has not run.
        case authenticating
        /// The last attempt failed or was cancelled; the action did not run.
        case failed
    }

    enum Outcome: Equatable, Sendable {
        /// Auth wasn't required for this call; the action ran.
        case ranWithoutAuth
        /// Auth succeeded; the action ran.
        case authenticated
        /// Auth failed; the action did not run.
        case failed
        /// The owner (or the caller) cancelled; the action did not run.
        case cancelled
        /// Another prompt was already up; this call was ignored.
        case ignoredBusy
    }

    /// Same fixed copy as the approval card (`ApprovalCardModel.authReason`).
    static let defaultReason = "Approve an action the agent asked for"

    private(set) var phase: Phase = .idle

    @ObservationIgnored private let authenticator: ApprovalOwnerAuthenticating
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var pendingResult: (@MainActor (Outcome) -> Void)?

    init(authenticator: ApprovalOwnerAuthenticating) {
        self.authenticator = authenticator
    }

    /// The live owner authenticator (Touch ID or login password; fails closed off macOS).
    convenience init() {
        self.init(authenticator: ApprovalOwnerAuthenticators.live())
    }

    /// Runs `action`, first authenticating the owner when the caller says it's required.
    /// - Parameters:
    ///   - requiresOwnerAuth: decided by the caller from the host request; the gate never guesses.
    ///   - reason: fixed app copy for the system prompt. Never agent text.
    ///   - onResult: told how the call ended (`.failed` / `.cancelled` → the caller sends Deny etc.).
    func perform(
        requiresOwnerAuth: Bool,
        reason: String = TouchIDGateModel.defaultReason,
        action: @escaping @MainActor () -> Void,
        onResult: (@MainActor (Outcome) -> Void)? = nil
    ) {
        guard phase != .authenticating else {
            onResult?(.ignoredBusy)
            return
        }
        guard requiresOwnerAuth else {
            phase = .idle
            action()
            onResult?(.ranWithoutAuth)
            return
        }
        phase = .authenticating
        let token = UUID()
        attempt = token
        pendingResult = onResult
        authenticator.authenticate(reason: reason) { [weak self] ok in
            guard let self, self.attempt == token, self.phase == .authenticating else { return }   // stale
            self.attempt = nil
            let report = self.pendingResult
            self.pendingResult = nil
            if ok {
                self.phase = .idle
                action()
                report?(.authenticated)
            } else {
                self.phase = .failed
                report?(.failed)
            }
        }
    }

    /// Dismisses the prompt in flight. Its reply, if any, is dropped; the action never runs.
    func cancel() {
        guard phase == .authenticating else { return }
        attempt = nil
        authenticator.cancel()
        phase = .failed
        let report = pendingResult
        pendingResult = nil
        report?(.cancelled)
    }

    /// Clears a `.failed` state (e.g. the card was re-shown).
    func reset() {
        if phase == .authenticating { cancel() }
        phase = .idle
    }
}

/// Shows `content` normally and, while the gate is authenticating, the inline
/// Touch ID row (fingerprint disc 44, title, detail, Cancel) from the approval
/// card. Pass the risk/tone color for the disc.
struct TouchIDGate<Content: View>: View {
    let model: TouchIDGateModel
    var tone: Color
    var title: String
    var detail: String
    @ViewBuilder var content: () -> Content

    init(
        model: TouchIDGateModel,
        tone: Color = Theme.danger,
        title: String = "Confirm with Touch ID",
        detail: String = "Use Touch ID or enter your password.",
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.model = model
        self.tone = tone
        self.title = title
        self.detail = detail
        self.content = content
    }

    var body: some View {
        ZStack {
            if model.phase == .authenticating {
                TouchIDPromptRow(tone: tone, title: title, detail: detail) {
                    model.cancel()
                }
                .transition(.riseIn())
            } else {
                content()
            }
        }
    }
}

/// The inline Touch ID row: padding 10 12, gap 12, radius 10, `fg-1` 5%,
/// 0.5 hairline. The disc is a status indicator, not a button: the system
/// prompt is the only way to authenticate.
struct TouchIDPromptRow: View {
    var tone: Color
    var title: String
    var detail: String
    var onCancel: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tone.tint(15))
                Circle().strokeBorder(tone.tint(60), lineWidth: 1.5)
                Icon(.finger, size: 24, weight: .regular)
                    .foregroundStyle(tone.ink)
            }
            .frame(width: 44, height: 44)
            .scanning()
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.Fonts.rowTitle)
                    .foregroundStyle(Theme.fg1)
                Text(detail)
                    .font(Theme.Fonts.authDetail)
                    .foregroundStyle(Theme.fg2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", action: onCancel)
                .buttonStyle(NeutralButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(shape.fill(Theme.insetFill))
        .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
        .accessibilityElement(children: .contain)
    }
}

/// Default neutral button (height 28, padding 0 10, radius 7, fill `fg-1` 7%,
/// 0.5 hairline, 600 12 pt).
struct NeutralButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
        configuration.label
            .font(Theme.Fonts.button)
            .foregroundStyle(Theme.fg1)
            .padding(.horizontal, 10)
            .frame(height: Theme.Size.button)
            .background(shape.fill(configuration.isPressed ? Theme.neutralFillHover : Theme.neutralFill))
            .overlay(shape.strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .contentShape(shape)
    }
}

#if DEBUG
/// Never answers: holds the prompt "up" so the preview shows the inline row.
@MainActor
private final class PreviewHoldingAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {}
    func cancel() {}
}

private struct TouchIDGatePreview: View {
    @State private var idle = TouchIDGateModel(authenticator: PreviewHoldingAuthenticator())
    @State private var waiting: TouchIDGateModel = {
        let model = TouchIDGateModel(authenticator: PreviewHoldingAuthenticator())
        model.perform(requiresOwnerAuth: true, action: {})
        return model
    }()

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            TouchIDGate(model: idle) {
                EqualButtonRow([
                    .init(id: "deny", title: "Deny", icon: .x, role: .deny) {},
                    .init(id: "once", title: "Allow Once", icon: .finger) {
                        idle.perform(requiresOwnerAuth: true, action: {})
                    },
                ])
            }
            TouchIDGate(model: waiting, title: "Touch ID to allow: Delete build/ in ~/Code/ledger") {
                EmptyView()
            }
        }
        .padding(Theme.Spacing.m)
        .frame(width: 380)
        .glassShell(radius: Theme.Radius.card, depth: .surface)
        .padding(Theme.Spacing.xl)
        .redesignPreviewCanvas()
    }
}

#Preview("TouchIDGate · Light") { TouchIDGatePreview().preferredColorScheme(.light) }
#Preview("TouchIDGate · Dark") { TouchIDGatePreview().preferredColorScheme(.dark) }
#Preview("TouchIDGate · Reduce Motion") { TouchIDGatePreview().forceReducedMotion() }
#endif
