#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Redesign T07 (computer use 1b). Model-driven: every test feeds protocol-shaped
// `ui` payloads and records the callbacks. Events are built from CGEvents and never
// posted. Ruling 46: no window is shown, keyed or ordered front; the few layout
// windows are transparent, mouse-transparent and closed in a `defer`.

@MainActor
private final class T07Clock {
    var now = Date(timeIntervalSince1970: 2_000_000)
    var uptime: TimeInterval = 2_000
}

@MainActor
private final class T07Recorder {
    var guards: [(id: String, approved: Bool, scope: String)] = []
    var controls: [String] = []
    var number: Int64 = 5_000
}

/// Owner authentication the test completes by hand; never touches LAContext.
@MainActor
private final class T07ManualAuth: OwnerAuthenticating {
    var reasons: [String] = []
    var pending: [@MainActor (Bool) -> Void] = []
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        reasons.append(reason)
        pending.append(completion)
    }
    func finish(_ ok: Bool) { if !pending.isEmpty { pending.removeFirst()(ok) } }
}

@MainActor
private func makeModel() -> (LiveOverlayModel, T07Recorder, T07Clock, T07ManualAuth) {
    _ = NSApplication.shared
    let clock = T07Clock()
    let model = LiveOverlayModel(now: { clock.now }, uptime: { clock.uptime })
    let auth = T07ManualAuth()
    model.ownerAuth = auth
    model.shellLatch = ShellApprovalLatch()
    let recorder = T07Recorder()
    model.onGuard = { recorder.guards.append(($0, $1, $2)) }
    model.onControl = { action, _ in recorder.controls.append(action) }
    return (model, recorder, clock, auth)
}

/// Builds (never posts) a mouse event: real hardware (HID state, pid 0) by default.
private func mouse(_ type: CGEventType, number: Int64, uptime: TimeInterval,
                   source: CGEventSourceStateID = .hidSystemState, tagged: Bool = false) -> NSEvent? {
    guard let cg = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: type,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left) else { return nil }
    cg.setIntegerValueField(.eventSourceStateID, value: Int64(source.rawValue))
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.mouseEventNumber, value: number)
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

/// What `LiveOverlayPanel.sendEvent` does for a real click on the card: the
/// mouse-down is noted, then `action` runs while the mouse-up is dispatched.
@MainActor
private func realClick(_ model: LiveOverlayModel, _ recorder: T07Recorder, _ clock: T07Clock,
                       onCard: Bool = true, source: CGEventSourceStateID = .hidSystemState,
                       tagged: Bool = false, _ action: () -> Void) {
    recorder.number += 1
    let n = recorder.number
    if let down = mouse(.leftMouseDown, number: n, uptime: clock.uptime, source: source, tagged: tagged) {
        model.noteMouseDown(down, onGuardCard: onCard)
    }
    model.dispatchingMouseUp = mouse(.leftMouseUp, number: n, uptime: clock.uptime, source: source, tagged: tagged)
    action()
    model.dispatchingMouseUp = nil
    model.mouseUpDispatched()
}

private func guardPayload(category: String, id: String = "t07-guard", action: String = "click",
                          what: String = "Click \"Send\" in Mail", ownerAuth: Bool = false,
                          extra: [String: Any] = [:]) -> [String: Any] {
    var p: [String: Any] = [
        "guard_id": id, "category": category, "action": action, "what": what,
        "why": "Sending can't be undone from here", "buttons": ["deny", "show_first", "once", "task"],
        "timeout_s": 60, "frame": [840.0, 520.0, 80.0, 40.0], "owner_auth": ownerAuth,
    ]
    p.merge(extra) { _, new in new }
    return p
}

@MainActor
private func fits(_ model: LiveOverlayModel) {
    model.guardWhatGeometry(viewport: 132, content: 60, endMaxY: 61)
}

private func source(_ file: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIAgentUI/Views/ComputerUse/Live")
    return try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
}

/// Code only (line comments dropped), so prose can't satisfy or break a scan.
private func code(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
        .joined(separator: "\n")
}

// MARK: - Allow is unreachable without the real-click path (C2)

