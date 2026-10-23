#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 13b-2: the live overlay, owner-input monitor and push-to-talk bound to
// ComputerUseAgent. Ruling 46: no panel is created or shown (the overlay is a
// fake driver around a real model), no event tap or key monitor is installed,
// no microphone or recogniser is touched, nothing is posted.

@MainActor
final class FakeOverlayDriver: LiveOverlayDriving {
    let model = LiveOverlayModel()
    var interactionSuspended = false { didSet { suspendLog.append(interactionSuspended) } }
    private(set) var suspendLog: [Bool] = []
    var onHidden: (@MainActor () -> Void)?
    private(set) var handled: [String] = []
    private(set) var began: [String] = []
    private(set) var hides = 0
    func handle(kind: String, payload: [String: Any]) {
        handled.append(kind)
        model.apply(kind: kind, payload: payload)
    }
    func beginSession(task: String) {
        began.append(task)
        model.reset()
        model.taskText = task
    }
    func hide() {
        hides += 1
        model.talkDisarmed()
        onHidden?()
    }
    var visible = true
    var isVisible: Bool { visible && !began.isEmpty }
    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        CGRect(x: 0, y: 0, width: 100, height: 80).contains(point)
    }
    private(set) var scheduledHides: [TimeInterval] = []
    func scheduleHide(after seconds: TimeInterval) { scheduledHides.append(seconds) }
}

@MainActor
private final class StubRecognizer: SpeechRecognizing {
    var isAvailable = true
    var supportsOnDeviceRecognition = true
    func start(onResult: @escaping @MainActor (String, Bool) -> Void, onError: @escaping @MainActor (String) -> Void,
               onInterrupted: @escaping @MainActor (String) -> Void) throws {}
    func finish() {}
    func cancel() {}
}

@MainActor
private final class StubAuthorization: SpeechAuthorizing, MicrophoneAuthorizing {
    var status: SpeechAuthorization = .authorized
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) { completion(.authorized) }
}

/// Everything the glue built, for the tests to drive.
@MainActor
final class GlueWorld {
    let ipc = FakeLiveIPC()
    let scene: FakeScene
    let overlay = FakeOverlayDriver()
    let panels = PanelLog()
    let agent: ComputerUseAgent
    var glue: LiveSessionGlue!
    private(set) var monitors: [UserInputMonitor] = []
    private(set) var pttSessions: [PushToTalkSession] = []
    private(set) var pttCallbacks: [LivePTTCallbacks] = []
    var tapInstalls = true
    var secureInput = false
    var cursor = CGPoint(x: 40, y: 40)
    var clock: TimeInterval = 0
    /// A10: what the guard notifier posted and withdrew (nothing real is ever
    /// posted). "Away" follows `clock` and the owner's input only (Ruling 9).
    private(set) var notifications: [(identifier: String, title: String, body: String, sound: Bool)] = []
    private(set) var withdrawn: [String] = []
    /// A10 (final review I2): how often the glue asked for notification permission
    /// (nothing real is ever requested). `nil` answers model a system prompt the
    /// owner has not answered yet: the request is fire-and-forget either way.
    private(set) var notificationAuthorizationRequests = 0

