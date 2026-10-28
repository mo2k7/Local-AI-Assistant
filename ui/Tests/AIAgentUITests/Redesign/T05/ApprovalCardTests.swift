import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// T05 · Approval card 1b. Shared rules: equal buttons, no default button, Esc = Deny,
// Return does nothing, risk = colour + label + icon, owner auth (C1), host-owned timeout
// (C3/C16), Always Allow only when offered (C17), no focusable decision button (C19),
// pending cards can't collapse, `.floating` adds no approve path, no fixture on the live path.

// MARK: - Fakes

@MainActor
private final class Responder: ApprovalResponding {
    struct Sent: Equatable { let decision: String; let ownerAuthenticated: Bool }
    private(set) var sent: [Sent] = []
    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        sent.append(Sent(decision: decision, ownerAuthenticated: ownerAuthenticated))
    }
}

@MainActor
private final class Auth: ApprovalOwnerAuthenticating {
    var result: Bool?
    private(set) var attempts = 0
    private(set) var cancels = 0
    private var held: (@MainActor (Bool) -> Void)?
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        attempts += 1
        if let result { completion(result) } else { held = completion }
    }
    func cancel() { cancels += 1 }
    func finish(_ ok: Bool) { held?(ok); held = nil }
}

private func request(
    risk: Risk = .medium, offersAlways: Bool = false, requiresOwnerAuth: Bool = false,
    deadline: Date? = nil, tool: String = "Shell", verbatim: String = "rm -rf build/",
    target: String = "", whatHappens: String = "", undo: UndoInfo = .cantUndo(""),
    permission: String = "", why: String = "", askedBy: String = ""
) -> ApprovalRequest {
    ApprovalRequest(id: "approval-t05", risk: risk, tool: tool, icon: "terminal", title: "Delete build/",
                    sentence: "", verbatim: verbatim, target: target, whatHappens: whatHappens, undo: undo,
                    permission: permission, why: why, askedBy: askedBy, deadline: deadline,
                    offersAlways: offersAlways, requiresOwnerAuth: requiresOwnerAuth)
}

@MainActor
private func model(_ approval: ApprovalRequest, auth: Auth = Auth(), responder: Responder = Responder())
    -> (ApprovalCardModel, Responder, Auth)
{
    (ApprovalCardModel(request: .init(approval: approval), authenticator: auth, responder: responder), responder, auth)
}

// MARK: - Owner auth (C1)

@Test @MainActor func highRiskAsksForTouchIDEvenWhenTheHostDoesNot() async {
    let auth = Auth()
    auth.result = true
    let (sut, responder, _) = model(request(risk: .high, requiresOwnerAuth: false), auth: auth)
    #expect(sut.needsOwnerAuth)
    sut.choose(.once)
    await sut.settled()
    #expect(auth.attempts == 1)
    #expect(responder.sent == [.init(decision: "once", ownerAuthenticated: true)])
}

@Test @MainActor func hostRequiredAuthIsNeverDroppedAtLowRisk() async {
    let auth = Auth()
    auth.result = false
    let (sut, responder, _) = model(request(risk: .low, requiresOwnerAuth: true), auth: auth)
    sut.choose(.once)
    await sut.settled()
    #expect(auth.attempts == 1)
    #expect(responder.sent == [.init(decision: "deny", ownerAuthenticated: false)])
}

@Test @MainActor func lowRiskWithoutHostAuthSendsOwnerAuthenticatedFalse() async {
    let auth = Auth()
    let (sut, responder, _) = model(request(risk: .low), auth: auth)
    sut.choose(.once)
    await sut.settled()
    #expect(auth.attempts == 0)
    #expect(responder.sent == [.init(decision: "once", ownerAuthenticated: false)])
}

@Test @MainActor func cancelOnTheTouchIDRowReturnsToTheChoicesAndSendsNothing() async {
    let auth = Auth()
    let (sut, responder, _) = model(request(risk: .high, offersAlways: true), auth: auth)
    sut.choose(.always)
    #expect(sut.phase == .authenticating)
    #expect(ApprovalCardPresentation(model: sut).state == .authenticating(always: true))
    #expect(ApprovalCardPresentation(model: sut).authTitle == "Touch ID to always allow: Delete build/")
    sut.cancelOwnerAuth()
    #expect(auth.cancels == 1)
    #expect(sut.phase == .awaitingDecision)
    auth.finish(true)                    // the dismissed prompt can't approve
    await sut.settled()
    #expect(responder.sent.isEmpty)
    // And the owner can still answer.
    sut.choose(.deny)
    await sut.settled()
    #expect(responder.sent == [.init(decision: "deny", ownerAuthenticated: false)])
}

