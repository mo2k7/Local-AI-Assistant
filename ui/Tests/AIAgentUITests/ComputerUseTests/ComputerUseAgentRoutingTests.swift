#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// T13b-1: ComputerUseAgent glue. Everything is fake: no IPC socket, no screen
// capture, no AX, no events, no windows.

/// Records every message the agent sends to the backend.
@MainActor
final class FakeLiveIPC: LiveComputerIPC {
    private(set) var screenStates: [[String: Any]] = []
    private(set) var actResults: [[String: Any]] = []
    private(set) var controls: [(action: String, mode: String?)] = []
    private(set) var steers: [(kind: String, text: String?, askId: String?)] = []
    private(set) var steerDetails: [(point: CGPoint?, elementId: Int?)] = []
    private(set) var confirms: [(requestId: String, approved: Bool, scope: String?)] = []
    private(set) var stops = 0
    /// The backend never answers the stop RPC (kill switch must not wait for it).
    var stopNeverReturns = false

    /// Called with "screen_state:<op>" / "act_result:<op>" on each send.
    var onSend: ((String) -> Void)?
    func sendScreenState(_ params: sending [String: Any]) async throws {
        onSend?("screen_state:\((params["op_id"] as? String) ?? "")")
        screenStates.append(params)
    }
    func sendActResult(_ params: sending [String: Any]) async throws {
        onSend?("act_result:\((params["op_id"] as? String) ?? "")")
        actResults.append(params)
    }
    var feedback: [(phase: String, id: String, text: String?)] = []
    var feedbackFails = false
    var feedbackFailure: Error?
    var suspendFeedback = false
    var feedbackReply: CheckedContinuation<Void, Never>?
    func sendFeedback(phase: String, id: String, text: String?, askId: String?) async throws {
        feedback.append((phase, id, text))
        if suspendFeedback { await withCheckedContinuation { feedbackReply = $0 } }
        if let feedbackFailure { throw feedbackFailure }
        if feedbackFails { throw NSError(domain: "test", code: 1) }
    }
    func sendControl(action: String, mode: String?) async throws { controls.append((action, mode)) }
    func sendSteer(kind: String, text: String?, askId: String?, point: CGPoint?, elementId: Int?) async throws {
        steers.append((kind, text, askId))
        steerDetails.append((point, elementId))
    }
    func confirmToolExecution(requestId: String, approved: Bool, scope: String?) async throws {
        confirms.append((requestId, approved, scope))
    }
    func sendComputerStop() async throws {
        stops += 1
        if stopNeverReturns { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }
}

@MainActor
final class RecordingUISink: LiveUISink {
    private(set) var events: [(kind: String, payload: [String: Any])] = []
    func apply(kind: String, payload: [String: Any]) { events.append((kind, payload)) }
}

final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [String: Bool] = [:]
    func mark(_ what: String) { lock.lock(); flags[what] = Thread.isMainThread; lock.unlock() }
    func onMain(_ what: String) -> Bool? { lock.lock(); defer { lock.unlock() }; return flags[what] }
}

func blank() -> CGImage {
    let ctx = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

func fakeAgentProvider(log: ThreadLog = ThreadLog()) -> ScreenStateProvider {
    ScreenStateProvider(
        screenshot: { _ in log.mark("screenshot"); return LiveScreenshot(image: blank(), widthPt: 20, heightPt: 20, scale: 1,
                                                                         windows: [incidentalWindow]) },
        targetApp: { TargetApp(pid: 4242, name: "TextEdit", bundleID: "com.apple.TextEdit") },
        enableTree: { _ in false },
        windowList: { _ in
            AXWindowListing(windows: [.init(element: AXUIElementCreateApplication(959_001),
                                            frame: CGRect(x: 0, y: 0, width: 20, height: 20))], complete: true)
        },
        elementMap: { _, _, _ in log.mark("map"); return ElementMap(elements: [], truncated: false, tier: "ax") },
        secureScan: { _ in SecureFieldScan(frames: [], complete: true) },
        display: { DisplayGeometry(widthPt: 20, heightPt: 20, scale: 1) },
        accessibilityTrusted: { true }
    )
}

func event(_ action: String, _ payload: [String: Any]) -> IPCSystemEvent {
    IPCSystemEvent(domain: "computer", action: action, payload: payload, seq: nil)
}

@MainActor
private func makeAgent(ipc: FakeLiveIPC, scene: FakeScene? = nil, log: ThreadLog = ThreadLog(),
                       latch: ShellApprovalLatch = ShellApprovalLatch()) -> (ComputerUseAgent, RecordingUISink) {
    let executor = (scene ?? FakeScene()).executor()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(log: log), executor: executor,
                                 registry: scene?.registry ?? ElementRegistry(), latch: latch, startHalted: false)
    let sink = RecordingUISink()
    agent.uiSink = sink
    return (agent, sink)
}

