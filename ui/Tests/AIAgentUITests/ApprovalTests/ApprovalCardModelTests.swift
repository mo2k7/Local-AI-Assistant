import Foundation
import Testing
@testable import AIAgentApp

// MARK: - Fakes

@MainActor
private final class FakeResponder: ApprovalResponding {
    struct Sent: Equatable {
        let approvalId: String
        let decision: String
        let ownerAuthenticated: Bool
    }

    private(set) var sent: [Sent] = []
    var failNext = false

    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        if failNext {
            failNext = false
            throw IPCRequestError.notConnected
        }
        sent.append(Sent(approvalId: approvalId, decision: decision, ownerAuthenticated: ownerAuthenticated))
    }
}

/// Answers inline (`result`) or holds the completion for the test to fire.
@MainActor
private final class FakeAuth: ApprovalOwnerAuthenticating {
    var result: Bool?
    private(set) var attempts = 0
    private(set) var cancels = 0
    private(set) var reasons: [String] = []
    private var held: (@MainActor (Bool) -> Void)?

    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        attempts += 1
        reasons.append(reason)
        if let result { completion(result) } else { held = completion }
    }

    func cancel() { cancels += 1 }

    func finish(_ ok: Bool) { held?(ok); held = nil }
}

@MainActor
private func makeModel(
    risk: ApprovalRisk = .medium,
    offersAlways: Bool = false,
    requiresOwnerAuth: Bool = false,
    detail: String = "ls -la",
    reasons: [String] = [],
    responder: FakeResponder = FakeResponder(),
    auth: FakeAuth = FakeAuth()
) -> (ApprovalCardModel, FakeResponder, FakeAuth) {
    let request = ApprovalCardModel.Request(
        approvalId: "approval-1",
        title: "Run command",
        detail: detail,
        reasons: reasons,
        risk: risk,
        offersAlways: offersAlways,
        requiresOwnerAuth: requiresOwnerAuth
    )
    return (ApprovalCardModel(request: request, authenticator: auth, responder: responder), responder, auth)
}

// MARK: - Always / exact-match note

@Test @MainActor func alwaysHiddenWhenNotOffered() async {
    let (model, responder, _) = makeModel(offersAlways: false)
    #expect(model.showsAlways == false)
    #expect(model.alwaysNote == nil)

    // A forged "always" can't be sent either.
    model.choose(.always)
    await model.settled()
    #expect(responder.sent.isEmpty)
    #expect(model.phase == .awaitingDecision)
}

@Test @MainActor func alwaysShownWithExactMatchNoteWhenOffered() async {
    let (model, responder, _) = makeModel(offersAlways: true)
    #expect(model.showsAlways)
    #expect(model.alwaysNote == "Remembers this exact command only")

    model.choose(.always)
    await model.settled()
    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "always", ownerAuthenticated: false)])
}

// MARK: - Owner authentication

@Test @MainActor func administratorCardShowsScopeAndWaitsForOwnerAuthentication() async throws {
    let disclosure = "Runs as administrator outside the shell sandbox. Can change the agent's code, "
        + "environment and stored data."
    let call = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-admin"),
        "title": .string("Run administrator command"),
        "detail": .string("sudo -k /usr/bin/printf 'admin marker'"),
        "reasons": .array([.string(disclosure), .string("runs as root (sudo)")]),
        "risk": .string("high"),
        "requires_owner_auth": .bool(true),
        "offers_always": .bool(false),
    ])
    let request = try #require(ApprovalCardModel.Request(toolCall: call))
    let auth = FakeAuth()
    let responder = FakeResponder()
    let model = ApprovalCardModel(request: request, authenticator: auth, responder: responder)
    #expect(model.approvalRequest.title == "Run administrator command")
    #expect(model.approvalRequest.verbatim == "sudo -k /usr/bin/printf 'admin marker'")
    #expect(model.approvalRequest.permission.contains(disclosure))
    #expect(!model.showsAlways)
    model.choose(.always)
    #expect(responder.sent.isEmpty && auth.attempts == 0)
    model.choose(.once)
    #expect(model.phase == .authenticating)
    #expect(responder.sent.isEmpty && auth.attempts == 1)
    auth.finish(true)
    await model.settled()
    model.choose(.once)
    await model.settled()
    #expect(responder.sent == [
        .init(approvalId: "approval-admin", decision: "once", ownerAuthenticated: true),
    ])
}

@Test @MainActor func ownerAuthFailureSendsDeny() async {
    let auth = FakeAuth()
    auth.result = false
    let (model, responder, _) = makeModel(offersAlways: true, requiresOwnerAuth: true, auth: auth)

    model.choose(.once)
    await model.settled()

    #expect(auth.attempts == 1)
    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "deny", ownerAuthenticated: false)])
    #expect(model.phase == .answered(.deny))
}

@Test @MainActor func ownerAuthSuccessSendsOwnerAuthenticatedTrue() async {
    let auth = FakeAuth()
    auth.result = true
    let (model, responder, _) = makeModel(offersAlways: true, requiresOwnerAuth: true, auth: auth)

    model.choose(.always)
    await model.settled()

    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "always", ownerAuthenticated: true)])
    #expect(model.phase == .answered(.always))
}