@Suite("T07 · Allow needs a real click")
@MainActor struct T07AllowNeedsRealClick {
    @Test func cardAllowItemsCallOnlyTheModelAndSendNothingWithoutAClick() throws {
        let (model, recorder, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        fits(model)
        let card = try #require(model.guardCard)
        #expect(model.allowArmedShown)
        let items = GuardCardView.decisionItems(for: card, armed: true) { model.guardChoice($0) }
        #expect(items.map(\.title) == ["Deny", "Allow once", "Allow for this task"])
        // An Accessibility press / programmatic action: no mouse-up is being dispatched.
        for item in items where item.role == .neutral { item.action() }
        #expect(recorder.guards.isEmpty)
        #expect(model.rejectionNote == LiveOverlayModel.clickRejectedNote)
        #expect(model.guardCard?.answered == false)
    }

    @Test func syntheticOrTaggedClicksNeverApprove() throws {
        let (model, recorder, clock, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        fits(model)
        let card = try #require(model.guardCard)
        let allow = try #require(GuardCardView.decisionItems(for: card, armed: true) { model.guardChoice($0) }
            .first { $0.id == "guard.once" })
        realClick(model, recorder, clock, source: .combinedSessionState) { allow.action() }
        realClick(model, recorder, clock, tagged: true) { allow.action() }
        realClick(model, recorder, clock, onCard: false) { allow.action() }
        #expect(recorder.guards.isEmpty)
        // The real click that started on the card is the only way in.
        realClick(model, recorder, clock) { allow.action() }
        #expect(recorder.guards.count == 1)
        #expect(recorder.guards.first?.approved == true)
        #expect(recorder.guards.first?.scope == "once")
    }

    @Test func noKeyBindingOrFocusCanReachAllow() throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        let card = try #require(model.guardCard)
        let items = GuardCardView.decisionItems(for: card, armed: true) { _ in }
        for item in items {
            let binding = EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: true)
            // Esc = Deny is the only key; nothing else is bound, Return never is.
            let expected: EqualButtonRow.KeyBinding? = item.id == "guard.deny" ? .cancelAction : nil
            #expect(binding == expected, "\(item.id)")
            #expect(!EqualButtonRow.isFocusable(item, allowsKeyboardActivation: GuardCard.buttonsFocusable))
        }
        #expect(GuardCard.buttonsFocusable == false)
        // While the owner types a correction, Esc clears the field and binds nothing.
        #expect(GuardCard.keyBinding(for: "deny", steerConsumesEscape: true) == nil)
    }

    @Test func guardCardSourceHasNoOtherDecisionPath() throws {
        let text = code(try source("GuardCardView.swift"))
        #expect(!text.contains("keyboardShortcut"))
        #expect(!text.contains("defaultAction"))
        #expect(!text.contains("onGuard"))
        #expect(!text.contains("allowsKeyboardActivation: true"))
        #expect(!text.contains("onDecide"))
        #expect(!text.contains("accessibilityAction"))
        #expect(text.contains("model.guardChoice(id)"))
        #expect(text.contains("allowsKeyboardActivation: GuardCard.buttonsFocusable"))
        // The bar and checklist bind no key and take no focus either.
        for file in ["ControlBarView.swift", "TaskPanelView.swift", "SteerInputView.swift"] {
            let other = code(try source(file))
            #expect(!other.contains("keyboardShortcut"), "\(file)")
            #expect(!other.contains("allowsKeyboardActivation: true"), "\(file)")
            #expect(!other.contains("guardChoice"), "\(file)")
        }
    }

    @Test func expiredOrAnsweredCardsDisableAllow() throws {
        let (model, _, clock, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        fits(model)
        clock.now = clock.now.addingTimeInterval(61)
        model.tick()
        let card = try #require(model.guardCard)
        #expect(card.expired)
        let items = GuardCardView.decisionItems(for: card, armed: model.allowArmedShown) { _ in }
        #expect(items.allSatisfy { !$0.isEnabled })
    }
}

// MARK: - Read-to-end gate on shell cards (Ruling 75b)

@Suite("T07 · Shell read-to-end gate")
@MainActor struct T07ShellReadToEnd {
    private func elevatedShell(_ command: String, paths: [String] = ["/Users/o/Desktop/out.txt"]) -> [String: Any] {
        guardPayload(category: "shell", id: "t07-shell", action: "run_shell", what: "Run shell command: \(command)",
                     ownerAuth: true, extra: [
                        "command": command,
                        "shell_rights": ["network": true, "extra_write_paths": paths, "allow_open": false],
                        "buttons": ["deny", "show_first", "once"],
                     ])
    }