    init(executor: ((FakeScene) -> LiveActionExecutor)? = nil) {
        let scene = FakeScene()
        self.scene = scene
        agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: executor?(scene) ?? scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: true,
                                 permissions: { (true, true) },
                                 presentApproval: { [panels] request, respond in panels.add(request.approvalId, respond) })
        glue = LiveSessionGlue(
            agent: agent, overlay: overlay, registry: scene.registry,
            makeMonitor: { [unowned self] cb in
                let monitor = UserInputMonitor(
                    onRealInput: cb.onRealInput, isOverlayInput: { _ in false },
                    onDegraded: cb.onDegraded, onLimited: cb.onLimited,
                    tapHealth: TapHealthProbe(status: { .enabled }, reenable: {}),
                    fallback: FallbackMonitorHooks(install: { _ in nil }, remove: { _ in }),
                    eventTapInstaller: { [unowned self] in self.tapInstalls },
                    isSecureInputEnabled: { [unowned self] in self.secureInput })
                monitors.append(monitor)
                return monitor
            },
            makePTT: { [unowned self] model, cb in
                let ptt = PushToTalk(onPartial: cb.onPartial, onFinal: cb.onFinal, onUnavailable: cb.onUnavailable,
                                     recognizer: StubRecognizer(), authorization: StubAuthorization(),
                                     microphone: StubAuthorization(), isHeld: { _ in true },
                                     isSuspended: cb.isSuspended, pollInterval: nil, releaseTail: nil)
                let session = PushToTalkSession(model: model, ptt: ptt, isSuspended: cb.isSuspended,
                                                isTrusted: { false }, onUnavailable: cb.onUnavailable)
                pttSessions.append(session)
                pttCallbacks.append(cb)
                return session
            },
            startsKeyMonitors: false,
            cursorLocation: { [unowned self] in self.cursor },
            uptime: { [unowned self] in self.clock },
            guardPost: { [unowned self] id, title, body, sound in notifications.append((id, title, body, sound)) },
            guardWithdraw: { [unowned self] id in withdrawn.append(id) },
            requestGuardNotifications: { [unowned self] in notificationAuthorizationRequests += 1 })
    }

    /// The owner approves a task: the live session starts.
    func startSession(_ id: String = "task-1", summary: String = "Do it") {
        agent.handle(event("approval_request", ["approval_id": id, "kind": "task", "reasons": ["computer_use"],
                                                "action_type": "computer_use", "summary": summary]))
        panels.shown.last?.respond(true)
    }

    func click(_ op: String) -> IPCSystemEvent {
        event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": op,
                      "action": ["type": "click", "element_id": scene.id("Save")]])
    }

    func finishHandoff() {
        cursor = CGPoint(x: 500, y: 400)
        clock += 1
        glue.pollHandoff()
        clock += 1
        glue.pollHandoff()
    }
}

@MainActor private func lastActOK(_ ipc: FakeLiveIPC) -> Bool { (ipc.actResults.last?["ok"] as? Bool) ?? false }

@MainActor private func waitFor(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<100 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
}

// MARK: 1 — the overlay sink lifts the no-view refusal

@Test @MainActor func boundOverlaySinkLiftsNoUIRefusal() async throws {
    let w = GlueWorld()
    #expect(w.agent.uiSink is NoopLiveUISink)
    w.startSession(summary: "Rename the file")
    #expect(w.agent.uiSink is LiveOverlaySink)
    #expect(w.overlay.began == ["Rename the file"])
    w.agent.handle(w.click("a1"))
    await settle(w.agent)
    #expect(lastActOK(w.ipc), "\(w.ipc.actResults.last ?? [:])")
    // ui events reach the overlay model.
    w.agent.handle(event("ui", ["kind": "step", "index": 1, "text": "Open Finder", "status": "acting"]))
    #expect(w.overlay.handled == ["step"])
    #expect(w.overlay.model.steps.map(\.text) == ["Open Finder"])
    // Session end: the sink is unbound, the refusal is back.
    w.agent.handle(event("ui", ["kind": "done", "summary": "ok"]))
    #expect(w.overlay.handled == ["step", "done"])
    #expect(w.agent.uiSink is NoopLiveUISink)
}

// MARK: 2 — overlay hit-testing

@Test @MainActor func overlayWindowNumbersExcludeClickThroughPanel() {
    let controller = LiveOverlayController(model: LiveOverlayModel())   // no panel is ever created here
    let tester: any OverlayHitTesting = controller
    #expect(tester.overlayWindowNumbers.isEmpty)                         // no panel yet: nothing excluded
    let me: pid_t = 77, other: pid_t = 88
    let p = CGPoint(x: 400, y: 300)
    let panel = OwnWindows.CGWindowInfo(number: 41, ownerPid: me, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 1)
    let target = OwnWindows.CGWindowInfo(number: 3, ownerPid: other, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), alpha: 1)
    #expect(!OwnWindows.topWindowIsOurs(at: p, windows: [panel, target], ownPid: me,
                                        overlayWindowNumbers: LiveOverlayController.windowNumbers(panelNumber: 41),
                                        overlayInteractive: false))
    #expect(OwnWindows.topWindowIsOurs(at: p, windows: [panel, target], ownPid: me,
                                       overlayWindowNumbers: LiveOverlayController.windowNumbers(panelNumber: 41),
                                       overlayInteractive: true))
    #expect(LiveOverlayController.windowNumbers(panelNumber: nil).isEmpty)
    // The agent hands the overlay to its executor.
    let w = GlueWorld()
    w.agent.overlayHitTester = controller
    #expect(w.agent.executorOverlayIsSet)
}

// MARK: 3 — the approval token lives in the overlay model

