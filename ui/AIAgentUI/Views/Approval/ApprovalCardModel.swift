//
//  ApprovalCardModel.swift
//  AIAgentUI
//
//  Decision logic behind the approval card (redesign T05, card 1b). `ApprovalCardView`
//  and `ApprovalCard` only render this model and forward clicks.
//
//  Rules the model enforces:
//  - The owner's answer is sent at most once per approval (a second click, or
//    a click while Touch ID is up, is ignored; only Deny may interrupt the
//    prompt).
//  - "Always allow" exists only when the backend offered it (CONFLICTS C17).
//  - Owner auth (Touch ID or login password, through `TouchIDGateModel`) runs before
//    any Allow when the host says `requires_owner_auth` OR the risk is high (C1: the
//    design's high tier can only add auth, never remove a host requirement).
//    `owner_authenticated: true` is sent only after it succeeds. A failed prompt
//    sends "deny"; cancelling it from the card returns to the choices.
//  - The detail is shown exactly as the backend sent it: no trimming, no cap.
//  - No key approves a card (no default button, Return does nothing) and no
//    decision button can take keyboard focus (C19). Esc = Deny only.
//  - The host owns timeouts (C3, C16): the card never decides one. A host-reported
//    resolution (`hostResolved`) closes the card and drops any prompt in flight.
//  - Title, detail and every other agent-sourced string are drawn with
//    bidi/zero-width/control characters made visible (`ApprovalDisplayText`);
//    the raw text is untouched.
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
        /// `request_permission`: the legacy alert.
        case alert
        case none
    }

    static func route(for toolCall: ToolCall) -> Route {
        guard toolCall.status == .pending else { return .none }
        // Approval wins: the backend waits on `approval_id`, whatever the tool is called.
        if toolCall.isApprovalRequest { return .inlineCard }
        if toolCall.name == "request_permission" { return .alert }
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
        /// The full redesign request (tool, icon, table rows, deadline) when one is known.
        /// Display only: every decision uses the fields above, which always match it.
        let presentation: ApprovalRequest?

        init(
            approvalId: String, title: String, detail: String, reasons: [String],
            risk: ApprovalRisk, offersAlways: Bool, requiresOwnerAuth: Bool,
            presentation: ApprovalRequest? = nil
        ) {
            self.approvalId = approvalId
            self.title = title
            self.detail = detail
            self.reasons = reasons
            self.risk = risk
            self.offersAlways = offersAlways
            self.requiresOwnerAuth = requiresOwnerAuth
            self.presentation = presentation
        }

        /// Only a backend-minted approval (`approval-…`) becomes a card.
        init?(toolCall: ToolCall) {
            guard let id = toolCall.approvalId,
                  let mapped = RunEventMapper.approvalRequest(from: toolCall) else { return nil }
            let title = toolCall.approvalTitle.isEmpty ? "Approval needed" : toolCall.approvalTitle
            self.init(
                approvalId: id,
                title: title,
                detail: toolCall.approvalDetail,
                reasons: toolCall.approvalReasons,
                risk: toolCall.approvalRisk,
                offersAlways: toolCall.approvalOffersAlways,
                requiresOwnerAuth: toolCall.approvalRequiresOwnerAuth,
                presentation: mapped.replacingTitle(title)
            )
        }

        /// The redesign request (`RunEvent.needsApproval`, or preview fixtures).
        /// The decision fields are copied, so the card answers exactly this request.
        init(approval: ApprovalRequest) {
            self.init(
                approvalId: approval.id,
                title: approval.title.isEmpty ? "Approval needed" : approval.title,
                detail: approval.verbatim,
                reasons: approval.permission.isEmpty ? [] : [approval.permission],
                risk: ApprovalRisk(rawValue: approval.risk.rawValue) ?? .high,
                offersAlways: approval.offersAlways,
                requiresOwnerAuth: approval.requiresOwnerAuth,
                presentation: approval
            )
        }
    }

    enum Phase: Equatable {
        case awaitingDecision
        case authenticating
        case sending
        case answered(ApprovalChoice)
        /// The host closed the card (timeout, ⌘⌥Esc, another surface). Never set by the UI's
        /// own clock: only `hostResolved` reaches it.
        case resolvedByHost(ApprovalDecision)
    }

    static let alwaysNote = "Remembers this exact command only"
    /// Shown by Touch ID / password. Short and never built from agent text.
    static let authReason = "Approve an action the agent asked for"

    let request: Request
    @Published private(set) var phase: Phase = .awaitingDecision
    @Published private(set) var errorMessage: String?
    /// The owner's confirmation failed, so Allow became Deny.
    @Published private(set) var deniedByAuthFailure = false
    /// Owner auth succeeded for the answer that was sent.
    @Published private(set) var answeredWithOwnerAuth = false
    /// Which Allow the Touch ID prompt in flight is for.
    @Published private(set) var pendingAuthChoice: ApprovalChoice?

    /// When the card appeared and when it was answered ("after 0:14").
    let presentedAt: Date
    @Published private(set) var answeredAt: Date?

    private let gate: TouchIDGateModel
    private let responder: ApprovalResponding
    private let now: () -> Date
    private var authAttempt = UUID()
    private var sendTask: Task<Void, Never>?

    init(
        request: Request,
        authenticator: ApprovalOwnerAuthenticating,
        responder: ApprovalResponding,
        now: @escaping () -> Date = Date.init
    ) {
        self.request = request
        self.gate = TouchIDGateModel(authenticator: authenticator)
        self.responder = responder
        self.now = now
        self.presentedAt = now()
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

    /// The redesign request the card draws (raw text; the view escapes it).
    var approvalRequest: ApprovalRequest {
        if let presentation = request.presentation { return presentation }
        return ApprovalRequest(
            id: request.approvalId,
            risk: Risk(rawValue: request.risk.rawValue) ?? .high,
            tool: "", icon: "shield", title: request.title, sentence: "",
            verbatim: request.detail, target: "", whatHappens: "", undo: .cantUndo(""),
            permission: request.reasons.joined(separator: " · "), why: "", askedBy: "",
            deadline: nil, offersAlways: request.offersAlways,
            requiresOwnerAuth: request.requiresOwnerAuth)
    }

    var showsAlways: Bool { request.offersAlways }
    var alwaysNote: String? { showsAlways ? Self.alwaysNote : nil }
    /// Allow asks for Touch ID / password first: the host said so, or the risk is high (C1).
    var needsOwnerAuth: Bool { request.requiresOwnerAuth || request.risk == .high }
    var ownerAuthNote: String? {
        needsOwnerAuth ? "Allow asks for Touch ID or your password first." : nil
    }

    var buttonsEnabled: Bool { phase == .awaitingDecision }
    /// No decision button can take keyboard focus at any risk (C19), so Tab + Space can't
    /// press one. Esc = Deny is the only key, bound by `EqualButtonRow`.
    var buttonsFocusable: Bool { false }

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
        case .resolvedByHost(.deny): return "Denied by host. Nothing ran."
        case .resolvedByHost(.timedOut): return "Denied: no answer in time. Nothing ran."
        case .resolvedByHost: return nil
        }
    }

    /// The decision the card shows once it is closed.
    var resolvedDecision: ApprovalDecision? {
        switch phase {
        case .answered(.once): return .allowOnce
        case .answered(.always): return .alwaysAllow
        case .answered(.deny): return .deny
        case .resolvedByHost(let decision): return decision
        case .awaitingDecision, .authenticating, .sending: return nil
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
            abandonOwnerAuth()      // the dismissed prompt can no longer approve
        case .sending, .answered, .resolvedByHost:
            return
        }
        if choice == .always && !request.offersAlways { return }
        if choice == .deny {
            send(.deny, ownerAuthenticated: false)
            return
        }
        guard needsOwnerAuth else {
            send(choice, ownerAuthenticated: false)
            return
        }
        phase = .authenticating
        pendingAuthChoice = choice
        errorMessage = nil
        let attempt = UUID()
        authAttempt = attempt
        gate.perform(requiresOwnerAuth: true, reason: Self.authReason, action: {}) { [weak self] outcome in
            self?.authenticationFinished(attempt: attempt, choice: choice, outcome: outcome)
        }
    }

    /// Cancel on the inline Touch ID row (or Esc): back to the choices, nothing sent.
    func cancelOwnerAuth() {
        guard phase == .authenticating else { return }
        abandonOwnerAuth()
        phase = .awaitingDecision
    }

    /// The card left the screen (or the call moved on): drop a pending prompt.
    func cardClosed() {
        cancelOwnerAuth()
    }

    /// The host reports how the approval ended (`RunEvent.approvalResolved`). Only the
    /// host can time a card out; this never sends anything.
    func hostResolved(_ decision: ApprovalDecision) {
        switch phase {
        case .resolvedByHost:
            return
        case .authenticating:
            abandonOwnerAuth()
        case .awaitingDecision, .sending, .answered:
            break
        }
        answeredAt = now()
        phase = .resolvedByHost(decision)
    }

    /// Waits for the answer in flight (tests, shutdown).
    func settled() async {
        await sendTask?.value
    }

    // MARK: Private

    private func abandonOwnerAuth() {
        authAttempt = UUID()        // its report, if any, is now stale
        pendingAuthChoice = nil
        gate.cancel()
        gate.reset()
    }

    private func authenticationFinished(attempt: UUID, choice: ApprovalChoice, outcome: TouchIDGateModel.Outcome) {
        guard phase == .authenticating, attempt == authAttempt else { return }   // stale reply
        pendingAuthChoice = nil
        switch outcome {
        case .authenticated:
            send(choice, ownerAuthenticated: true)
        case .failed:
            deniedByAuthFailure = true
            send(.deny, ownerAuthenticated: false)
        case .cancelled, .ignoredBusy, .ranWithoutAuth:
            // Cancelled from the card: handled by `abandonOwnerAuth`. The others can't
            // happen for a required prompt; fail closed without approving.
            phase = .awaitingDecision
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
                self?.sendFinished(.answered(choice), ownerAuthenticated: ownerAuthenticated)
            } catch {
                self?.sendFailed(error)
            }
        }
    }

    private func sendFinished(_ phase: Phase, ownerAuthenticated: Bool) {
        guard self.phase == .sending else { return }
        answeredWithOwnerAuth = ownerAuthenticated
        answeredAt = now()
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

// MARK: - Closure responder

/// Answers through a closure (`ApprovalCard(request:style:onDecide:)`): the caller routes
/// the decision (to `IPCClient.confirmApproval`, a re-run request, …).
@MainActor
final class ClosureApprovalResponder: ApprovalResponding {
    private let onDecide: @MainActor (ApprovalDecision, Bool) -> Void

    init(_ onDecide: @escaping @MainActor (ApprovalDecision, Bool) -> Void) {
        self.onDecide = onDecide
    }

    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        let mapped: ApprovalDecision
        switch decision {
        case "once": mapped = .allowOnce
        case "always": mapped = .alwaysAllow
        default: mapped = .deny
        }
        onDecide(mapped, ownerAuthenticated)
    }
}

extension ApprovalRequest {
    /// Same request with another title (the card's "Approval needed" fallback).
    func replacingTitle(_ title: String) -> ApprovalRequest {
        ApprovalRequest(
            id: id, risk: risk, tool: tool, icon: icon, title: title, sentence: sentence,
            verbatim: verbatim, target: target, whatHappens: whatHappens, undo: undo,
            permission: permission, why: why, askedBy: askedBy, deadline: deadline,
            offersAlways: offersAlways, requiresOwnerAuth: requiresOwnerAuth)
    }
}