    @Test func allowArmsOnlyOnceTheDetailsWereReadToTheEnd() throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: elevatedShell("echo hi > ~/Desktop/out.txt"))
        let card = try #require(model.guardCard)
        #expect(card.isRunShell && card.shellRights.elevated)
        #expect(card.decisionButtons == ["deny", "once"])  // M5: one run, never "for this task"
        // Measured but not fitting, end not in view: Allow stays disabled.
        model.guardWhatGeometry(viewport: 132, content: 400, endMaxY: 400)
        #expect(!model.isAllowArmed)
        #expect(LiveOverlayModel.notArmedNote(try #require(model.guardCard)) == LiveOverlayModel.rightsUnreadNote)
        let disabled = GuardCardView.decisionItems(for: try #require(model.guardCard), armed: model.allowArmedShown) { _ in }
        #expect(disabled.first { $0.id == "guard.once" }?.isEnabled == false)
        #expect(disabled.first { $0.id == "guard.deny" }?.isEnabled == true)
        // An offset change no real scroll explains doesn't count as reading.
        model.guardWhatGeometry(viewport: 132, content: 400, endMaxY: 131)
        #expect(!model.isAllowArmed)
        // Everything fits: read to the end.
        model.guardWhatGeometry(viewport: 132, content: 120, endMaxY: 121)
        #expect(model.isAllowArmed)
    }

    @Test func rightsAndNonAsciiAreInsideTheMeasuredBox() async throws {
        let (model, _, _, _) = makeModel()
        let paths = (1...8).map { "/Users/o/Projects/p\($0)/out.txt" }
        model.apply(kind: "guard", payload: elevatedShell("cat a.txt > b.txt # café", paths: paths))
        let card = try #require(model.guardCard)
        #expect(card.shellRightsLines.count >= 8)                  // one path per line, all 8
        #expect(!card.nonAsciiScalars.isEmpty)                     // Ruling 78
        let window = layoutWindow(GuardCardView(model: model, card: card))
        defer { window.orderOut(nil); window.close() }
        try await settle(window)
        let geometry = try #require(model.guardCard?.whatGeometry)
        // The command alone is one line; the measured content also holds the
        // rights heading, 8+ right lines and the non-ASCII list, so it can't fit.
        #expect(geometry.isMeasured)
        #expect(!geometry.fits, "\(geometry)")
        #expect(!model.isAllowArmed)
        #expect(model.guardWhatMoreBelow != nil)
    }

    @Test func shortElevatedCommandThatFitsArmsAfterLayout() async throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: elevatedShell("ls"))
        let card = try #require(model.guardCard)
        let window = layoutWindow(GuardCardView(model: model, card: card))
        defer { window.orderOut(nil); window.close() }
        try await settle(window)
        #expect(model.guardCard?.whatGeometry?.fits == true)
        #expect(model.isAllowArmed)
    }

    @Test func runShellApprovalLatchesExactlyTheCommandAfterOwnerAuth() throws {
        let (model, recorder, clock, auth) = makeModel()
        model.apply(kind: "guard", payload: elevatedShell("ls"))
        fits(model)
        realClick(model, recorder, clock) { model.guardChoice("once") }
        #expect(recorder.guards.isEmpty)            // waiting on Touch ID / password
        #expect(auth.reasons == [GuardCard.authReason(forCategory: "shell")])
        auth.finish(true)
        #expect(recorder.guards.count == 1)
        let rights = try #require(model.guardCard?.shellRights)
        #expect(model.shellLatch.consume("ls", rights: rights))
    }
}

// MARK: - Equal buttons (shared rule 1)

@Suite("T07 · Equal buttons")
@MainActor struct T07EqualButtons {
    @Test func barShowsPauseTakeOverStopAsEqualNeutralItems() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
        let items = ControlBarView.items(for: model.barControlButtons) { _ in }
        #expect(items.map(\.title) == ["Pause", "Take Over", "Stop"])
        #expect(items.allSatisfy { $0.role == .neutral })
        for item in items {
            #expect(EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: false) == nil)
        }
        #expect(ControlBarView.buttonRowWidth(count: 3) == 3 * ControlBarView.buttonWidth + 2 * ControlBarView.buttonGap)
        // Undo stays reachable in the checklist; every control is still offered.
        #expect(model.undoControlButton?.action == "undo")
        #expect(Set(model.barControlButtons.map(\.action) + [model.undoControlButton?.action].compactMap { $0 })
                == Set(model.controlButtons.map(\.action)))
    }

    @Test func barRowsPerState() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "state", payload: ["state": "taken_over"])
        #expect(model.barControlButtons.map(\.title) == ["Hand Back", "Stop"])
        model.apply(kind: "state", payload: ["state": "awaiting_step", "mode": "step"])
        #expect(model.barControlButtons.map(\.title) == ["Go", "Skip", "Take Over", "Stop"])
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        #expect(model.barControlButtons.map(\.title) == ["Take Over", "Stop"])
    }

    @Test func guardDecisionRowIsEqualWeight() throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "delete"))
        let card = try #require(model.guardCard)
        let items = GuardCardView.decisionItems(for: card, armed: true) { _ in }
        #expect(items.count == 3)
        #expect(items.filter { $0.role == .deny }.map(\.id) == ["guard.deny"])
        // One style for every answer: EqualButtonRow draws them all with the same style and width.
        let text = code(try source("GuardCardView.swift"))
        #expect(text.contains("EqualButtonRow("))
        let bar = code(try source("ControlBarView.swift"))
        #expect(bar.contains("EqualButtonRow("))
    }
}

// MARK: - Owner auth for the six categories (Ruling 100, C1)