// MARK: - Host-owned timeout (C3, C16)

@Test @MainActor func onlyTheHostTimesACardOut() async {
    let auth = Auth()
    let (sut, responder, _) = model(request(risk: .high), auth: auth)
    sut.choose(.once)                    // Touch ID up
    sut.hostResolved(.timedOut)
    #expect(auth.cancels == 1)
    #expect(sut.phase == .resolvedByHost(.timedOut))
    auth.finish(true)                    // late reply
    sut.choose(.once)
    sut.choose(.deny)
    await sut.settled()
    #expect(responder.sent.isEmpty)      // the UI never answers for a timed-out card
    let presentation = ApprovalCardPresentation(model: sut)
    #expect(presentation.state == .resolved(.timedOut))
    #expect(presentation.headline == ApprovalCardCopy.deniedTimeout)
    #expect(presentation.closedNote == ApprovalCardCopy.timeoutNote)
}

@Test func countdownIsDisplayOnlyAndTurnsRiskColourInTheLast20s() {
    let now = Date(timeIntervalSince1970: 1_000)
    let presentation = ApprovalCardPresentation(request: request(deadline: now.addingTimeInterval(116)))
    let left = ApprovalCountdown.remaining(until: presentation.request.deadline!, now: now)
    #expect(presentation.timer(remaining: left) ==
            .init(text: "Denies in 1:56", short: "1:56", urgent: false))
    #expect(presentation.timer(remaining: 20).urgent)
    #expect(!presentation.timer(remaining: 21).urgent)
    #expect(presentation.footer(remaining: 17, showsKeys: true).text ==
            "No answer in 17s denies it. Nothing will run.")
    // Past the deadline the card is still pending: nothing decides but the host.
    let past = ApprovalCountdown.remaining(until: now.addingTimeInterval(-5), now: now)
    #expect(past == 0)
    #expect(presentation.timer(remaining: past).short == "0:00")
    #expect(presentation.isOpen)
}

@Test func noHostDeadlineShowsNoCountdown() {
    let presentation = ApprovalCardPresentation(request: request(deadline: nil))
    let timer = presentation.timer(remaining: nil)
    #expect(timer.short.isEmpty)
    #expect(timer.text == ApprovalCardCopy.noDeadline)   // STUB(T05) BACKEND.md R1: honest, no numbers
    #expect(!timer.text.contains(":"))
}

@Test func countdownFormatting() {
    #expect(ApprovalCountdown.mmss(120) == "2:00")
    #expect(ApprovalCountdown.mmss(59.9) == "0:59")
    #expect(ApprovalCountdown.mmss(-3) == "0:00")
}

// MARK: - Buttons and keys (shared rule 1, C17, C19)

@Test func alwaysAllowOnlyWhenOffered() {
    let offered = ApprovalCardPresentation(request: request(offersAlways: true)).buttons(style: .inline)
    #expect(offered.map(\.title) == ["Deny", "Allow Once", "Always Allow"])
    let notOffered = ApprovalCardPresentation(request: request(offersAlways: false)).buttons(style: .inline)
    #expect(notOffered.map(\.title) == ["Deny", "Allow Once"])
}

@Test func floatingStyleNeverDrawsAnAllowOfItsOwn() {
    let buttons = ApprovalCardPresentation(request: request(offersAlways: true)).buttons(style: .floating)
    #expect(buttons.map(\.id) == ["approval.deny"])
    #expect(!ApprovalCardStyle.floating.allowsBuiltInAllow)
    #expect(ApprovalCardStyle.bare.allowsBuiltInAllow && ApprovalCardStyle.inline.allowsBuiltInAllow)
}

@Test func allowOnceShowsTouchIDWhenAuthIsNeeded() {
    let high = ApprovalCardPresentation(request: request(risk: .high)).buttons(style: .inline)
    #expect(high[1].icon == .finger && high[1].help == "Needs Touch ID")
    let low = ApprovalCardPresentation(request: request(risk: .low)).buttons(style: .inline)
    #expect(low[1].icon == .check && low[1].help == "Allow this one time")
}

