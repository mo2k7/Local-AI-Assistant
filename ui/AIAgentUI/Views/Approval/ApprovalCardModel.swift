//
//  ApprovalCardModel.swift
//  AIAgentUI
//
//  Decision logic behind the inline approval card (chat). `ApprovalCardView`
//  only renders this model and forwards clicks.
//
//  Rules the model enforces:
//  - The owner's answer is sent at most once per approval (a second click, or
//    a click while Touch ID is up, is ignored; only Deny may interrupt the
//    prompt).
//  - "Always allow" exists only when the backend offered it.
//  - With `requires_owner_auth`, Allow runs the owner authenticator first and
//    `owner_authenticated: true` is sent only after it succeeds. A failed or
//    cancelled prompt sends "deny".
//  - The detail is shown exactly as the backend sent it: no trimming, no cap.
//  - No key approves a card (no shortcut, no default button) and high-risk
//    buttons can't take keyboard focus either, matching the computer-use guard card.
//  - Title, detail and reasons are drawn with bidi/zero-width/control
//    characters made visible (`ApprovalDisplayText`); the raw text is untouched.
//

import Combine
import Foundation

// MARK: - Seams

/// One of the owner's three answers; the raw value is the wire `decision`.
enum ApprovalChoice: String, Equatable, Sendable {
    case once
    case always
    case deny
}

/// Where the answer goes (`IPCClient` in the app, a fake in tests).
@MainActor
protocol ApprovalResponding: AnyObject {
    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws
}

extension IPCClient: ApprovalResponding {}

/// Touch ID / login password. Same shape as the computer-use authenticator
/// (`LAOwnerAuthenticator` adopts it), but available on every platform.
@MainActor
protocol ApprovalOwnerAuthenticating: AnyObject {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void)
    /// Dismiss the prompt in flight; its reply, if any, is dropped.
    func cancel()
}

#if os(macOS)
extension LAOwnerAuthenticator: ApprovalOwnerAuthenticating {}
#endif

/// Fails every attempt (platforms with no owner authentication): fail closed.
@MainActor
final class DenyingOwnerAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
    func cancel() {}
}

enum ApprovalOwnerAuthenticators {
    /// A fresh authenticator for one card (one prompt at a time per card).
    @MainActor
    static func live() -> ApprovalOwnerAuthenticating {
        #if os(macOS)
        LAOwnerAuthenticator()
        #else
        DenyingOwnerAuthenticator()
        #endif
    }
}

// MARK: - Routing

/// Which surface answers a PENDING tool card.
enum ApprovalRouting {
    enum Route: Equatable {
        /// An owner approval: the inline chat card.
        case inlineCard
        /// `apply_ops` / `request_permission`: the legacy alert.
        case alert
        case none
    }

    static func route(for toolCall: ToolCall) -> Route {
        guard toolCall.status == .pending else { return .none }
        // Approval wins: the backend waits on `approval_id`, whatever the tool is called.
        if toolCall.isApprovalRequest { return .inlineCard }
        if toolCall.name == "apply_ops" || toolCall.name == "request_permission" { return .alert }
        return .none
    }
}

// MARK: - Display text

/// Makes LLM-authored text safe to show beside an Allow button. Bidi controls,
/// zero-width and other format characters, line/paragraph separators and
/// control characters (except newline and tab) are drawn as visible
/// `⟨U+XXXX⟩` escapes, so what is shown cannot differ from what runs.
/// Display only: the raw text, and what is sent back, never change.
enum ApprovalDisplayText {
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { append(scalar, to: &out) }
        return String(out)
    }

    /// Appends `scalar`, or its `⟨U+XXXX⟩` escape when it must not be drawn as is. The
    /// one place the rule lives, so incremental callers (the terminal drawer) cannot drift.
    ///
    /// Scalar by scalar on purpose: `UnicodeScalarView.append(contentsOf:)` costs O(n) in the
    /// size of the view on every call, which made escaping a long run of invisible characters
    /// quadratic.
    static func append(_ scalar: Unicode.Scalar, to out: inout String.UnicodeScalarView) {
        guard needsEscape(scalar) else {
            out.append(scalar)
            return
        }
        let value = scalar.value
        var digits = 4                                  // at least four hex digits, like %04X
        var rest = value >> 16
        while rest != 0 {
            digits += 1
            rest >>= 4
        }
        out.append("⟨")
        out.append("U")
        out.append("+")
        var shift = (digits - 1) * 4
        while shift >= 0 {
            let nibble = UInt8((value >> UInt32(shift)) & 0xF)
            out.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x37 + nibble))   // 0-9, A-F
            shift -= 4
        }
        out.append("⟩")
    }

    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\n" || scalar == "\t" { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            // .format covers U+202A-202E, U+2066-2069, U+200B-200F, U+061C, U+2060, U+FEFF, tags.
            return true
        default:
            return false
        }
    }
}

// MARK: - Model

@MainActor
final class ApprovalCardModel: ObservableObject {

    struct Request: Equatable, Sendable {
        let approvalId: String
        let title: String
        let detail: String
        let reasons: [String]
        let risk: ApprovalRisk
        let offersAlways: Bool
        let requiresOwnerAuth: Bool

        init(
            approvalId: String, title: String, detail: String, reasons: [String],
            risk: ApprovalRisk, offersAlways: Bool, requiresOwnerAuth: Bool
        ) {
            self.approvalId = approvalId
            self.title = title
            self.detail = detail
            self.reasons = reasons
            self.risk = risk
            self.offersAlways = offersAlways
            self.requiresOwnerAuth = requiresOwnerAuth
        }