@MainActor
func settle(_ agent: ComputerUseAgent) async {
    // A condition with a generous deadline: a loaded machine slows it, never fails it. If work
    // is still in flight at the deadline, say so here rather than as an empty result later.
    if !(await eventually(120) { agent.inFlightCount == 0 }) {
        Issue.record("settle: \(agent.inFlightCount) operation(s) still in flight after 120 s")
    }
}

// MARK: - Routing

@Test @MainActor func perceiveWantImageFalseSkipsTheScreenshotButReadsTheScreen() async throws {
    let ipc = FakeLiveIPC()
    let log = ThreadLog()
    let (agent, _) = makeAgent(ipc: ipc, log: log)

    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400, "want_image": false]))
    await settle(agent)
    let imageless = try #require(ipc.screenStates.first)
    #expect(imageless["op_id"] as? String == "p1")
    #expect(imageless["screenshot_png_b64"] as? String == "")
    #expect(imageless["perceive_id"] is Int)        // still a numbered perceive (Ruling 86)
    #expect(log.onMain("map") != nil)               // the AX map still ran
    #expect(log.onMain("screenshot") == nil)        // nothing was captured

    // A missing want_image means true: the message from before this field existed.
    agent.handle(event("perceive", ["op_id": "p2", "max_elements": 400]))
    await settle(agent)
    #expect(log.onMain("screenshot") != nil)
    #expect(ipc.screenStates.count == 2)
}

@Test @MainActor func routerMapsEventsToProtocolMethods() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let (agent, sink) = makeAgent(ipc: ipc, scene: scene)

    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "element_id": scene.id("Save"),
                                                         "expect_role": "AXButton", "expect_label": "Save"]]))
    agent.handle(event("ui", ["kind": "step", "index": 1, "text": "Clicking Save", "status": "acting"]))
    await settle(agent)

    // perceive → computer.screen_state with the same op_id (empty screenshot allowed).
    let state = try #require(ipc.screenStates.first)
    #expect(state["op_id"] as? String == "p1")
    #expect(state["screenshot_png_b64"] is String)
    // act → computer.act_result with the same op_id.
    let act = try #require(ipc.actResults.first)
    #expect(act["op_id"] as? String == "a1")
    #expect(act["ok"] is Bool)
    #expect(scene.ax.calls == ["perform:AXPress"])
    // ui → the sink.
    #expect(sink.events.map(\.kind) == ["step"])

    // Owner controls and steering → computer.control / computer.steer.
    agent.sendControl("pause")
    agent.sendControl("set_mode", mode: "step")
    agent.sendSteer(kind: "say", text: "use the blue one", askId: "ask-1")
    await settle(agent)
    _ = await eventually(60) { !ipc.steers.isEmpty }
    #expect(ipc.controls.map(\.action) == ["pause", "set_mode"])
    let lastMode = ipc.controls.last?.mode ?? ""
    let askId = ipc.steers.first?.askId ?? ""
    let steerText = ipc.steers.first?.text ?? ""
    #expect(lastMode == "step")
    #expect(askId == "ask-1")
    #expect(steerText == "use the blue one")

    // A malformed perceive/act still answers with its op_id (never left hanging).
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a2"]))
    await settle(agent)
    let bad = try #require(ipc.actResults.last)
    #expect(bad["op_id"] as? String == "a2")
    let badOK = (bad["ok"] as? Bool) ?? true
    #expect(!badOK)

    // Old protocol actions are no longer handled.
    agent.handle(event("execute", ["request_id": "r", "action": ["type": "click", "x": 1, "y": 1]]))
    agent.handle(event("capture", ["request_id": "r"]))
    await settle(agent)
    #expect(ipc.actResults.count == 2)
    #expect(ipc.screenStates.count == 1)
}