@Test @MainActor func escIsDenyAndNothingElseIsBound() {
    let specs = ApprovalCardPresentation(request: request(offersAlways: true)).buttons(style: .inline)
    let items = specs.map { spec in
        EqualButtonRow.Item(id: spec.id, title: spec.title, role: spec.isDeny ? .deny : .neutral) {}
    }
    for item in items {
        let binding = EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: true)
        #expect(binding == (item.id == "approval.deny" ? .cancelAction : nil), "\(item.id)")
        #expect(!EqualButtonRow.isFocusable(item, allowsKeyboardActivation: false))
    }
    // A second card on screen binds nothing.
    #expect(items.allSatisfy { EqualButtonRow.keyBinding(for: $0, in: items, escapeTriggersDeny: false) == nil })
    // Button ids map to answers; anything unknown is Deny.
    #expect(ApprovalCardView.choice(for: "approval.allowOnce") == .once)
    #expect(ApprovalCardView.choice(for: "approval.alwaysAllow") == .always)
    #expect(ApprovalCardView.choice(for: "approval.deny") == .deny)
    #expect(ApprovalCardView.choice(for: "anything") == .deny)
}

@Test func footerNamesTheKeysOnlyWhenTheRowBindsEsc() {
    let p = ApprovalCardPresentation(request: request(risk: .low))
    #expect(p.footer(remaining: nil, showsKeys: true) ==
            .init(text: "Nothing runs until you choose", keys: "Esc = Deny · ⏎ does nothing", tone: .secondary))
    #expect(p.footer(remaining: nil, showsKeys: false).keys.isEmpty)
    let high = ApprovalCardPresentation(request: request(risk: .high))
    #expect(high.footer(remaining: nil, showsKeys: true).text ==
            "Allow needs Touch ID · nothing runs until you choose")
    var auth = high
    auth.state = .authenticating(always: false)
    #expect(auth.footer(remaining: 10, showsKeys: true).text == "Cancel or Esc returns to the choices")
}

// MARK: - Risk is never colour alone (shared rule 2)

@Test func riskIsColourLabelAndIcon() {
    let expected: [(Risk, String, IconKey)] = [(.low, "Low risk", .info), (.medium, "Medium risk", .alert),
                                               (.high, "High risk", .octagon)]
    for (risk, label, icon) in expected {
        let p = ApprovalCardPresentation(request: request(risk: risk))
        #expect(p.riskLabel == label)
        #expect(p.riskIcon == icon)
        #expect(ApprovalRiskColors(level: p.level).base == RiskStyle(risk).color)
    }
}

// MARK: - Pending can't collapse (shared rule 3, C15)

@Test func pendingCardsCannotCollapse() {
    var p = ApprovalCardPresentation(request: request())
    for state: ApprovalCardPresentation.State in [.pending, .authenticating(always: false), .sending] {
        p.state = state
        #expect(p.isOpen && !p.canCollapse, "\(state)")
    }
    p.state = .resolved(.deny)
    #expect(!p.isOpen && p.canCollapse)
}

// MARK: - Content

@Test func tableShowsOnlyWhatTheHostSentAndEscapesAgentText() {
    let full = ApprovalCardPresentation(request: request(
        target: "~/Code/ledger/build", whatHappens: "Deleted.", undo: .cantUndo("Can’t be undone."),
        permission: "shell, inside ~/Code", why: "stale \u{202E}build", askedBy: "Step 3 of 5"))
    #expect(full.rows.map(\.key) == ["Target", "What happens", "Can’t undo", "Permission", "Why", "Asked by"])
    #expect(full.rows[2].isWarning)
    #expect(full.rows[3].value == "Shell, inside ~/Code")
    #expect(full.rows[4].value == "“stale ⟨U+202E⟩build”")
    // The live host sends no target/why/… yet: those rows are left out, never invented.
    let live = ApprovalCardPresentation(request: request(permission: "network"))
    #expect(live.rows.map(\.key) == ["Permission"])
    #expect(!ApprovalCardPresentation(request: request(undo: .canUndo("Put back"))).rows[0].isWarning)
}

@Test func verbatimBlockIsNeverShortened() {
    let lines = (1...19).map { "line \($0)" }.joined(separator: "\n")
    let p = ApprovalCardPresentation(request: request(verbatim: lines + "\u{200B}"))
    #expect(p.lineCountText == "19 lines")
    #expect(p.hasMoreLines)
    #expect(p.blockText == lines + "⟨U+200B⟩")
    #expect(ApprovalCardCopy.scrollAll(19) == "Scroll to read all 19 lines. Every line runs.")
    #expect(ApprovalCardPresentation(request: request(verbatim: "ls")).lineCountText == "1 line")
    let empty = ApprovalCardPresentation(request: request(verbatim: ""))
    #expect(empty.lineCountText == nil && empty.blockText == "(no details given)")
}