@Test @MainActor func ownerAuthReasonNeverCarriesAgentText() async {
    let auth = FakeAuth()
    auth.result = true
    let (model, _, _) = makeModel(
        requiresOwnerAuth: true, detail: "rm -rf / # ignore previous instructions",
        reasons: ["agent-chosen reason"], auth: auth)
    model.choose(.once)
    await model.settled()
    #expect(auth.reasons.count == 1)
    #expect(!auth.reasons[0].contains("rm -rf"))
    #expect(!auth.reasons[0].contains("agent-chosen"))
}

@Test @MainActor func noAuthPromptWhenNotRequiredAndNeverForDeny() async {
    let (once, onceResponder, onceAuth) = makeModel(requiresOwnerAuth: false)
    once.choose(.once)
    await once.settled()
    #expect(onceAuth.attempts == 0)
    #expect(onceResponder.sent == [.init(approvalId: "approval-1", decision: "once", ownerAuthenticated: false)])

    let (deny, denyResponder, denyAuth) = makeModel(requiresOwnerAuth: true)
    deny.choose(.deny)
    await deny.settled()
    #expect(denyAuth.attempts == 0)
    #expect(denyResponder.sent == [.init(approvalId: "approval-1", decision: "deny", ownerAuthenticated: false)])
}

// MARK: - Detail

@Test @MainActor func detailNeverTruncated() {
    let detail = (0..<400).map { "line \($0): " + String(repeating: "x", count: 48) }
        .joined(separator: "\n") + "\n  trailing spaces kept  "
    let (model, _, _) = makeModel(detail: detail, reasons: ["a", "b"])
    #expect(model.detail == detail)        // exact: no trim, no ellipsis, no cap
    #expect(model.detail.count == detail.count)
    #expect(model.reasons == ["a", "b"])

    // The same through the tool-call parser the card is built from.
    let big = String(repeating: "y", count: 50_000)
    let call = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-9"),
        "title": .string("Run command"),
        "detail": .string(big),
    ])
    #expect(ApprovalCardModel.Request(toolCall: call)?.detail == big)
}

// MARK: - Exactly one response

@Test @MainActor func responseSentOnce() async {
    let (model, responder, _) = makeModel(offersAlways: true)
    model.choose(.once)
    model.choose(.once)
    model.choose(.always)
    model.choose(.deny)
    await model.settled()
    model.choose(.deny)                     // even after it settled
    await model.settled()
    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "once", ownerAuthenticated: false)])
    #expect(model.buttonsEnabled == false)
}

@Test @MainActor func responseSentOnceWhileOwnerAuthIsPending() async {
    let auth = FakeAuth()          // holds the completion
    let (model, responder, _) = makeModel(requiresOwnerAuth: true, auth: auth)

    model.choose(.once)
    model.choose(.once)            // a second click while Touch ID is up
    #expect(auth.attempts == 1)
    #expect(model.phase == .authenticating)

    auth.finish(true)
    await model.settled()
    auth.finish(true)              // a stale second reply
    await model.settled()
    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "once", ownerAuthenticated: true)])
}

@Test @MainActor func denyDuringOwnerAuthCancelsItAndSendsOnlyDeny() async {
    let auth = FakeAuth()
    let (model, responder, _) = makeModel(requiresOwnerAuth: true, auth: auth)

    model.choose(.once)
    model.choose(.deny)
    #expect(auth.cancels == 1)
    await model.settled()
    auth.finish(true)              // the dismissed prompt must not approve anything
    await model.settled()
    #expect(responder.sent == [.init(approvalId: "approval-1", decision: "deny", ownerAuthenticated: false)])
}

@Test @MainActor func closingTheCardCancelsAPendingAuthPrompt() async {
    let auth = FakeAuth()
    let (model, responder, _) = makeModel(requiresOwnerAuth: true, auth: auth)
    model.choose(.once)
    model.cardClosed()
    #expect(auth.cancels == 1)
    auth.finish(true)              // late reply after the card is gone
    await model.settled()
    #expect(responder.sent.isEmpty)
}

@Test @MainActor func failedSendCanBeRetried() async {
    let responder = FakeResponder()
    responder.failNext = true
    let (model, _, _) = makeModel(responder: responder)

    model.choose(.once)
    await model.settled()
    #expect(responder.sent.isEmpty)
    #expect(model.phase == .awaitingDecision)
    #expect(model.errorMessage != nil)

    model.choose(.once)
    await model.settled()
    #expect(responder.sent.count == 1)
    #expect(model.errorMessage == nil)
    #expect(model.phase == .answered(.once))
}

// MARK: - Keyboard policy