@Test @MainActor func guardConfirmCarriesScope() async throws {
    let ipc = FakeLiveIPC()
    let (agent, _) = makeAgent(ipc: ipc)
    agent.resolveGuard("g1", decision: "once")
    agent.resolveGuard("g2", decision: "task")
    agent.resolveGuard("g3", decision: "deny")
    agent.resolveGuard("g4", decision: "show_first")      // local only: sends nothing (C9)
    _ = await eventually(60) { ipc.confirms.count >= 3 }
    #expect(ipc.confirms.count == 3)
    #expect(ipc.confirms[0].requestId == "g1")
    #expect(ipc.confirms[0].approved)
    #expect(ipc.confirms[0].scope == "once")
    #expect(ipc.confirms[1].approved)
    #expect(ipc.confirms[1].scope == "task")
    #expect(!ipc.confirms[2].approved)
    #expect(ipc.confirms[2].scope == nil)

    // The wire params: scope present for approvals, omitted for a denial.
    let once = IPCClient.toolConfirmParams(requestId: "g1", approved: true, scope: "once")
    #expect(Set(once.keys) == ["request_id", "approved", "scope"])
    let onceScope = (once["scope"]?.value as? String) ?? ""
    #expect(onceScope == "once")
    let deny = IPCClient.toolConfirmParams(requestId: "g3", approved: false, scope: nil)
    #expect(Set(deny.keys) == ["request_id", "approved"])
    let steer = IPCClient.steerParams(kind: "say", text: "hi", askId: "ask-1", point: nil, elementId: nil)
    #expect(Set(steer.keys) == ["kind", "text", "ask_id"])
    let point = IPCClient.steerParams(kind: "point", text: nil, askId: nil, point: CGPoint(x: 1, y: 2), elementId: 12)
    #expect(Set(point.keys) == ["kind", "point", "element_id"])
    let control = IPCClient.controlParams(action: "set_mode", mode: "auto")
    #expect(Set(control.keys) == ["action", "mode"])
    #expect(Set(IPCClient.controlParams(action: "stop", mode: nil).keys) == ["action"])
}

@Test @MainActor func perceiveAndActRunOffMainActor() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let log = ThreadLog()
    let (agent, _) = makeAgent(ipc: ipc, scene: scene, log: log)
    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "element_id": scene.id("Save")]]))
    await settle(agent)
    let screenshotOnMain = try #require(log.onMain("screenshot"))
    let mapOnMain = try #require(log.onMain("map"))
    #expect(!screenshotOnMain)
    #expect(!mapOnMain)
    #expect(!scene.ax.onMainThread.isEmpty)
    #expect(!scene.ax.onMainThread.contains(true))
}

