#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// 13b-1 fix round 2 (Q1–Q5, Ruling 89, minors). Fakes only: no panel is ever
// shown (the approval presenter is injected), nothing is opened or activated.

@MainActor
private func agentWithPanel(_ ipc: FakeLiveIPC, scene: FakeScene = FakeScene(),
                            presented: PanelLog) -> ComputerUseAgent {
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: true,
                                 permissions: { (true, true) },
                                 presentApproval: { request, respond in presented.add(request.approvalId, respond) })
    agent.uiSink = RecordingUISink()
    return agent
}

@MainActor final class PanelLog {
    private(set) var shown: [(id: String, respond: @MainActor (Bool) -> Void)] = []
    func add(_ id: String, _ respond: @escaping @MainActor (Bool) -> Void) { shown.append((id, respond)) }
}

private func taskRequest(_ id: String) -> IPCSystemEvent {
    event("approval_request", ["approval_id": id, "kind": "task", "reasons": ["computer_use"],
                               "action_type": "computer_use", "summary": "Do it"])
}

private func actEvent(_ op: String, _ action: [String: Any]) -> IPCSystemEvent {
    var p: [String: Any] = ["expires_at_ms": farFutureMs, "perceive_id": 1, "action": action]
    if !op.isEmpty { p["op_id"] = op }
    return event("act", p)
}

// MARK: Q1 — open_app / navigate check the executor's halt at the last moment

@Test func launchAppAbortsOnHalt() async throws {
    let err = await LiveActionExecutor.launchApp(named: "TextEdit", isHalted: { true })
    #expect(err != nil)
    #expect((err ?? "").contains("Stopped"))
}

@Test @MainActor func navigateHopRefusesAfterHalt() async throws {
    let opened = await LiveActionExecutor.openInWorkspace(URL(string: "https://example.com/")!, isHalted: { true })
    #expect(!opened)
}

@Test @MainActor func nonSharedHaltIsUsedBySpawnAndActivation() async throws {
    // The seams receive the EXECUTOR's halt, not LiveHalt.shared.
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, "echo hi", scope: .once)
    var ex = scene.executor()
    let halt = ex.halt
    let seen = Calls()
    ex.runShell = { _, isHalted in
        seen.add("before:\(isHalted())"); halt.halt(); seen.add("after:\(isHalted())"); return .ok
    }
    _ = await ex.perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
    #expect(seen.all == ["before:false", "after:true"])

    let s2 = FakeScene()
    var ex2 = s2.executor()
    let halt2 = ex2.halt
    let seen2 = Calls()
    ex2.frontmostPid = { 1111 }
    ex2.activate = { _, isHalted in seen2.add("before:\(isHalted())"); halt2.halt(); seen2.add("after:\(isHalted())"); return false }
    _ = await ex2.perform(act(["type": "key", "combo": "return"]), registry: s2.registry)
    #expect(seen2.all == ["before:false", "after:true"])

    // Ruling 96: the open_app and navigate seams get the executor's halt too.
    let s3 = FakeScene()
    var ex3 = s3.executor()
    let halt3 = ex3.halt
    let seen3 = Calls()
    ex3.openApp = { _, isHalted in seen3.add("app-before:\(isHalted())"); halt3.halt(); seen3.add("app-after:\(isHalted())"); return nil }
    _ = await ex3.perform(act(["type": "open_app", "name": "Notes"]), registry: s3.registry)
    let s4 = FakeScene()
    var ex4 = s4.executor()
    let halt4 = ex4.halt
    ex4.openURL = { _, isHalted in seen3.add("url-before:\(isHalted())"); halt4.halt(); seen3.add("url-after:\(isHalted())"); return false }
    _ = await ex4.perform(act(["type": "navigate", "url": "https://example.com/"]), registry: s4.registry)
    #expect(seen3.all == ["app-before:false", "app-after:true", "url-before:false", "url-after:true"])
    // (Not asserting on LiveHalt.shared: other suites halt it in parallel.
    // "after:true" already shows the seam reads the executor's own halt.)
}

// MARK: Q2 — the reopen is synchronous and generation-checked

@Test @MainActor func killAfterApproveClickBeforeTaskStaysHalted() async throws {
    // (a) Kill pressed between the panel showing and the click: the approval
    //     must not reopen.
    var ipc = FakeLiveIPC()
    var panels = PanelLog()
    var scene = FakeScene()
    var agent = agentWithPanel(ipc, scene: scene, presented: panels)
    agent.handle(taskRequest("t1"))
    agent.killSwitch()
    panels.shown.first?.respond(true)
    #expect(agent.halted)
    agent.handle(actEvent("a1", ["type": "click", "element_id": scene.id("Save")]))
    await settle(agent)
    #expect(scene.nothingExecuted)
    for _ in 0..<20 { await Task.yield() }
    // Ruling 96: exactly one answer, and it is a denial (never a late true).
    #expect(ipc.confirms.map(\.approved) == [false])
    #expect(ipc.confirms.map(\.requestId) == ["t1"])

    // (b) Approve, then kill at once (before any Task could run): halted.
    ipc = FakeLiveIPC()
    panels = PanelLog()
    scene = FakeScene()
    agent = agentWithPanel(ipc, scene: scene, presented: panels)
    agent.handle(taskRequest("t2"))
    panels.shown.first?.respond(true)
    #expect(!agent.halted)                    // reopened synchronously by the click
    agent.killSwitch()
    await settle(agent)
    for _ in 0..<20 { await Task.yield() }    // let any deferred work run
    #expect(agent.halted)
    agent.handle(actEvent("a2", ["type": "click", "element_id": scene.id("Save")]))
    await settle(agent)
    #expect(scene.nothingExecuted)
}