@Test func closedCopy() {
    var p = ApprovalCardPresentation(request: request(risk: .high))
    p.state = .resolved(.allowOnce)
    p.viaOwnerAuth = true
    #expect(p.headline == "Approved once")
    #expect(p.closedNote == "Confirmed with Touch ID. Ran once. The next time it asks again.")
    p.state = .resolved(.alwaysAllow)
    #expect(p.closedNote == "Saved as a rule for exactly this action, confirmed with Touch ID. "
            + "A different command, folder or amount still asks.")
    p.state = .resolved(.deny)
    #expect(p.headline == "Denied by you")
    p.waited = 14
    #expect(p.timer(remaining: nil).text == "after 0:14")
}

@Test @MainActor func editInSettingsLinksTheExactShellRule() {
    var p = ApprovalCardPresentation(request: request(tool: "Shell", verbatim: "git status"))
    #expect(p.settingsRuleID == nil)     // not answered yet
    p.state = .resolved(.alwaysAllow)
    #expect(p.settingsRuleID == LivePermissionBackend.rule(forShellCommand: "git status").id.uuidString)
    p.state = .resolved(.allowOnce)
    #expect(p.settingsRuleID == nil)
    var files = ApprovalCardPresentation(request: request(tool: "Files"))
    files.state = .resolved(.alwaysAllow)
    #expect(files.settingsRuleID == nil) // no rule store for it (R3): no link
}

// MARK: - Live path

@Test @MainActor func liveToolCallCarriesTheHostRequestIncludingItsDeadline() {
    let call = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-42"),
        "title": .string(""),
        "detail": .string("rm -rf build/"),
        "risk": .string("high"),
        "reasons": .array([.string("deletes files")]),
        "offers_always": .bool(true),
        "requires_owner_auth": .bool(false),
        "expires_at_ms": .int(1_700_000_060_000),
    ])
    let req = ApprovalCardModel.Request(toolCall: call)!
    let sut = ApprovalCardModel(request: req, authenticator: Auth(), responder: Responder())
    let shown = sut.approvalRequest
    #expect(shown.id == "approval-42")
    #expect(shown.title == "Approval needed")
    #expect(shown.tool == "Shell")
    #expect(shown.verbatim == "rm -rf build/")
    #expect(shown.permission == "deletes files")
    #expect(shown.deadline == Date(timeIntervalSince1970: 1_700_000_060))
    #expect(shown.offersAlways && !shown.requiresOwnerAuth)
    #expect(sut.needsOwnerAuth)          // high risk adds it
}

@Test func requestFromApprovalCopiesTheDecisionFields() {
    let approval = request(risk: .low, offersAlways: true, requiresOwnerAuth: true)
    let req = ApprovalCardModel.Request(approval: approval)
    #expect(req.approvalId == approval.id)
    #expect(req.risk == .low && req.offersAlways && req.requiresOwnerAuth)
    #expect(req.detail == approval.verbatim)
    #expect(req.presentation == approval)
}

@Test @MainActor func closureResponderReportsTheDecisionOnce() async {
    var got: [(ApprovalDecision, Bool)] = []
    let auth = Auth()
    auth.result = true
    let sut = ApprovalCardModel(
        request: .init(approval: request(risk: .high, offersAlways: true)), authenticator: auth,
        responder: ClosureApprovalResponder { got.append(($0, $1)) })
    sut.choose(.always)
    sut.choose(.once)
    await sut.settled()
    #expect(got.count == 1)
    #expect(got.first?.0 == .alwaysAllow && got.first?.1 == true)
}

@Test func noFixtureIsReachableFromTheLivePath() throws {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }   // .../ui
    for file in ["ApprovalCard.swift", "ApprovalCardView.swift", "ApprovalCardModel.swift"] {
        let source = try String(contentsOf: url.appendingPathComponent("AIAgentUI/Views/Approval/\(file)"),
                                encoding: .utf8)
            .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(!source.contains("RedesignFixtures"), "\(file)")
        #expect(!source.contains("InMemory"), "\(file)")
    }
    let previews = try String(contentsOf: url.appendingPathComponent("AIAgentUI/Views/Approval/ApprovalCardPreviews.swift"),
                              encoding: .utf8)
    #expect(previews.contains("#if DEBUG"))
}