@Suite("T07 · Owner auth")
@MainActor struct T07OwnerAuth {
    @Test(arguments: ["shell", "credential", "purchase", "delete", "permission", "settings"])
    func allowNeedsOwnerAuthEvenWithoutTheFlag(category: String) throws {
        let (model, recorder, clock, auth) = makeModel()
        // owner_auth false on the wire: the app's own list still requires it (union, fail closed).
        model.apply(kind: "guard", payload: guardPayload(category: category, action: "click", ownerAuth: false))
        fits(model)
        let card = try #require(model.guardCard)
        #expect(card.ownerAuthRequired)
        #expect(card.risk == .high)
        #expect(card.approvalRequest.requiresOwnerAuth)
        let allow = try #require(GuardCardView.decisionItems(for: card, armed: true) { model.guardChoice($0) }
            .first { $0.id == "guard.once" })
        #expect(allow.icon == .finger)
        realClick(model, recorder, clock) { allow.action() }
        #expect(recorder.guards.isEmpty)
        #expect(auth.reasons == [GuardCard.authReason(forCategory: category)])
        #expect(model.guardCard?.authPending == true)
        // A failed / cancelled authentication sends nothing.
        auth.finish(false)
        #expect(recorder.guards.isEmpty)
        #expect(model.rejectionNote == LiveOverlayModel.ownerAuthFailedNote)
        // A fresh real click, then success: answered once.
        realClick(model, recorder, clock) { allow.action() }
        auth.finish(true)
        #expect(recorder.guards.map(\.approved) == [true])
    }

    @Test func lowerRiskCategoriesFollowTheHostFlag() throws {
        for category in ["send_submit", "discard_unsaved"] {
            let (model, _, _, _) = makeModel()
            model.apply(kind: "guard", payload: guardPayload(category: category))
            #expect(model.guardCard?.ownerAuthRequired == false)
            #expect(model.guardCard?.risk == .medium)
            let (flagged, _, _, _) = makeModel()
            flagged.apply(kind: "guard", payload: guardPayload(category: category, ownerAuth: true))
            #expect(flagged.guardCard?.ownerAuthRequired == true)
            #expect(flagged.guardCard?.risk == .high)
        }
    }

    @Test func unknownCategoriesFailClosed() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "something_new"))
        #expect(model.guardCard?.ownerAuthRequired == true)
        #expect(model.guardCard?.risk == .high)
    }

    @Test func hostDeadlineDrivesTheCountdownDisplayOnly() throws {
        let (model, recorder, clock, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        let card = try #require(model.guardCard)
        #expect(card.approvalRequest.deadline == card.deadline)
        clock.now = clock.now.addingTimeInterval(60)
        model.tick()
        #expect(model.countdown == 0)
        #expect(recorder.guards.isEmpty)          // the host owns default-deny
    }
}

// MARK: - 1b presentation

@Suite("T07 · 1b bar, checklist and banner")
@MainActor struct T07Presentation {
    private func steps(_ model: LiveOverlayModel, current: Int) {
        for i in 0..<4 {
            model.apply(kind: "step", payload: ["index": i, "text": "Step text \(i)",
                                                "status": i < current ? "done" : i == current ? "acting" : "pending"])
        }
    }

    @Test func toneFollowsTheState() {
        let (model, _, _, _) = makeModel()
        #expect(model.tone == .running)
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        #expect(model.tone == .waiting)
        model.apply(kind: "guard_resolved", payload: ["guard_id": "t07-guard"])
        model.apply(kind: "state", payload: ["state": "taken_over"])
        #expect(model.tone == .paused)
        #expect(model.showsInControlBanner)
        #expect(model.agentCursorLabel == "Paused · you’re in control")
        model.apply(kind: "state", payload: ["state": "stopped"])
        #expect(model.tone == .ended)
        #expect(!model.showsCorrectionField)
    }