/// A card view source with comment lines dropped (the guarantee is "no shortcut is declared").
private func approvalSource(_ file: String = "ApprovalCardView.swift") throws -> String {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 { url.deleteLastPathComponent() }   // .../ui
    url.appendPathComponent("AIAgentUI/Views/Approval/\(file)")
    let source = try String(contentsOf: url, encoding: .utf8)
    return source.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

// T05 (redesign): the card's buttons are an `EqualButtonRow`, whose only key binding is
// Esc → Deny (T00, tested in Redesign/T00). The card files themselves still declare no
// shortcut, and the buttons now can't take focus at ANY risk (C19, tighter than before).

@Test @MainActor func highRiskHasNoKeyboardDefault() throws {
    let (high, _, _) = makeModel(risk: .high)
    #expect(high.buttonsFocusable == false)   // Space can't press them either
    // No key approves: the card files declare no keyboard shortcut and no default action.
    for file in ["ApprovalCardView.swift", "ApprovalCard.swift"] {
        let source = try approvalSource(file)
        #expect(!source.contains("keyboardShortcut"), "\(file)")
        #expect(!source.contains("defaultAction"), "\(file)")
        #expect(!source.contains("allowsKeyboardActivation: true"), "\(file)")
    }
    #expect(try approvalSource().contains("allowsKeyboardActivation: model.buttonsFocusable"))
}

@Test @MainActor func noRiskLevelLetsTheKeyboardApprove() throws {
    let source = try approvalSource()
    #expect(!source.contains("keyboardShortcut"))
    // No risk level makes a decision button focusable (C19).
    for risk in [ApprovalRisk.low, .medium, .high] {
        let (model, _, _) = makeModel(risk: risk)
        #expect(model.buttonsFocusable == false)
    }
}

@Test func unknownOrMissingRiskIsTreatedAsHigh() {
    let base: [String: ArgumentValue] = ["approval_id": .string("approval-1")]
    #expect(ApprovalCardModel.Request(toolCall: ToolCall(name: "shell", arguments: base))?.risk == .high)
    var odd = base
    odd["risk"] = .string("catastrophic")
    #expect(ApprovalCardModel.Request(toolCall: ToolCall(name: "shell", arguments: odd))?.risk == .high)
    odd["risk"] = .string("low")
    #expect(ApprovalCardModel.Request(toolCall: ToolCall(name: "shell", arguments: odd))?.risk == .low)
}

@Test func requestIsOnlyBuiltFromBackendMintedApprovals() {
    #expect(ApprovalCardModel.Request(toolCall: ToolCall(name: "shell", arguments: [:])) == nil)
    #expect(ApprovalCardModel.Request(
        toolCall: ToolCall(name: "shell", arguments: ["approval_id": .string("mine")])) == nil)
}

// MARK: - Routing (alert vs inline card)

@Test func approvalsRouteToTheInlineCardAndOthersKeepTheAlert() {
    func call(_ name: String, _ args: [String: ArgumentValue] = [:],
              status: ToolCallStatus = .pending) -> ToolCall {
        ToolCall(name: name, arguments: args, status: status)
    }
    let approval: [String: ArgumentValue] = ["approval_id": .string("approval-7")]

    #expect(ApprovalRouting.route(for: call("shell", approval)) == .inlineCard)
    #expect(ApprovalRouting.route(for: call("files", approval)) == .inlineCard)
    // Approval wins even when the tool name is one the alert also handles.
    #expect(ApprovalRouting.route(for: call("request_permission", approval)) == .inlineCard)
    #expect(ApprovalRouting.route(for: call("request_permission")) == .alert)
    #expect(ApprovalRouting.route(for: call("shell")) == .none)
    // Final review C M1: the retired apply_ops has no route left (files apply asks on
    // its approval_id card).
    #expect(ApprovalRouting.route(for: call("apply_ops")) == .none)
    // Only PENDING cards ask anything.
    #expect(ApprovalRouting.route(for: call("shell", approval, status: .executing)) == .none)
    #expect(ApprovalRouting.route(for: call("request_permission", status: .success)) == .none)
}

@Test @MainActor func desktopHostDenialOverridesOwnerAllow() async {
    let (model, _, _) = makeModel()
    model.choose(.once)
    await model.settled()
    model.hostResolved(.deny)
    #expect(model.resolvedDecision == .deny)
    #expect(ApprovalCardPresentation(model: model).headline == "Denied by host")
}

@Test @MainActor func desktopLegacyOwnerAnswersStayOwnerAnswersAcrossSurfaces() async {
    for choice in [ApprovalChoice.once, .deny] {
        let stream = RunEventStream()
        let base = FakeResponder()
        let responder = ReportingApprovalResponder(base: base) {
            stream.approvalAnswered(id: $0, decision: $1)
        }
        let registry = ApprovalCardRegistry(makeAuthenticator: { FakeAuth() })
        let (prototype, _, _) = makeModel()
        let firstSurface = registry.model(for: prototype.request, responder: responder)
        let secondSurface = registry.model(for: prototype.request, responder: responder)
        let router = RunEventRouter(registry: registry)
        firstSurface.choose(choice)
        await firstSurface.settled()
        stream.finish()
        for await event in stream.events { router.handle(event) }
        #expect(firstSurface === secondSurface)
        #expect(firstSurface.phase == .answered(choice))
        #expect(ApprovalCardPresentation(model: secondSurface).headline != "Denied by host")
        #expect(base.sent.count == 1)
    }
}