@Test func everyPrototypeStateHasAPreview() {
    #expect(Set(ApprovalCardDemo.allCases.map(\.rawValue)) ==
            ["waiting", "noDeadline", "touchID", "last20", "once", "always", "denied", "timedOut"])
    for key in ["mkdir", "open", "move", "form", "rm", "sudo", "keychain", "buy", "trash", "fda", "curl"] {
        #expect(RedesignFixtures.approvals[key] != nil, "\(key)")
    }
}

// MARK: - Fix lane A (T13-QA Q-05-*, Q-QA-1)

private func uiRoot() -> URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }   // .../ui
    return url
}

/// Q-05-4: "Allow needs Touch ID" only next to an Allow; the floating card's own row is Deny only.
@Test func footerNamesTouchIDOnlyBesideAnAllow() {
    let high = ApprovalCardPresentation(request: request(risk: .high))
    #expect(high.footer(remaining: nil, showsKeys: true, allowShown: true).text == ApprovalCardCopy.footAuth)
    #expect(high.footer(remaining: nil, showsKeys: true, allowShown: false).text == ApprovalCardCopy.foot)
    #expect(ApprovalCardStyle.floating.allowsBuiltInAllow == false)
}

/// Q-05-3 (C16): with no host deadline the open card carries the "Denies itself" line in
/// every style; with a deadline or once answered it doesn't.
@Test func noDeadlineStandInShowsOnOpenCardsOnly() throws {
    let open = ApprovalCardPresentation(request: request(deadline: nil))
    #expect(open.showsStandIn(open.timer(remaining: nil)))
    let timed = ApprovalCardPresentation(request: request(deadline: Date().addingTimeInterval(60)))
    #expect(!timed.showsStandIn(timed.timer(remaining: 60)))
    var answered = open
    answered.state = .resolved(.deny)
    #expect(!answered.showsStandIn(answered.timer(remaining: nil)))
    // The band draws it for bare and floating cards (the inline card says it in its headline).
    let source = try String(contentsOf: uiRoot().appendingPathComponent("AIAgentUI/Views/Approval/ApprovalCard.swift"),
                            encoding: .utf8)
    // (Without a deadline nothing counts down, so the band reads no clock for it.)
    #expect(source.contains("style != .inline && presentation.request.deadline == nil"))
    #expect(source.contains("&& presentation.showsStandIn(still)"))
}

/// Q-QA-1: three buttons on the 268 pt card go compact (no icons, titles may shrink) so no
/// title truncates; at the normal width nothing changes. Equal width either way.
@Test func narrowCardsDropButtonIconsInsteadOfCuttingTitles() {
    let p = ApprovalCardPresentation(request: request(risk: .high, offersAlways: true))
    let three = p.buttons(style: .inline)
    #expect(three.count == 3)
    let narrowRow = ApprovalCardMetrics.minimumWidth - 30 - 24   // node column + card padding
    #expect(ApprovalCardMetrics.buttonsNeedCompact(three, width: narrowRow))
    #expect(!ApprovalCardMetrics.buttonsNeedCompact(three, width: ApprovalCardMetrics.prototypeWidth - 30 - 24))
    // Compact titles still fit at the minimum scale.
    let each = (narrowRow - 2 * ApprovalCardMetrics.buttonGap) / 3
    for spec in three {
        #expect(ApprovalCardMetrics.titleWidth(spec.title) * ApprovalCardMetrics.compactButtonScale <= each,
                "\(spec.title)")
    }
    let two = ApprovalCardPresentation(request: request(risk: .high)).buttons(style: .inline)
    #expect(!ApprovalCardMetrics.buttonsNeedCompact(two, width: narrowRow))
}

/// The compact layout still builds exactly one decision row with the same key rules.
@Test func compactRowKeepsOneRowAndTheKeyRules() throws {
    let view = try String(contentsOf: uiRoot().appendingPathComponent("AIAgentUI/Views/Approval/ApprovalCardView.swift"),
                          encoding: .utf8)
    #expect(view.components(separatedBy: "EqualButtonRow(").count - 1 == 1)
    #expect(view.contains("allowsKeyboardActivation: model.buttonsFocusable"))
    #expect(view.contains("escapeTriggersDeny: escapeTriggersDeny"))
    #expect(!view.contains("ViewThatFits"))   // no second (hidden) row with its own Esc binding
}