@Test func approvalTokenOnlyConstructibleInOverlayModel() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIAgentUI")
    let model = try String(contentsOf: root.appendingPathComponent("Views/ComputerUse/Live/LiveOverlayModel.swift"),
                           encoding: .utf8)
    #expect(model.contains("struct OverlayApprovalToken"))
    #expect(model.contains("fileprivate init()"))
    let latch = try String(contentsOf: root.appendingPathComponent(
        "Services/ComputerUse/Live/ShellApprovalLatch.swift"), encoding: .utf8)
    #expect(!latch.contains("struct OverlayApprovalToken"))
    #expect(!latch.contains("onlyTheLiveOverlayModelMayCreateThis"))
    #expect(tokenScanViolations("let t = OverlayApprovalToken.makeForTesting()").contains("test factory"))
    #expect(tokenScanViolations("let t = OverlayApprovalToken()").contains("construction"))
}

// MARK: 5 — overlay actions reach the agent

@Test @MainActor func overlayActionsReachAgentHooks() async throws {
    let w = GlueWorld()
    w.startSession()
    let model = w.overlay.model
    model.onControl?("take_over", nil)
    #expect(w.agent.ownerHolds)
    model.onControl?("hand_back", nil)
    w.finishHandoff()
    #expect(!w.agent.ownerHolds)
    model.onControl?("pause", nil)
    #expect(w.agent.ownerHolds)
    model.onControl?("resume", nil)
    w.finishHandoff()
    model.onControl?("undo", nil)
    model.onControl?("set_mode", "step")
    model.onSteer?("type", "use the blue one", nil)
    model.onSteer?("point", nil, CGPoint(x: 240, y: 215))               // inside "Save"
    model.apply(kind: "guard", payload: ["guard_id": "g1", "category": "send_submit",
                                        "what": "Send", "why": "Submit", "buttons": ["once", "deny"],
                                        "timeout_s": 60])
    model.onGuard?("g1", true, "once")
    w.finishHandoff()
    model.onGuard?("g2", false, "once")
    await waitFor { w.ipc.controls.count >= 6 && w.ipc.steers.count >= 2 && w.ipc.confirms.count >= 3 }
    #expect(w.ipc.controls.map(\.action) == ["take_over", "hand_back", "pause", "resume", "undo", "set_mode"])
    #expect(w.ipc.controls.last?.mode == "step")
    #expect(w.ipc.steers.map(\.kind) == ["type", "point"])
    #expect(w.ipc.steerDetails.last?.elementId == w.scene.id("Save"))
    #expect(w.ipc.steerDetails.last?.point == CGPoint(x: 240, y: 215))
    let guards = w.ipc.confirms.filter { $0.requestId.hasPrefix("g") }
    #expect(guards.map(\.requestId) == ["g1", "g2"])
    #expect(guards.map(\.approved) == [true, false])
    #expect(guards.map(\.scope) == ["once", nil])
}

// MARK: 6 — owner-input monitor

/// Builds (never posts) an untagged mouse-down: the owner's, as far as the monitor can tell.
func ownerClick() -> CGEvent? {
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 10, y: 10),
            mouseButton: .left)
}

extension GlueWorld {
    func state(_ s: String) { agent.handle(event("ui", ["kind": "state", "state": s, "mode": "auto"])) }
    var takeOvers: Int { ipc.controls.filter { $0.action == "take_over" }.count }
}

@Test @MainActor func realInputTriggersTakeOver() async throws {
    let w = GlueWorld()
    w.startSession()
    let monitor = try #require(w.monitors.last)
    #expect(monitor.isRunning)
    let armedBeforeRunning = monitor.isArmed
    #expect(!armedBeforeRunning)                              // armed only once the session runs
    w.state("running")
    let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                     mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left))
    monitor.process(click)                                    // untagged = the owner's (never posted)
    #expect(w.agent.ownerHolds)
    await waitFor { !w.ipc.controls.isEmpty }
    #expect(w.ipc.controls.map(\.action) == ["take_over"])
}

@Test @MainActor func monitorStoppedOnKillSwitch() async throws {
    let w = GlueWorld()
    w.startSession()
    let monitor = try #require(w.monitors.last)
    #expect(monitor.isRunning)
    w.agent.killSwitch()
    #expect(!monitor.isRunning)
    #expect(w.overlay.hides >= 1)
    // Session end stops it too.
    w.startSession("task-2")
    let second = try #require(w.monitors.last)
    #expect(second.isRunning)
    w.agent.handle(event("ui", ["kind": "done", "summary": "ok"]))
    #expect(!second.isRunning)
}