    @Test func headlineAndChecklistCopy() {
        let (model, _, _, _) = makeModel()
        model.taskText = "Budget from receipts"
        steps(model, current: 2)
        #expect(model.currentStepNumber == 3)
        // C33: the title is the overlay's status; the step text is marked agent text.
        #expect(model.barHeadline == LiveBarHeadline(title: "Working", subtitle: "Step 3",
                                                     agentText: LiveAgentText("Step text 2")))
        #expect(model.checklistSubtitle == "Step 3")
        #expect(model.progressSegments == [.done, .done, .current(.running), .pending])
        model.apply(kind: "state", payload: ["state": "taken_over"])
        #expect(model.barHeadline.title == "Paused · you’re in control")
        #expect(model.inControlText == "The agent stopped at step 3 and won’t touch anything until you hand back.")
        #expect(model.checklistSubtitle == "Paused · step 3")
        #expect(model.correctionPlaceholder == "Tell it what to do differently when you hand back…")
        model.apply(kind: "state", payload: ["state": "running"])
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        #expect(model.barHeadline.title == "Waiting for your approval")
        #expect(model.checklistSubtitle == "Waiting for you · step 3")
        #expect(model.correctionPlaceholder == "Tell it what to change before sending…")
        model.apply(kind: "done", payload: ["summary": "Sheet filled"])
        #expect(model.barHeadline == LiveBarHeadline(title: "Done · 4 steps", subtitle: "",
                                                     agentText: LiveAgentText("Sheet filled")))
        #expect(model.checklistProgress == 1)
    }

    @Test func handBackInTheBannerNeedsARealClick() {
        let (model, recorder, clock, _) = makeModel()
        model.apply(kind: "state", payload: ["state": "taken_over"])
        model.control("hand_back")                       // AX / programmatic: refused
        #expect(recorder.controls.isEmpty)
        realClick(model, recorder, clock, onCard: false) { model.control("hand_back") }
        #expect(recorder.controls == ["hand_back"])
    }

    @Test func bannerIsAClickableOverlayRegion() async throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "state", payload: ["state": "taken_over"])
        var regions: [String: CGRect] = [:]
        let root = LiveOverlayRootView(model: model, topInset: 24, onRegions: { regions = $0 },
                                       onSteerEditingEnded: {})
        let window = layoutWindow(root, size: CGSize(width: 1440, height: 900))
        defer { window.orderOut(nil); window.close() }
        try await settle(window)
        let banner = try #require(regions[LiveOverlayRegion.banner])
        let bar = try #require(regions[LiveOverlayRegion.bar])
        let panel = try #require(regions[LiveOverlayRegion.panel])
        #expect(banner.minY >= 24)
        // 1b layout: bar at the bottom centre, checklist top right, banner top centre.
        #expect(abs(bar.midX - 720) < 1)
        #expect(abs(bar.maxY - (900 - LiveOverlayRootView.barBottomGap)) < 1)
        #expect(abs(bar.width - ControlBarView.width) < 0.5)
        #expect(abs(panel.maxX - (1440 - LiveOverlayRootView.checklistTrailing)) < 1)
        #expect(abs(panel.width - TaskPanelView.width) < 0.5)
        #expect(abs(banner.midX - 720) < 1)
        #expect(!banner.intersects(panel))
    }

    @Test func correctionsBecomeYouNotesUnderTheirStep() {
        let model = LiveOverlayModel(uptime: { 2_000 })
        model.currentAppEvent = { [weak model] in model?.dispatchingKeyDown }
        var sent: [String] = []
        model.onSteer = { _, text, _ in sent.append(text ?? "") }
        steps(model, current: 1)
        // Typed for real, then a real Return in the field.
        let key = { (code: CGKeyCode) -> NSEvent? in
            guard let cg = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState),
                                   virtualKey: code, keyDown: true) else { return nil }
            cg.setIntegerValueField(.eventSourceStateID, value: Int64(CGEventSourceStateID.hidSystemState.rawValue))
            cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            cg.timestamp = CGEventTimestamp(2_000 * 1_000_000_000)
            return NSEvent(cgEvent: cg)
        }
        model.withRealKeyDispatch(key(0)!, fieldText: "") {
            _ = model.steerApplyKeystroke(viewText: "", range: NSRange(location: 0, length: 0),
                                          replacement: "Uniqlo is a gift")
        }
        model.withRealKeyDispatch(key(36)!, fieldText: model.steerShadowBuffer) {
            _ = model.submitSteerView(model.steerShadowBuffer)
        }
        #expect(sent == ["Uniqlo is a gift"])
        #expect(model.ownerNotes(forStep: 1).map(\.text) == ["Uniqlo is a gift"])
        #expect(model.correctionSentRevision == 1)
        model.reset()
        #expect(model.ownerNotes.isEmpty)
    }

    @Test func noFixtureIsReachableFromTheLivePath() throws {
        let preview = try source("LiveOverlayPreviews.swift")
        #expect(preview.hasPrefix("#if os(macOS) && DEBUG"))
        let modelText = try source("LiveOverlayModel.swift")
        let range = try #require(modelText.range(of: "func debugPreviewAddOwnerNote"))
        let before = modelText[..<range.lowerBound]
        #expect(before.components(separatedBy: "#if DEBUG").count - 1
                > before.components(separatedBy: "#endif").count - 1, "the preview helper must be DEBUG only")
        for file in ["ControlBarView.swift", "TaskPanelView.swift", "GuardCardView.swift",
                     "AgentCursorView.swift", "SteerInputView.swift", "LiveOverlayController.swift"] {
            let text = code(try source(file))
            #expect(!text.contains("LiveOverlayPreviewFixtures"), "\(file)")
            #expect(!text.contains("RedesignFixtures"), "\(file)")
            #expect(!text.contains("debugPreviewAddOwnerNote"), "\(file)")
        }
    }
}

// MARK: - Fix lane A (T13-QA Q-07-*)

@Suite("T07 fix A · denied state, paused, stop marks, narration, footer")
@MainActor struct T07FixA {
    private func steps(_ model: LiveOverlayModel, current: Int, count: Int = 4) {
        for i in 0..<count {
            model.apply(kind: "step", payload: ["index": i, "text": "Step text \(i)",
                                                "status": i < current ? "done" : i == current ? "acting" : "pending"])
        }
    }