@Test @MainActor func killSwitchCancelsInFlightActLocally() async throws {
    let ipc = FakeLiveIPC()
    ipc.stopNeverReturns = true
    let scene = FakeScene()
    var executor = scene.executor()
    let waitEnded = ThreadLog()
    executor.sleep = { ms in       // a real, long wait; records whether it was cancelled or ran out
        // Only the act's own wait is recorded, not the executor's short internal pauses.
        let theWait = ms == LiveActionExecutor.maxWaitMs
        if theWait { waitEnded.mark("started") }
        // The act's wait blocks for an hour here, so only a cancel ends it: a stalled main actor
        // (load 172) can delay the kill past a real 10 s wait, but can't fake a cancel.
        let duration: UInt64 = theWait ? 3_600_000_000_000 : UInt64(ms) * 1_000_000
        do { try await Task.sleep(nanoseconds: duration); if theWait { waitEnded.mark("finished") } }
        catch { if theWait { waitEnded.mark("cancelled") }; throw error }
    }
    let latch = ShellApprovalLatch()
    approveThroughOverlay(latch, "echo hi", scope: .once)
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: executor,
                                 registry: scene.registry, latch: latch, startHalted: false)
    agent.uiSink = RecordingUISink()
    // The longest wait an act may ask for (10 s). The checks below ask HOW it ended (cancelled,
    // not run out), so a loaded machine can only slow them (conditions, not fixed sleeps).
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "wait", "ms": LiveActionExecutor.maxWaitMs]]))
    // Accepted is not enough: wait until the act is really inside its wait (an end that came
    // earlier would cancel it before it began, and prove nothing about cancelling a wait).
    #expect(await eventually(60) { waitEnded.onMain("started") != nil })
    #expect(agent.inFlightCount == 1)

    agent.killSwitch()
    // The executor's wait itself was cancelled: it didn't just run out its 10 s.
    #expect(await eventually(60) { waitEnded.onMain("cancelled") != nil },
            "the in-flight act kept running after the kill switch")
    #expect(waitEnded.onMain("finished") == nil)
    #expect(agent.inFlightCount == 0)
    #expect(!latch.consume("echo hi"))
    #expect(await eventually(60) { ipc.stops > 0 })
    #expect(ipc.stops == 1)               // stop sent, but nothing waited for it
    #expect(ipc.actResults.isEmpty)       // a cancelled act sends no result
}

@Test @MainActor func sessionEndClearsShellLatch() async throws {
    let endings: [[String: Any]] = [
        ["kind": "done", "summary": "Finished"],
        ["kind": "error", "text": "Could not read the screen"],
        ["kind": "state", "state": "stopped", "mode": "auto"],
    ]
    for ending in endings {
        let latch = ShellApprovalLatch()
        approveThroughOverlay(latch, "ls", scope: .once)
        approveThroughOverlay(latch, "ls", scope: .once)
        approveThroughOverlay(latch, "pwd", scope: .once)
        let (agent, _) = makeAgent(ipc: FakeLiveIPC(), latch: latch)
        agent.handle(event("ui", ["kind": "state", "state": "running", "mode": "auto"]))
        #expect(latch.consume("ls"), "running must not clear the latch")
        agent.handle(event("ui", ending))
        #expect(!latch.consume("ls"), "\(ending)")
        #expect(!latch.consume("pwd"), "\(ending)")
    }
}

@Test @MainActor func uiEventsReachSinkUntouched() async throws {
    let (agent, sink) = makeAgent(ipc: FakeLiveIPC())
    let payloads: [[String: Any]] = [
        ["kind": "ask", "ask_id": "ask-7", "text": "Which account?", "options": ["Work", "Home"]],
        ["kind": "ask_resolved", "ask_id": "ask-7", "reason": "answered"],
        ["kind": "guard", "guard_id": "g1", "category": "shell", "what": "rm -rf ~/x", "why": "Deletes files",
         "buttons": ["deny", "show_first", "once"], "timeout_s": 60, "frame": [1.0, 2.0, 3.0, 4.0],
         "what_truncated": false, "full_what": "rm -rf ~/x"],
        ["kind": "future_kind", "anything": ["nested": true]],
    ]
    for p in payloads { agent.handle(event("ui", p)) }
    #expect(sink.events.count == payloads.count)
    for (got, sent) in zip(sink.events, payloads) {
        #expect(got.kind == (sent["kind"] as? String))
        #expect(NSDictionary(dictionary: got.payload).isEqual(to: sent))
    }
}

@Test @MainActor func overlayHitTesterReachesTheExecutor() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let (agent, _) = makeAgent(ipc: ipc, scene: scene)
    #expect(agent.overlayHitTester == nil)            // 13b-2 binds LiveOverlayController.shared
    agent.overlayHitTester = FakeOverlay([CGRect(x: 0, y: 0, width: 2000, height: 2000)])
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "x": 600, "y": 600]]))
    await settle(agent)
    let r = try #require(ipc.actResults.first)
    let okFlag = (r["ok"] as? Bool) ?? true
    #expect(!okFlag)
    #expect(scene.nothingExecuted)
}
#endif