@Test @MainActor func degradedAndLimitedShownInPanel() async throws {
    let w = GlueWorld()
    w.tapInstalls = false                                     // no tap: detection is limited
    w.startSession()
    #expect(w.overlay.model.ownerInputNote == UserInputMonitor.tapUnavailableReason)
    w.secureInput = true
    try #require(w.monitors.last).checkSecureInput()
    #expect(w.overlay.model.ownerInputLimitation == UserInputMonitor.secureInputReason)
    w.secureInput = false
    try #require(w.monitors.last).checkSecureInput()
    #expect(w.overlay.model.ownerInputLimitation == nil)
}

// MARK: Ruling 108 — the monitor's arming follows the session state

@Test @MainActor func handBackKeepsAgentPausedWhileOwnerLeavesControls() async throws {
    let w = GlueWorld()
    w.startSession()
    w.agent.sendControl("take_over")
    w.state("taken_over")
    w.overlay.model.onControl?("hand_back", nil)
    // Releasing the local gate immediately lets the exit gesture take over again.
    #expect(w.agent.ownerHolds)
    #expect(w.overlay.model.handoffPending)
    // Movement and time spent over the bar never release the paused agent.
    w.clock = 1
    w.glue.pollHandoff()
    #expect(w.agent.ownerHolds)
    w.cursor = CGPoint(x: 150, y: 90)
    w.clock = 2
    w.glue.pollHandoff()
    w.cursor = CGPoint(x: 300, y: 150)
    w.clock = 3
    w.glue.pollHandoff()
    #expect(w.agent.ownerHolds)
    w.clock = 3.2
    w.glue.pollHandoff()
    #expect(w.agent.ownerHolds)
    w.clock = 3.5
    w.glue.pollHandoff()
    #expect(!w.agent.ownerHolds)
    #expect(!w.overlay.model.handoffPending)
    await waitFor { w.ipc.controls.contains { $0.action == "hand_back" } }
    #expect(w.ipc.controls.filter { $0.action == "hand_back" }.count == 1)
    w.agent.sendControl("stop")
}