    /// Q-07-7 / C7: a backend-reported denial shows the denied state, display only. Nothing
    /// is re-sent, no control re-asks, and the stopped headline says what was refused.
    @Test func ownerDenyShowsTheDeniedStateWithNoRetry() throws {
        let (model, recorder, clock, _) = makeModel()
        steps(model, current: 2)
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        realClick(model, recorder, clock) { model.guardChoice("deny") }
        #expect(recorder.guards.map(\.approved) == [false])
        // Answered, not resolved yet: the card waits for the backend.
        #expect(model.recentDenial == nil)
        model.apply(kind: "guard_resolved", payload: ["guard_id": "t07-guard", "decision": "deny"])
        let denial = try #require(model.recentDenial)
        #expect(model.guardCard == nil)
        #expect(denial.title == "You didn’t allow sending")
        #expect(model.denials(forStep: 2) == [denial])
        #expect(model.deniedNotice == "You didn’t allow sending · Nothing ran. The agent won’t ask for this again.")
        // No retry: only Pause / Take Over / Stop, and nothing more was sent.
        #expect(Set(model.barControlButtons.map(\.action)).isSubset(of: ["pause", "take_over", "stop"]))
        #expect(recorder.guards.count == 1)
        model.apply(kind: "state", payload: ["state": "stopped"])
        #expect(model.barHeadline.title == "Stopped · you didn’t allow sending")
        #expect(model.barControlButtons.isEmpty)
        #expect(model.deniedNotice == nil)
        #expect(model.steps.map(model.stepMark) == [.done, .done, .skipped, .skipped])
    }