// MARK: Q3 — act serialization by identity

@Test @MainActor func actWithoutOpIdDoesNotWedgeSerialization() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = gatedAgentOpen(ipc, scene: scene)
    agent.handle(actEvent("", ["type": "click", "element_id": scene.id("Save")]))
    await settle(agent)
    #expect((ipc.actResults.last?["error"] as? String) == "missing op_id")
    agent.handle(actEvent("a1", ["type": "click", "element_id": scene.id("Save")]))
    await settle(agent)
    let ran = (ipc.actResults.last?["ok"] as? Bool) ?? false
    #expect(ran)
}

@Test @MainActor func perceiveReusingActOpIdDoesNotSpin() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    var ex = scene.executor()
    ex.sleep = { ms in try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: ex, registry: scene.registry,
                                 latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    agent.handle(actEvent("a1", ["type": "wait", "ms": 200]))
    agent.handle(event("perceive", ["op_id": "a1", "max_elements": 400]))
    await settle(agent)
    let perceiveReply = try #require(ipc.screenStates.first)
    #expect((perceiveReply["error"] as? String ?? "").contains("op_id"))
    let actOK = (ipc.actResults.first?["ok"] as? Bool) ?? false
    #expect(actOK)
}

@Test @MainActor func killCancelsActEvenIfInFlightEntryWasOverwritten() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    var ex = scene.executor()
    let ended = ThreadLog()
    ex.sleep = { ms in       // records how the act's own wait ended: cancelled, or ran its full time
        let theWait = ms == LiveActionExecutor.maxWaitMs
        if theWait { ended.mark("started") }
        // The act's wait blocks for an hour here, so only a cancel ends it: a stalled main actor
        // (load 172) can delay the kill past a real 10 s wait, but can't fake a cancel.
        let duration: UInt64 = theWait ? 3_600_000_000_000 : UInt64(ms) * 1_000_000
        do { try await Task.sleep(nanoseconds: duration); if theWait { ended.mark("finished") } }
        catch { if theWait { ended.mark("cancelled") }; throw error }
    }
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: ex, registry: scene.registry,
                                 latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    agent.handle(actEvent("a1", ["type": "wait", "ms": LiveActionExecutor.maxWaitMs]))
    agent.handle(event("perceive", ["op_id": "a1", "max_elements": 400]))   // same id: must not replace the act
    // The act is really inside its wait before the kill (a fixed 30 ms raced it on a busy machine).
    #expect(await eventually(60) { ended.onMain("started") != nil })
    agent.killSwitch()
    #expect(await eventually(60) { ended.onMain("cancelled") != nil },
            "the act kept running after the kill switch")
    #expect(ended.onMain("finished") == nil)            // cancelled, not run out
}

@MainActor
private func gatedAgentOpen(_ ipc: FakeLiveIPC, scene: FakeScene) -> ComputerUseAgent {
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    return agent
}

@Test @MainActor func perceiveDuringActAdoptsAfterActThenSends() async throws {
    let order = OrderLog()
    let ipc = FakeLiveIPC()
    ipc.onSend = { order.add($0) }
    let scene = FakeScene()
    var ex = scene.executor()
    ex.sleep = { ms in try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: ex, registry: scene.registry,
                                 latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    let epochBefore = scene.registry.epoch
    agent.handle(actEvent("a1", ["type": "wait", "ms": 150]))
    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    await settle(agent)
    #expect(order.all == ["act_result:a1", "screen_state:p1"])
    #expect(scene.registry.epoch == epochBefore + 1)
}

// MARK: Q4 — the denial carries the missing grants; one wiring

@Test @MainActor func permissionDenialCarriesMissingGrants() async throws {
    let ipc = FakeLiveIPC()
    var received: [String] = []
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: FakeScene().executor(),
                                 registry: ElementRegistry(), latch: ShellApprovalLatch(), startHalted: true,
                                 permissions: { (false, false) },
                                 presentApproval: { _, _ in Issue.record("panel must not be shown") })
    // Only this agent's notification (other tests post theirs in parallel).
    let observer = NotificationCenter.default.addObserver(forName: .computerUsePermissionsMissing, object: agent,
                                                          queue: nil) { note in
        let missing = note.userInfo?["missing"] as? [String] ?? []
        MainActor.assumeIsolated { received = missing }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    agent.uiSink = RecordingUISink()
    agent.handle(taskRequest("t1"))
    _ = await eventually(60) { !(ipc.confirms.isEmpty) }
    #expect(received == ["accessibility", "screen_recording"])
    let approved = ipc.confirms.first?.approved ?? true
    #expect(!approved)
}

// MARK: Q5 (Ruling 89) — computer events in arrival order

@Test @MainActor func computerEventsAreHandledInArrivalOrder() async throws {
    var handled: [String] = []
    let router = SystemEventRouter(
        computer: { handled.append($0.action) },
        other: { _ in try? await Task.sleep(nanoseconds: 50_000_000) }   // a slow general handler
    )
    router.receive(event("act", ["op_id": "a1"]))
    router.receive(IPCSystemEvent(domain: "session", action: "updated", payload: [:], seq: nil))
    router.receive(event("ui", ["kind": "state", "state": "stopped"]))
    router.receive(event("act", ["op_id": "a2"]))
    // Synchronous: already handled, in arrival order, before any await.
    #expect(handled == ["act", "ui", "act"])
}
#endif