        /// Only a backend-minted approval (`approval-…`) becomes a card.
        init?(toolCall: ToolCall) {
            guard let id = toolCall.approvalId else { return nil }
            self.init(
                approvalId: id,
                title: toolCall.approvalTitle.isEmpty ? "Approval needed" : toolCall.approvalTitle,
                detail: toolCall.approvalDetail,
                reasons: toolCall.approvalReasons,
                risk: toolCall.approvalRisk,
                offersAlways: toolCall.approvalOffersAlways,
                requiresOwnerAuth: toolCall.approvalRequiresOwnerAuth
            )
        }
    }

    enum Phase: Equatable {
        case awaitingDecision
        case authenticating
        case sending
        case answered(ApprovalChoice)
    }

    static let alwaysNote = "Remembers this exact command only"
    /// Shown by Touch ID / password. Short and never built from agent text.
    static let authReason = "Approve an action the agent asked for"

    let request: Request
    @Published private(set) var phase: Phase = .awaitingDecision
    @Published private(set) var errorMessage: String?
    /// The owner's confirmation failed or was cancelled, so Allow became Deny.
    @Published private(set) var deniedByAuthFailure = false

    private let authenticator: ApprovalOwnerAuthenticating
    private let responder: ApprovalResponding
    private var authAttempt = UUID()
    private var sendTask: Task<Void, Never>?

    init(
        request: Request,
        authenticator: ApprovalOwnerAuthenticating,
        responder: ApprovalResponding
    ) {
        self.request = request
        self.authenticator = authenticator
        self.responder = responder
    }

    // MARK: Presentation

    var title: String { request.title }
    /// Exactly what the backend sent.
    var detail: String { request.detail }
    var reasons: [String] { request.reasons }
    /// What the card draws: the same text with invisible characters made visible.
    var displayTitle: String { ApprovalDisplayText.visible(request.title) }
    var displayDetail: String { ApprovalDisplayText.visible(request.detail) }
    var displayReasons: [String] { request.reasons.map(ApprovalDisplayText.visible) }
    var risk: ApprovalRisk { request.risk }

    var showsAlways: Bool { request.offersAlways }
    var alwaysNote: String? { showsAlways ? Self.alwaysNote : nil }
    var ownerAuthNote: String? {
        request.requiresOwnerAuth ? "Allow asks for Touch ID or your password first." : nil
    }

    var buttonsEnabled: Bool { phase == .awaitingDecision }
    /// High-risk buttons can't be focused, so Space can't press them either.
    /// (No card button declares a keyboard shortcut at any risk; a source test pins that.)
    var buttonsFocusable: Bool { request.risk != .high }

    var statusText: String? {
        switch phase {
        case .awaitingDecision: return errorMessage
        case .authenticating: return "Confirm with Touch ID or your password…"
        case .sending: return "Sending your answer…"
        case .answered(.once): return "Allowed once. Waiting for the agent…"
        case .answered(.always): return "Always allowed. Waiting for the agent…"
        case .answered(.deny):
            return deniedByAuthFailure
                ? "Denied: owner confirmation did not succeed."
                : "Denied. Waiting for the agent…"
        }
    }

    // MARK: Decisions

    func choose(_ choice: ApprovalChoice) {
        switch phase {
        case .awaitingDecision:
            break
        case .authenticating:
            // The prompt is up: only Deny may interrupt it.
            guard choice == .deny else { return }
            authAttempt = UUID()        // the dismissed prompt can no longer approve
            authenticator.cancel()
        case .sending, .answered:
            return
        }
        if choice == .always && !request.offersAlways { return }
        if choice == .deny {
            send(.deny, ownerAuthenticated: false)
            return
        }
        guard request.requiresOwnerAuth else {
            send(choice, ownerAuthenticated: false)
            return
        }
        phase = .authenticating
        errorMessage = nil
        let attempt = UUID()
        authAttempt = attempt
        authenticator.authenticate(reason: Self.authReason) { [weak self] ok in
            self?.authenticationFinished(attempt: attempt, choice: choice, ok: ok)
        }
    }

    /// The card left the screen (or the call moved on): drop a pending prompt.
    func cardClosed() {
        guard phase == .authenticating else { return }
        authAttempt = UUID()
        authenticator.cancel()
        phase = .awaitingDecision
    }

    /// Waits for the answer in flight (tests, shutdown).
    func settled() async {
        await sendTask?.value
    }

    // MARK: Private

    private func authenticationFinished(attempt: UUID, choice: ApprovalChoice, ok: Bool) {
        guard phase == .authenticating, attempt == authAttempt else { return }   // stale reply
        if ok {
            send(choice, ownerAuthenticated: true)
        } else {
            deniedByAuthFailure = true
            send(.deny, ownerAuthenticated: false)
        }
    }

    private func send(_ choice: ApprovalChoice, ownerAuthenticated: Bool) {
        phase = .sending
        errorMessage = nil
        let responder = responder
        let approvalId = request.approvalId
        sendTask = Task { [weak self] in
            do {
                try await responder.confirmApproval(
                    approvalId: approvalId, decision: choice.rawValue,
                    ownerAuthenticated: ownerAuthenticated)
                self?.sendFinished(.answered(choice))
            } catch {
                self?.sendFailed(error)
            }
        }
    }

    private func sendFinished(_ phase: Phase) {
        guard self.phase == .sending else { return }
        self.phase = phase
    }

    /// Nothing reached the backend: let the owner answer again.
    private func sendFailed(_ error: Error) {
        guard phase == .sending else { return }
        deniedByAuthFailure = false
        errorMessage = "Could not send your answer: \(error.localizedDescription)"
        phase = .awaitingDecision
    }
}