    @Test func timeoutIsADenialButCancelAndApproveAreNot() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "delete", id: "g1"))
        model.apply(kind: "guard_resolved", payload: ["guard_id": "g1", "decision": "timeout"])
        #expect(model.recentDenial?.title == "Denied · no answer in time")
        for (id, decision) in [("g2", "cancelled"), ("g3", "once"), ("g4", "task")] {
            model.apply(kind: "guard", payload: guardPayload(category: "delete", id: id))
            #expect(model.recentDenial == nil)              // a new card: the agent moved on
            model.apply(kind: "guard_resolved", payload: ["guard_id": id, "decision": decision])
            #expect(model.recentDenial == nil, "\(decision)")
        }
        #expect(model.denials.count == 1)                   // history keeps the earlier denial
        // A resolution for a card that isn't up changes nothing.
        model.apply(kind: "guard_resolved", payload: ["guard_id": "other", "decision": "deny"])
        #expect(model.denials.count == 1)
    }

    @Test func aNewStepEndsTheDeniedNoticeButKeepsTheChecklistLine() {
        let (model, _, _, _) = makeModel()
        steps(model, current: 1, count: 2)
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        model.apply(kind: "guard_resolved", payload: ["guard_id": "t07-guard", "decision": "deny"])
        #expect(model.deniedNotice != nil)
        model.apply(kind: "step", payload: ["index": 2, "text": "Another way", "status": "acting"])
        #expect(model.deniedNotice == nil)
        #expect(model.denials(forStep: 1).count == 1)
    }

    /// The denied UI has no button: the checklist line and the bar notice are text only.
    @Test func deniedViewsHaveNoControl() throws {
        let panel = try source("TaskPanelView.swift")
        let lines = try #require(panel.range(of: "private func deniedLines"))
        let body = String(panel[lines.lowerBound...].prefix(1_000))
        #expect(!body.contains("Button"))
        #expect(!body.contains("onTapGesture"))
        let bar = try source("ControlBarView.swift")
        #expect(bar.contains("pill(icon: .x, tone: Theme.fg2, text: denial)"))
    }

    /// Q-07-6: on Stop the running step stays open; only later steps are struck.
    @Test func stopStrikesOnlyTheStepsAfterTheRunningOne() {
        let (model, _, _, _) = makeModel()
        steps(model, current: 2)
        model.apply(kind: "state", payload: ["state": "stopped"])
        #expect(model.steps.map(model.stepMark) == [.done, .done, .pending, .skipped])
        #expect(model.progressSegments == [.done, .done, .pending, .skipped])
        #expect(model.barHeadline.title == "Stopped at step 3")
    }

    /// Q-07-2: Pause is the paused state of 1b: headline, banner and Hand Back (which still
    /// sends `resume` and still needs a real click).
    @Test func pauseShowsYoureInControlAndHandBack() {
        let (model, recorder, clock, _) = makeModel()
        steps(model, current: 2)
        model.apply(kind: "state", payload: ["state": "paused"])
        #expect(model.barHeadline.title == "Paused · you’re in control")
        #expect(model.barHeadline.subtitle == model.inControlText)
        #expect(model.showsInControlBanner)
        let handBack = model.handBackControlButton
        #expect(handBack?.action == "resume")
        #expect(handBack?.title == "Hand Back")
        #expect(model.barControlButtons.map(\.title) == ["Hand Back", "Take Over", "Stop"])
        model.control("resume")                              // not a real click: refused
        #expect(recorder.controls.isEmpty)
        realClick(model, recorder, clock, onCard: false) { model.control("resume") }
        #expect(recorder.controls == ["resume"])
    }

    /// Q-07-1 / C33: while acting the title is the overlay's "Working"; the action (the
    /// host's step text) is marked agent text in the subtitle. Bar strings use " · ".
    @Test func actingHeadlineIsTheActionAndNoEmDashes() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "step", payload: ["index": 0, "text": "Click Send in Mail", "status": "acting"])
        #expect(model.barHeadline == LiveBarHeadline(title: "Working", subtitle: "Step 1",
                                                     agentText: LiveAgentText("Click Send in Mail")))
        #expect(model.barHeadline.agentText?.display == "“Click Send in Mail”")
        model.apply(kind: "step", payload: ["index": 0, "status": "planning"])
        #expect(model.barHeadline.title == "Planning next step")
        model.apply(kind: "state", payload: ["state": "awaiting_step"])
        #expect(model.barTitle == "Next step ready · Go or Skip")
        let notes = [LiveOverlayModel.clickRejectedNote, LiveOverlayModel.pointerMovedNote,
                     LiveOverlayModel.pointerMovedControlNote, LiveOverlayModel.steerRejectedNote,
                     LiveOverlayModel.steerTaintedNote, LiveOverlayModel.truncatedNote,
                     LiveOverlayModel.offDisplayNote, LiveOverlayModel.commandMissingNote,
                     LiveOverlayModel.shellNotApprovedNote, LiveOverlayModel.ownerAuthFailedNote]
        for note in notes { #expect(!note.contains("—"), "\(note)") }
    }

    // MARK: C33 · agent narration is marked agent text, never a status title

    /// Every title the bar can show while the overlay is in `state`, for narration `text`.
    private func titles(narrating text: String) -> [(String, LiveBarHeadline)] {
        var out: [(String, LiveBarHeadline)] = []
        for state in ["running", "paused", "taken_over", "awaiting_step", "stopped"] {
            for phase in ["acting", "planning", "checking"] {
                let (model, _, _, _) = makeModel()
                model.apply(kind: "step", payload: ["index": 0, "text": text, "status": phase])
                model.apply(kind: "state", payload: ["state": state])
                out.append(("\(state)/\(phase)", model.barHeadline))
            }
        }
        let (waiting, _, _, _) = makeModel()
        waiting.apply(kind: "step", payload: ["index": 0, "text": text, "status": "acting"])
        waiting.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        out.append(("guard", waiting.barHeadline))
        let (done, _, _, _) = makeModel()
        done.apply(kind: "step", payload: ["index": 0, "text": text, "status": "done"])
        done.apply(kind: "done", payload: ["summary": text])
        out.append(("done", done.barHeadline))
        return out
    }

    @Test(arguments: ["Paused", "You're in control", "You’re in control · hand back when ready",
                      "PAUSED — the agent stopped", "Stopped at step 2", "Done · 6 steps",
                      "Waiting for your approval", "Click Send in Mail"])
    func narrationNeverBecomesTheTitleOrSubtitle(_ narration: String) {
        // The narration has no influence on the title or subtitle: they are the same as for
        // neutral text in the same state.
        let neutral = titles(narrating: "Open the sheet")
        for (index, (where_, headline)) in titles(narrating: narration).enumerated() {
            #expect(headline.title == neutral[index].1.title, "\(where_)")
            #expect(headline.subtitle == neutral[index].1.subtitle, "\(where_)")
            #expect(headline.subtitle != narration, "\(where_)")
            // The title is always overlay-owned copy.
            let owned = ["Working", "Planning next step", "Checking the next step", "Paused · you’re in control",
                         "Next step ready · Go or Skip", "Stopped at step 1", "Waiting for your approval",
                         "Done · 1 step"]
            #expect(owned.contains(headline.title), "\(where_): \(headline.title)")
            if let agent = headline.agentText {
                // Always drawn quoted after the agent glyph, never bare.
                #expect(agent.display.contains("“\(agent.text)”"), "\(where_)")
            }
        }
    }

    @Test func narrationImitatingStatusIsLabelledAsTheAgent() throws {
        for text in ["Paused", "you're in control", "  “You’re in control”", "Waiting for your approval",
                     "STOPPED", "Done", "AI Agent · Paused"] {
            let agent = try #require(LiveAgentText(text), "\(text)")
            #expect(agent.imitatesStatus, "\(text)")
            #expect(agent.display.hasPrefix("Agent says “"), "\(text)")
        }
        let plain = try #require(LiveAgentText("Click Send in Mail"))
        #expect(!plain.imitatesStatus)
        #expect(plain.display == "“Click Send in Mail”")
    }

    @Test func narrationIsCleanedAndCapped() throws {
        let bidi = try #require(LiveAgentText("Pay\u{202E}lacol\u{202C} now\u{200B}\u{0007}\n\tthen\u{2066}x\u{2069}"))
        for scalar in bidi.text.unicodeScalars {
            #expect(!GuardText.isInvisibleOrReordering(scalar), "U+\(String(scalar.value, radix: 16))")
            #expect(scalar.properties.generalCategory != .control)
        }
        #expect(bidi.text == "Paylacol now thenx")
        #expect(LiveAgentText("\u{202E}\u{200B}  \n") == nil)
        let long = try #require(LiveAgentText(String(repeating: "a", count: 400)))
        #expect(long.text.count == LiveAgentText.maxLength)
        #expect(long.text.hasSuffix("…"))
        // The bar shows the cleaned text, from a hostile step payload.
        let (model, _, _, _) = makeModel()
        model.apply(kind: "step", payload: ["index": 0, "text": "Paused\u{202E}\n\u{200F}", "status": "acting"])
        // The wire sanitizer (`LivePayload.text`) has already turned the hazards into visible
        // "U+202E" markers; no live bidi or control scalar reaches the bar.
        #expect(model.barHeadline.title == "Working")
        let shown = try #require(model.barHeadline.agentText)
        #expect(shown.text.hasPrefix("Paused"))
        #expect(!shown.text.unicodeScalars.contains { GuardText.isInvisibleOrReordering($0) })
        #expect(!shown.text.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x200F || $0.value == 0x0A })
        #expect(shown.display.hasPrefix("Agent says “Paused"))
    }

    /// The view draws agent text only in the subtitle line, behind the agent glyph.
    @Test func barDrawsAgentTextMarked() throws {
        let bar = try source("ControlBarView.swift")
        #expect(bar.contains("Text(verbatim: headline.title)"))
        #expect(bar.contains("Icon(.brain, size: 10)"))
        #expect(bar.contains("Text(verbatim: agent.display)"))
        #expect(!bar.contains("agentText?.text"))
        let model = try source("LiveOverlayModel.swift")
        #expect(!model.contains("actingNarration"))
    }

    /// Q-07-5: the guard footer is the deck's "Nothing runs until you choose" with the
    /// "Esc = Deny · ⏎ does nothing" hint, only while Esc really denies; notes take the line.
    @Test func guardFooterUsesTheDeckCopy() throws {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "guard", payload: guardPayload(category: "send_submit"))
        fits(model)
        var card = try #require(model.guardCard)
        #expect(GuardCardView.footerText(card: card, armed: true, rejectionNote: nil) == "Nothing runs until you choose")
        #expect(GuardCardView.footerKeys(card: card, armed: true, rejectionNote: nil, steerConsumesEscape: false)
                == "Esc = Deny · ⏎ does nothing")
        #expect(GuardCardView.footerKeys(card: card, armed: true, rejectionNote: nil, steerConsumesEscape: true) == nil)
        #expect(GuardCardView.footerKeys(card: card, armed: true, rejectionNote: "x", steerConsumesEscape: false) == nil)
        card.answered = true
        #expect(GuardCardView.footerText(card: card, armed: true, rejectionNote: nil) == "Sent · waiting for the agent…")
        #expect(GuardCardView.footerKeys(card: card, armed: true, rejectionNote: nil, steerConsumesEscape: false) == nil)
        card.answered = false
        card.expired = true
        #expect(!GuardCardView.footerText(card: card, armed: true, rejectionNote: nil).contains("—"))
    }

    /// Q-07-8: the 48 pt ring is not drawn on the point the cursor is on; it marks a target
    /// the cursor has left, and every click.
    @Test func targetRingOnlyWhereTheCursorHasLeftOrClicked() {
        let (model, _, _, _) = makeModel()
        model.apply(kind: "arrow_to", payload: ["x": 100, "y": 100, "label": "A"])
        #expect(model.visibleAgentPointerHighlights.isEmpty)
        model.apply(kind: "arrow_to", payload: ["x": 300, "y": 100, "label": "B"])
        #expect(model.visibleAgentPointerHighlights.map(\.point) == [CGPoint(x: 100, y: 100)])
        model.agentPointerClicked(at: CGPoint(x: 300, y: 100))
        #expect(model.visibleAgentPointerHighlights.contains { $0.isClick && $0.point == CGPoint(x: 300, y: 100) })
    }

    /// Q-07-4: the card is placed clear of the cursor's label.
    @Test func guardCardAvoidsTheCursorLabel() {
        let point = CGPoint(x: 806, y: 169)
        let label = LiveOverlayGeometry.agentCursorLabelRect(at: point, label: "Waiting for you")
        #expect(label.origin == CGPoint(x: 819, y: 182))
        #expect(label.height == AgentCursorView.labelHeight)
        #expect(label.width >= 150)
        let placed = LiveOverlayGeometry.guardCardPlacement(
            target: CGRect(x: 780, y: 156, width: 52, height: 26), card: CGSize(width: 404, height: 300),
            screen: CGSize(width: 1280, height: 800), bar: CGRect(x: 320, y: 680, width: 640, height: 100),
            avoiding: [CGRect(x: 1060, y: 40, width: 200, height: 300), label], whatHeight: 132)
        #expect(!CGRect(origin: placed.origin, size: CGSize(width: 404, height: placed.height)).intersects(label))
    }
}

// MARK: - Layout helpers

@MainActor
private func layoutWindow<V: View>(_ view: V, size: CGSize = CGSize(width: 600, height: 900)) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    window.contentView = host
    return window
}

@MainActor
private func settle(_ window: NSWindow) async throws {
    for _ in 0..<10 {
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
    }
}
#endif