@Test @MainActor func monitorRearmsAfterHandBack() async throws {
    let w = GlueWorld()
    w.startSession()
    w.state("running")
    let monitor = try #require(w.monitors.last)
    monitor.process(try #require(ownerClick()))
    #expect(w.agent.ownerHolds)
    w.state("taken_over")
    w.overlay.model.onControl?("hand_back", nil)
    w.finishHandoff()
    #expect(!w.agent.ownerHolds)
    w.state("running")
    let armed = monitor.isArmed
    #expect(armed)
    monitor.process(try #require(ownerClick()))           // the owner grabs it again
    #expect(w.agent.ownerHolds)
    await waitFor { w.takeOvers >= 2 }
    #expect(w.takeOvers == 2)
}

@Test @MainActor func resumeWaitsForQuietExitAndStaleRunningCannotArmMonitor() async throws {
    let w = GlueWorld()
    w.startSession()
    w.agent.sendControl("pause")
    w.state("paused")
    w.overlay.model.onControl?("resume", nil)
    #expect(w.agent.ownerHolds)
    #expect(w.overlay.model.handoffPending)
    w.state("running")  // a queued state cannot release the local owner hold
    #expect(w.glue.monitor?.isArmed == false)
    #expect(w.overlay.model.state == "paused")
    w.finishHandoff()
    #expect(!w.agent.ownerHolds)
    w.state("running")
    #expect(w.glue.monitor?.isArmed == true)
    w.agent.sendControl("stop")
}

@Test @MainActor func ownerClickCancelsPendingHandBack() async throws {
    let w = GlueWorld()
    w.startSession()
    w.agent.sendControl("take_over")
    w.state("taken_over")
    w.overlay.model.onControl?("hand_back", nil)
    w.glue.monitor?.process(try #require(ownerClick()))
    #expect(!w.overlay.model.handoffPending)
    w.finishHandoff()
    #expect(w.agent.ownerHolds)
    await settle(w.agent)
    #expect(!w.ipc.controls.contains { $0.action == "hand_back" })
    w.agent.sendControl("stop")
}

@Test @MainActor func stoppedOrHiddenSessionNeverCompletesPendingHandBack() async throws {
    for end in ["stop", "kill", "disconnect", "hide"] {
        let w = GlueWorld()
        w.startSession()
        w.agent.sendControl("take_over")
        w.state("taken_over")
        w.overlay.model.onControl?("hand_back", nil)
        switch end {
        case "stop": w.agent.sendControl("stop")
        case "kill": w.agent.killSwitch()
        case "disconnect": w.agent.backendDisconnected()
        default: w.overlay.hide()
        }
        w.finishHandoff()
        #expect(!w.overlay.model.handoffPending)
        #expect(w.agent.halted || w.agent.ownerHolds)
        await settle(w.agent)
        #expect(!w.ipc.controls.contains { $0.action == "hand_back" }, "\(end)")
        w.agent.sendControl("stop")
    }
}

@MainActor private func showHandoffGuard(_ w: GlueWorld, id: String = "guard-1") {
    w.state("awaiting_guard")
    w.agent.handle(event("ui", ["kind": "guard", "guard_id": id, "category": "send_submit",
                               "what": "Submit", "why": "Sends data", "buttons": ["once", "task", "deny"],
                               "timeout_s": 60]))
}

@Test @MainActor func approvedGuardWaitsForQuietExitAndSendsExactlyOnce() async throws {
    let w = GlueWorld()
    w.startSession()
    showHandoffGuard(w)
    // This callback follows the model's real-click / authentication checks.
    w.overlay.model.onGuard?("guard-1", true, "task")
    #expect(w.overlay.model.handoffPending)
    #expect(w.glue.monitor?.isArmed == false)
    await waitFor { !w.ipc.confirms.isEmpty }
    #expect(!w.ipc.confirms.contains { $0.requestId == "guard-1" })
    w.finishHandoff()
    await waitFor { w.ipc.confirms.contains { $0.requestId == "guard-1" } }
    w.finishHandoff()  // repeated timer ticks never re-send an approval
    let replies = w.ipc.confirms.filter { $0.requestId == "guard-1" }
    #expect(replies.count == 1)
    #expect(replies.first?.approved == true)
    #expect(replies.first?.scope == "task")
    w.state("running")
    #expect(w.glue.monitor?.isArmed == true)
    w.agent.sendControl("stop")
}

@Test @MainActor func expiredGuardCannotBeApprovedByPendingHandoff() async throws {
    let w = GlueWorld()
    w.startSession()
    showHandoffGuard(w)
    w.overlay.model.onGuard?("guard-1", true, "once")
    w.agent.handle(event("ui", ["kind": "guard_resolved", "guard_id": "guard-1", "decision": "timeout"]))
    w.finishHandoff()
    #expect(!w.overlay.model.handoffPending)
    await settle(w.agent)
    #expect(!w.ipc.confirms.contains { $0.requestId == "guard-1" && $0.approved })
    w.agent.sendControl("stop")
}

@Test @MainActor func takingOverCancelsPendingGuardApproval() async throws {
    let w = GlueWorld()
    w.startSession()
    showHandoffGuard(w)
    w.overlay.model.onGuard?("guard-1", true, "once")
    w.overlay.model.onControl?("take_over", nil)
    w.finishHandoff()
    await waitFor { w.ipc.controls.contains { $0.action == "take_over" } }
    #expect(w.agent.ownerHolds)
    let replies = w.ipc.confirms.filter { $0.requestId == "guard-1" }
    // A hold cancels the guard wait; it is not the owner's sticky Deny decision.
    #expect(replies.isEmpty)
    w.agent.sendControl("stop")
}

@Test @MainActor func pendingHandBackWaitsForInterruptedInjectionToFinish() async throws {
    let w = GlueWorld()
    w.startSession()
    let injection = w.glue.injectionBegan()
    w.agent.sendControl("take_over")
    w.state("taken_over")
    w.overlay.model.onControl?("hand_back", nil)
    w.finishHandoff()
    #expect(w.overlay.model.handoffPending)
    #expect(w.agent.ownerHolds)
    w.glue.injectionEnded(injection)
    w.finishHandoff()
    #expect(!w.overlay.model.handoffPending)
    #expect(!w.agent.ownerHolds)
    w.agent.sendControl("stop")
}

@Test @MainActor func ownerInputCancelsPendingApprovalWithoutDenyingTheAction() async throws {
    let w = GlueWorld()
    w.startSession()
    showHandoffGuard(w)
    w.overlay.model.onGuard?("guard-1", true, "once")
    w.glue.monitor?.process(try #require(ownerClick()))
    #expect(w.agent.ownerHolds)
    #expect(!w.overlay.model.handoffPending)
    w.finishHandoff()
    await waitFor { w.ipc.controls.contains { $0.action == "take_over" } }
    #expect(!w.ipc.confirms.contains { $0.requestId == "guard-1" })
    w.agent.sendControl("stop")
}

@Test @MainActor func monitorDisarmedWhileAwaitingGuard() async throws {
    let w = GlueWorld()
    w.startSession()
    w.state("running")
    w.state("awaiting_guard")
    let monitor = try #require(w.monitors.last)
    let armed = monitor.isArmed
    #expect(!armed)
    monitor.process(try #require(ownerClick()))           // moving to the card is not a take-over
    #expect(!w.agent.ownerHolds)
    try await Task.sleep(nanoseconds: 20_000_000)
    #expect(w.takeOvers == 0)
}

@Test @MainActor func monitorDisarmedWhilePaused() async throws {
    let w = GlueWorld()
    w.startSession()
    w.state("running")
    for s in ["paused", "awaiting_step"] {
        w.state(s)
        let monitor = try #require(w.monitors.last)
        let armed = monitor.isArmed
        #expect(!armed, "\(s)")
        w.state("running")
        let rearmed = monitor.isArmed
        #expect(rearmed, "\(s)")
    }
    // `stopped` ends the session: disarmed and stopped, and a later `running`
    // (a stale event) does not re-arm it.
    w.state("stopped")
    let monitor = try #require(w.monitors.last)
    let armedAfterStop = monitor.isArmed
    #expect(!armedAfterStop)
    #expect(!monitor.isRunning)
    w.state("running")
    let rearmedAfterStop = monitor.isArmed
    #expect(!rearmedAfterStop)
}

// MARK: I1 — the overlay hides after every session end

extension GlueWorld {
    /// A guard card and an open question are on screen.
    func cardAndAsk() {
        agent.handle(event("ui", ["kind": "guard", "guard_id": "g1", "category": "send_submit", "what": "Send it",
                                  "buttons": ["deny", "once"], "timeout_s": 60]))
        agent.handle(event("ui", ["kind": "ask", "ask_id": "q1", "question": "Which one?"]))
    }
    func expectClearedAndHiding(_ label: String) {
        #expect(overlay.model.guardCard == nil, "\(label)")
        #expect(overlay.model.ask == nil, "\(label)")
        #expect(overlay.scheduledHides == [2.5], "\(label)")       // exactly one hide, 2.5 s
    }
}

@Test @MainActor func overlayHidesAfterLocalStop() async throws {
    let w = GlueWorld()
    w.startSession()
    w.cardAndAsk()
    #expect(w.overlay.model.guardCard != nil)
    w.overlay.model.onControl?("stop", nil)                   // the bar's Stop, sent locally
    w.expectClearedAndHiding("stop")
    // The backend's later `stopped` goes to the no-op sink; the overlay is already on its way out.
    w.state("stopped")
    #expect(w.overlay.scheduledHides == [2.5])
}

@Test @MainActor func overlayHidesAfterError() async throws {
    let w = GlueWorld()
    w.startSession()
    w.cardAndAsk()
    w.agent.handle(event("ui", ["kind": "error", "text": "The model failed"]))
    #expect(w.overlay.model.errorText == "The model failed")    // shown before the hide
    w.expectClearedAndHiding("error")
}

@Test @MainActor func overlayHidesAfterDisconnect() async throws {
    let w = GlueWorld()
    w.startSession()
    w.cardAndAsk()
    w.agent.backendDisconnected()
    w.expectClearedAndHiding("disconnect")
    // The kill switch still hides at once.
    let k = GlueWorld()
    k.startSession()
    k.agent.killSwitch()
    #expect(k.overlay.hides == 1)
}

// MARK: 13b-2 fix round 1 — minors

@Test @MainActor func lateRestoreFromCancelledActDoesNotClearNextActSuspension() {
    let w = GlueWorld()
    w.startSession()
    let a = w.glue.injectionBegan()                 // act A (later cancelled, still finishing)
    let b = w.glue.injectionBegan()                 // act B starts
    w.glue.injectionEnded(a)                        // A's late restore
    #expect(w.overlay.interactionSuspended)         // B is still injecting
    w.glue.injectionEnded(b)
    #expect(!w.overlay.interactionSuspended)
    w.glue.injectionEnded(b)                        // a repeated end changes nothing
    #expect(!w.overlay.interactionSuspended)
}

@Test func noTestBackdoorsInAppTarget() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIAgentUI")
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var hits: [String] = []
    for case let url as URL in files where url.pathExtension == "swift" {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        for marker in ["makeForTesting", "ingestReceivedData"] where text.contains(marker) {
            hits.append("\(url.lastPathComponent): \(marker)")
        }
    }
    #expect(hits.isEmpty, "\(hits)")
}

@Test @MainActor func pttKeyMonitorStoppedAfterStop() async throws {
    let w = GlueWorld()
    w.startSession()
    #expect(w.overlay.model.onTalk != nil)
    w.overlay.model.onControl?("stop", nil)
    // `stop()` (not just disarm) ran: the key monitor is torn down and the mic
    // button unbound.
    #expect(w.overlay.model.onTalk == nil)
    let k = GlueWorld()
    k.startSession()
    k.agent.killSwitch()
    #expect(k.overlay.model.onTalk == nil)
    #expect(k.pttSessions.last?.ptt.lastCancelReason == "kill switch")
}

@Test @MainActor func noScreenKeepsSinkUnbound() async throws {
    let w = GlueWorld()
    w.overlay.visible = false                       // `show()` found no screen
    w.startSession()
    #expect(w.agent.uiSink is NoopLiveUISink)       // R73: nothing runs invisibly
    w.agent.handle(w.click("a1"))
    await settle(w.agent)
    #expect((w.ipc.actResults.last?["error"] as? String) == ComputerUseAgent.noViewText)
    #expect(w.scene.nothingExecuted)
}

// MARK: Final-review I4 — an open question keeps the monitor disarmed

@Test @MainActor func askDisarmsMonitorUntilResolved() async throws {
    let w = GlueWorld()
    w.startSession()
    w.state("running")
    let monitor = try #require(w.monitors.last)
    w.agent.handle(event("ui", ["kind": "ask", "ask_id": "q1", "question": "Which file?"]))
    let armedDuringAsk = monitor.isArmed
    #expect(!armedDuringAsk)
    monitor.process(try #require(ownerClick()))          // the owner clicks into the steer field to answer
    #expect(!w.agent.ownerHolds)
    w.state("running")                                   // a running state while the question is open
    let stillDisarmed = monitor.isArmed
    #expect(!stillDisarmed)
    w.agent.handle(event("ui", ["kind": "ask_resolved", "ask_id": "q1", "reason": "answered"]))
    let rearmed = monitor.isArmed
    #expect(rearmed)
    monitor.process(try #require(ownerClick()))
    #expect(w.agent.ownerHolds)
    // Resolved while not running (paused): stays disarmed.
    let p = GlueWorld()
    p.startSession()
    p.state("running")
    p.agent.handle(event("ui", ["kind": "ask", "ask_id": "q2", "question": "?"]))
    p.state("paused")
    p.agent.handle(event("ui", ["kind": "ask_resolved", "ask_id": "q2", "reason": "answered"]))
    let pausedArmed = try #require(p.monitors.last).isArmed
    #expect(!pausedArmed)
}

// MARK: 7 — push-to-talk

@Test @MainActor func pttSessionRecreatedAfterHide() async throws {
    let w = GlueWorld()
    w.startSession()
    #expect(w.pttSessions.count == 1)
    let first = try #require(w.pttSessions.first)
    w.overlay.hide()                                          // hide disarms for good
    #expect(first.isDisarmed)
    #expect(w.pttSessions.count == 2)
    let second = try #require(w.pttSessions.last)
    #expect(!second.isDisarmed)
    #expect(w.overlay.model.onTalk != nil)
    // A new live session: the old one is stopped first, then replaced.
    w.startSession("task-2")
    #expect(second.isDisarmed)
    #expect(w.pttSessions.count == 3)
}

@Test @MainActor func pttFinalBecomesSayStee() async throws {
    let w = GlueWorld()
    w.startSession()
    let cb = try #require(w.pttCallbacks.last)
    cb.onPartial("click the bl")
    #expect(w.overlay.model.heard?.text == "click the bl")
    cb.onFinal("click the blue one")
    await waitFor { !w.ipc.steers.isEmpty }
    #expect(w.ipc.steers.map(\.kind) == ["say"])
    #expect(w.ipc.steers.first?.text == "click the blue one")
    // Suspended while the agent injects, and after the session: nothing is sent.
    w.overlay.interactionSuspended = true
    #expect(cb.isSuspended())
    w.overlay.interactionSuspended = false
    #expect(!cb.isSuspended())
    w.agent.handle(event("ui", ["kind": "done", "summary": "ok"]))
    #expect(cb.isSuspended())
    cb.onFinal("late words")
    try await Task.sleep(nanoseconds: 30_000_000)
    #expect(w.ipc.steers.count == 1)
}

@Test @MainActor func killSwitchDisarmsPtt() async throws {
    let w = GlueWorld()
    w.startSession()
    let session = try #require(w.pttSessions.last)
    #expect(!session.isDisarmed)
    w.agent.killSwitch()
    #expect(session.isDisarmed)
    #expect(session.ptt.lastCancelReason == "kill switch")
}

// MARK: 8 — ask

@Test @MainActor func askRendersAndResolves() async throws {
    let w = GlueWorld()
    w.startSession()
    let focusBefore = w.overlay.model.steerFocusRequests
    w.agent.handle(event("ui", ["kind": "ask", "ask_id": "q1", "question": "Which file should I open?"]))
    #expect(w.overlay.model.ask?.question == "Which file should I open?")
    #expect(w.overlay.model.steerFocusRequests == focusBefore + 1)
    w.overlay.model.onSteer?("type", "report.pdf", nil)
    await waitFor { !w.ipc.steers.isEmpty }
    #expect(w.ipc.steers.first?.askId == "q1")
    // A resolution for another question changes nothing; the right one closes it.
    w.agent.handle(event("ui", ["kind": "ask_resolved", "ask_id": "other", "reason": "answered"]))
    #expect(w.overlay.model.ask != nil)
    w.agent.handle(event("ui", ["kind": "ask_resolved", "ask_id": "q1", "reason": "answered"]))
    #expect(w.overlay.model.ask == nil)
    w.overlay.model.onSteer?("type", "and close it", nil)
    await waitFor { w.ipc.steers.count >= 2 }
    #expect(w.ipc.steers.last?.askId == nil)
}

// MARK: 9 — interaction suspended around every injection

@Test @MainActor func interactionSuspendedAroundAct() async throws {
    let during = Calls()
    var overlayRef: FakeOverlayDriver?
    let w = GlueWorld(executor: { scene in
        var ex = scene.executor()
        ex.sleep = { ms in
            let suspended = await MainActor.run { overlayRef?.interactionSuspended ?? false }
            during.add("during:\(suspended)")
        }
        return ex
    })
    overlayRef = w.overlay
    w.startSession()
    w.agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "w1",
                                 "action": ["type": "wait", "ms": 10]]))
    await settle(w.agent)
    await waitFor { w.overlay.suspendLog.count >= 2 }
    #expect(during.all == ["during:true"])
    #expect(w.overlay.suspendLog == [true, false])
    #expect(!w.overlay.interactionSuspended)
    // A refused act (gated) never toggles it.
    w.agent.sendControl("take_over")
    w.agent.handle(w.click("a2"))
    await settle(w.agent)
    #expect(w.overlay.suspendLog == [true, false])
}

// MARK: 10 — pending cards are denied by the kill switch and by a disconnect

@Test @MainActor func killSwitchWithPendingCardDeniesIt() async throws {
    let w = GlueWorld()
    w.startSession()
    w.agent.handle(event("approval_request", ["approval_id": "shell-1", "kind": "action", "reasons": ["run_shell"],
                                              "action_type": "run_shell", "summary": "ls"]))
    w.agent.killSwitch()
    await waitFor { w.ipc.confirms.contains { $0.requestId == "shell-1" } }
    #expect(w.ipc.confirms.filter { $0.requestId == "shell-1" }.map(\.approved) == [false])
    w.panels.shown.last?.respond(true)                        // the stale card's late click
    try await Task.sleep(nanoseconds: 20_000_000)
    #expect(w.ipc.confirms.filter { $0.requestId == "shell-1" }.map(\.approved) == [false])
}

@Test @MainActor func disconnectWithPendingCardDeniesIt() async throws {
    let w = GlueWorld()
    w.startSession()
    w.agent.handle(event("approval_request", ["approval_id": "shell-2", "kind": "action", "reasons": ["run_shell"],
                                              "action_type": "run_shell", "summary": "ls"]))
    w.agent.backendDisconnected()
    await waitFor { w.ipc.confirms.contains { $0.requestId == "shell-2" } }
    #expect(w.ipc.confirms.filter { $0.requestId == "shell-2" }.map(\.approved) == [false])
    #expect(w.agent.uiSink is NoopLiveUISink)
    #expect(!(try #require(w.monitors.last)).isRunning)
}
#endif
