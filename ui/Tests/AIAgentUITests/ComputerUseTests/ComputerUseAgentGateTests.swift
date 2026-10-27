#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// 13b-1 fix round 1 (Rulings 72, 73, 74; K1, K2, J1–J4). Fakes only.

@MainActor
private func gatedAgent(_ ipc: FakeLiveIPC, scene: FakeScene = FakeScene(), startHalted: Bool = false,
                        latch: ShellApprovalLatch = ShellApprovalLatch(),
                        permissions: @escaping @MainActor () -> (accessibility: Bool, screenRecording: Bool) = { (true, true) }
) -> ComputerUseAgent {
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                 registry: scene.registry, latch: latch, startHalted: startHalted,
                                 permissions: permissions,
                                 presentApproval: { _, _ in Issue.record("no approval panel in tests") })
    agent.uiSink = RecordingUISink()
    return agent
}

private func lastError(_ results: [[String: Any]]) -> String { (results.last?["error"] as? String) ?? "" }
private func lastOK(_ results: [[String: Any]]) -> Bool { (results.last?["ok"] as? Bool) ?? false }

// MARK: K1 — halted / ownerHolds gates

@Test @MainActor func actAfterKillIsRefusedNotExecuted() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = gatedAgent(ipc, scene: scene)
    agent.killSwitch()
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "element_id": scene.id("Save")]]))
    await settle(agent)
    #expect(ipc.actResults.count == 1)
    #expect(ipc.actResults.first?["op_id"] as? String == "a1")
    #expect(!lastOK(ipc.actResults))
    #expect(lastError(ipc.actResults) == "Stopped by the owner — nothing was done")
    #expect(scene.nothingExecuted)
}

@Test @MainActor func perceiveAfterStopIsRefused() async throws {
    let ipc = FakeLiveIPC()
    let log = ThreadLog()
    let scene = FakeScene()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(log: log), executor: scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    agent.sendControl("stop")
    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    await settle(agent)
    let reply = try #require(ipc.screenStates.first)
    #expect(Set(reply.keys) == ["op_id", "error"])
    #expect(reply["error"] as? String == "Stopped by the owner")
    #expect(log.onMain("screenshot") == nil)          // the provider never ran
}

@Test @MainActor func backendRunningDoesNotReopenAfterKill() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = gatedAgent(ipc, scene: scene)
    agent.killSwitch()
    agent.handle(event("ui", ["kind": "state", "state": "running", "mode": "auto"]))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "element_id": scene.id("Save")]]))
    await settle(agent)
    #expect(!lastOK(ipc.actResults))
    #expect(scene.nothingExecuted)
}

// newTaskApprovalReopens moved to ComputerUseAgentRuling96Tests
// (`newTaskApprovalReopensOnlyThroughThePanel`): `taskApprovalAnswered` is
// private now, reachable only through the generation-checked panel answer.

@Test @MainActor func takeOverRefusesActsUntilHandBack() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = gatedAgent(ipc, scene: scene)
    for hold in ["take_over", "pause"] {
        agent.sendControl(hold)
        agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "h-\(hold)", "action": ["type": "click", "element_id": scene.id("Save")]]))
        agent.handle(event("perceive", ["op_id": "hp-\(hold)", "max_elements": 400]))
        await settle(agent)
        #expect(!lastOK(ipc.actResults), "\(hold)")
        // Ruling 110: hold refusals carry the `owner_hold:` prefix.
        #expect(lastError(ipc.actResults) == "owner_hold: paused by the owner — nothing was done")
        #expect(ipc.screenStates.last?["error"] as? String == "owner_hold: paused by the owner")
        agent.sendControl(hold == "take_over" ? "hand_back" : "resume")
    }
    #expect(scene.ax.calls.isEmpty)
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "ok", "action": ["type": "click", "element_id": scene.id("Save")]]))
    await settle(agent)
    #expect(lastOK(ipc.actResults))
}

// MARK: K2 — LiveHalt at every injection choke point

@Test @MainActor func killDuringKeyPrecheckPostsNothing() async throws {
    let scene = FakeScene()
    var ex = scene.executor()
    let halt = ex.halt
    ex.ourWindowIsKey = { halt.halt(); return false }          // the kill lands during the pre-check hop
    let r = await ex.perform(act(["type": "key", "combo": "return"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)
}

@Test @MainActor func killDuringClickPrecheckPostsNothing() async throws {
    let scene = FakeScene()
    var ex = scene.executor()
    let halt = ex.halt
    ex.ownsPoint = { _ in halt.halt(); return false }
    let r = await ex.perform(act(["type": "click", "x": 600, "y": 600]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)
    #expect(scene.cursor.warps.isEmpty)
    // AX writes are blocked too, even when called directly.
    let s2 = FakeScene()
    let ex2 = s2.executor()
    ex2.halt.halt()
    let r2 = await ex2.perform(act(["type": "click", "element_id": s2.id("Save")]), registry: s2.registry)
    #expect(!ok(r2))
    #expect(s2.ax.calls.isEmpty)
}

/// A clock that halts `halt` the n-th time it is read (to land a kill at an
/// exact point after the top-of-run check).
final class HaltingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    let atRead: Int
    let halt: LiveHalt
    init(atRead: Int, halt: LiveHalt) { self.atRead = atRead; self.halt = halt }
    func now() -> Date {
        lock.lock(); reads += 1; let n = reads; lock.unlock()
        if n == atRead { halt.halt() }
        return Date()
    }
}

@Test @MainActor func killBeforeSpawnDoesNotConsumeLatchOrSpawn() async throws {
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, "echo hi", scope: .once)
    var ex = scene.executor()
    // Read 1: the expiry check in perform; read 2: the top-of-run `stopped`
    // check (which therefore passes); the halt lands right after it.
    let clock = HaltingClock(atRead: 2, halt: ex.halt)
    ex.now = { clock.now() }
    let r = await ex.perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.system.all.isEmpty)              // never spawned
    #expect(scene.latch.consume("echo hi"))       // and the approval is still there
}

@Test func activateAppAbortsOnHalt() async throws {
    // Halted from the start: nothing is activated.
    let calls = Calls()
    var activated = await LiveActionExecutor.activateApp(4242, isHalted: { true }, frontmost: { 1 },
                                                         activateNow: { calls.add("activate:\($0)"); return true })
    #expect(!activated)
    #expect(calls.all.isEmpty)
    // Halted while waiting for the app to come forward: the loop gives up at once.
    let flag = LockFlag()
    let started = Date()
    activated = await LiveActionExecutor.activateApp(4242, isHalted: { flag.get() }, frontmost: { 1 },
                                                     activateNow: { _ in flag.set(); return true })
    #expect(!activated)
    let elapsed = Date().timeIntervalSince(started)
    let limit = 0.2
    #expect(elapsed < limit)
}

// MARK: J1 / J2 — session end and disconnect

@Test @MainActor func sessionEndCancelsInFlightWork() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    var executor = scene.executor()
    let waitEnded = ThreadLog()
    executor.sleep = { ms in       // records how the wait ended: cancelled, or ran its full time
        // Only the act's own wait is recorded, not the executor's short internal pauses.
        let theWait = ms == LiveActionExecutor.maxWaitMs
        if theWait { waitEnded.mark("started") }
        // The act's wait blocks for an hour here, so only a cancel ends it: a stalled main actor
        // (load 172) can delay the kill past a real 10 s wait, but can't fake a cancel.
        let duration: UInt64 = theWait ? 3_600_000_000_000 : UInt64(ms) * 1_000_000
        do { try await Task.sleep(nanoseconds: duration); if theWait { waitEnded.mark("finished") } }
        catch { if theWait { waitEnded.mark("cancelled") }; throw error }
    }
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: executor,
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    // The longest wait an act may ask for (10 s). The assertions check HOW it ended (cancelled,
    // not run out), so a loaded machine can only slow them, never fool or fail them.
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "wait", "ms": LiveActionExecutor.maxWaitMs]]))
    // Accepted is not enough: wait until the act is really inside its wait (an end that came
    // earlier would cancel it before it began, and prove nothing about cancelling a wait).
    #expect(await eventually(60) { waitEnded.onMain("started") != nil })
    #expect(agent.inFlightCount == 1)
    agent.handle(event("ui", ["kind": "done", "summary": "Finished"]))
    #expect(await eventually(60) { waitEnded.onMain("cancelled") != nil })
    #expect(waitEnded.onMain("finished") == nil)
    #expect(agent.inFlightCount == 0)
    #expect(ipc.actResults.isEmpty)          // late result of the ended session dropped
}

@Test @MainActor func disconnectCancelsInFlightAndClearsLatch() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    var executor = scene.executor()
    let waitEnded = ThreadLog()
    executor.sleep = { ms in       // records how the wait ended: cancelled, or ran its full time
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
    approveThroughOverlay(latch, "ls", scope: .once)
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: executor,
                                 registry: scene.registry, latch: latch, startHalted: false)
    agent.uiSink = RecordingUISink()
    // The longest wait an act may ask for (10 s). The assertions check HOW it ended (cancelled,
    // not run out), so a loaded machine can only slow them, never fool or fail them.
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "wait", "ms": LiveActionExecutor.maxWaitMs]]))
    // Accepted is not enough: wait until the act is really inside its wait (an end that came
    // earlier would cancel it before it began, and prove nothing about cancelling a wait).
    #expect(await eventually(60) { waitEnded.onMain("started") != nil })
    #expect(agent.inFlightCount == 1)
    agent.backendDisconnected()
    #expect(await eventually(60) { waitEnded.onMain("cancelled") != nil })
    #expect(waitEnded.onMain("finished") == nil)
    #expect(!latch.consume("ls"))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a2", "action": ["type": "wait", "ms": 1]]))
    await settle(agent)
    #expect(!lastOK(ipc.actResults))         // halted until a new task is approved
}

// MARK: J3 — no UI, no action

@Test @MainActor func noopSinkRefusesPerceiveAndAct() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: false)
    // uiSink left as the no-op default.
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "click", "element_id": scene.id("Save")]]))
    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    await settle(agent)
    #expect(lastError(ipc.actResults) == "Live view unavailable — nothing was done")
    #expect(ipc.screenStates.first?["error"] as? String == "Live view unavailable — nothing was done")
    #expect(scene.nothingExecuted)
}

// MARK: J4 — permissions before the task is approved

@Test @MainActor func missingPermissionsDenyTaskAndPostNotification() async throws {
    let ipc = FakeLiveIPC()
    var posted: [[String]] = []
    let agent = gatedAgent(ipc, startHalted: true, permissions: { (true, false) })
    // Only this agent's notification (other tests post theirs in parallel).
    let observer = NotificationCenter.default.addObserver(forName: .computerUsePermissionsMissing, object: agent,
                                                          queue: nil) { note in
        let missing = note.userInfo?["missing"] as? [String] ?? []
        MainActor.assumeIsolated { posted.append(missing) }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    agent.handle(event("approval_request", ["approval_id": "task-1", "kind": "task", "reasons": ["computer_use"],
                                            "action_type": "computer_use", "summary": "Do the thing"]))
    _ = await eventually(60) { !ipc.confirms.isEmpty }
    #expect(ipc.confirms.count == 1)
    #expect(ipc.confirms.first?.requestId == "task-1")
    let approved = ipc.confirms.first?.approved ?? true
    #expect(!approved)
    #expect(posted == [["screen_recording"]])    // only the missing grant
}

// MARK: Minor — one act at a time

@Test @MainActor func secondActWhileOneRunsIsBusy() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    var executor = scene.executor()
    executor.sleep = { ms in try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: executor,
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "wait", "ms": 300]]))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a2", "action": ["type": "wait", "ms": 1]]))
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1", "action": ["type": "wait", "ms": 1]]))     // duplicate op id
    await settle(agent)
    _ = await eventually(60) { ipc.actResults.count >= 3 }
    let byOp = Dictionary(grouping: ipc.actResults, by: { ($0["op_id"] as? String) ?? "" })
    #expect(byOp["a2"]?.first?["error"] as? String == "busy — one action at a time")
    let a1 = byOp["a1"] ?? []
    #expect(a1.count == 2)                        // the running one completed, the duplicate was rejected
    #expect(a1.contains { ($0["ok"] as? Bool) == true })
}
// MARK: Ruling 81 — registry epoch

@Test @MainActor func actResolvesNothingAfterRegistrySwapMidAct() async throws {
    // A drag from "Save" to "Name": while the start point is being checked, a
    // perceive's ids are adopted. The destination id must not resolve against
    // the new registry: refused as stale, and nothing is posted.
    let scene = FakeScene()
    var ex = scene.executor()
    let registry = scene.registry
    let other = ElementRegistry()
    _ = AXElementMapBuilder.build(window: scene.tree.add(role: "AXWindow", title: "W2", frame: (100, 100, 600, 400),
                                                         children: [scene.field, scene.button]),
                                  menuBar: nil, registry: other, reader: scene.tree)
    other.perceivedPid = 4242
    let swapped = LockFlag()
    ex.ownsPoint = { _ in
        if !swapped.get() { registry.adopt(other); swapped.set() }
        return false
    }
    let epochBefore = registry.epoch
    // Id 3 was "Open me" when the act started; in the adopted registry id 3 is
    // the "Save" button, which would pass a role/label check on its own.
    #expect(scene.id("Open me") == 3)
    let r = await ex.perform(act(["type": "drag", "element_id": scene.id("Save"), "to_element_id": 3]),
                             registry: registry)
    #expect(swapped.get())
    #expect(registry.epoch != epochBefore)
    #expect(registry.snapshot(3)?.label == "Save")
    #expect(!ok(r))
    #expect(errorText(r).contains("out of date"))
    #expect(scene.poster.events.isEmpty)
    // A fresh act after the swap uses the new epoch normally.
    let r2 = await scene.executor().perform(act(["type": "click", "element_id": 2], perceiveId: registry.epoch),
                                            registry: registry)
    #expect(flag(r2, "found", absent: false))
}

@Test func registryEpochAdvancesOnResetAndAdopt() {
    let r = ElementRegistry()
    let e0 = r.epoch
    r.reset()
    #expect(r.epoch == e0 + 1)
    r.adopt(ElementRegistry())
    #expect(r.epoch == e0 + 2)
}
// MARK: Ruling 84 — act expiry

@Test @MainActor func expiredActIsRefused() async throws {
    // Executor level.
    let scene = FakeScene()
    let past = Date().timeIntervalSince1970 * 1000 - 1
    let r = await scene.executor().perform(["op_id": "x", "action": ["type": "click", "element_id": scene.id("Save")],
                                           "expires_at_ms": past, "perceive_id": 1], registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r) == "expired — nothing was done")
    #expect(scene.nothingExecuted)
    // Agent level: refused before dispatch, still answered.
    let ipc = FakeLiveIPC()
    let s2 = FakeScene()
    let agent = gatedAgent(ipc, scene: s2)
    agent.handle(event("act", ["op_id": "a1", "expires_at_ms": past, "perceive_id": 1,
                               "action": ["type": "click", "element_id": s2.id("Save")]]))
    await settle(agent)
    #expect(lastError(ipc.actResults) == "expired — nothing was done")
    #expect(s2.nothingExecuted)
}

@Test @MainActor func missingExpiryIsRefused() async throws {
    for expiry: Any? in [nil, "soon", true, NSNull()] {
        let scene = FakeScene()
        let r = await scene.executor().perform(clickPayload(scene.id("Save"), expiry: expiry), registry: scene.registry)
        #expect(errorText(r) == "expired — nothing was done", "\(String(describing: expiry))")
        #expect(scene.nothingExecuted)
    }
}

private func clickPayload(_ id: Int, expiry: Any?) -> sending [String: Any] {
    var payload: [String: Any] = ["op_id": "x", "action": ["type": "click", "element_id": id], "perceive_id": 1]
    if let expiry { payload["expires_at_ms"] = expiry }
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
}

@Test @MainActor func actExpiringDuringPrecheckPostsNothing() async throws {
    let scene = FakeScene()
    let clock = TestClock(Date(timeIntervalSince1970: 1_000_000))
    var ex = scene.executor()
    ex.now = { clock.now() }
    ex.ownsPoint = { _ in clock.advance(5); return false }       // the pre-check outlives the expiry
    let expiry = clock.now().timeIntervalSince1970 * 1000 + 2_000
    let r = await ex.perform(["op_id": "x", "action": ["type": "click", "x": 600, "y": 600], "expires_at_ms": expiry,
                              "perceive_id": 1],
                             registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r) == "expired — nothing was done")
    #expect(scene.poster.events.isEmpty)
    #expect(scene.cursor.warps.isEmpty)
}
// MARK: Ruling 86 — perceive_id

@Test @MainActor func actWithStalePerceiveIdIsRefused() async throws {
    let scene = FakeScene()
    // Planned against perceive 1, but the registry has since adopted another.
    scene.registry.adopt(ElementRegistry())
    let r = await scene.executor().perform(act(["type": "click", "element_id": scene.id("Save")], perceiveId: 1),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(errorText(r) == "screen changed since this action was planned — nothing was done")
    #expect(scene.nothingExecuted)
}

@Test @MainActor func actWithMissingPerceiveIdIsRefused() async throws {
    for bad: Any? in [nil, "1", 1.5, true] {
        let scene = FakeScene()
        let r = await scene.executor().perform(rawAct(scene.id("Save"), perceiveId: bad), registry: scene.registry)
        #expect(errorText(r) == "screen changed since this action was planned — nothing was done", "\(String(describing: bad))")
        #expect(scene.nothingExecuted)
    }
}

private func rawAct(_ id: Int, perceiveId: Any?) -> sending [String: Any] {
    var p: [String: Any] = ["op_id": "x", "action": ["type": "click", "element_id": id], "expires_at_ms": farFutureMs]
    if let perceiveId { p["perceive_id"] = perceiveId }
    let data = try! JSONSerialization.data(withJSONObject: p)
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@Test @MainActor func screenStateCarriesPerceiveId() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = gatedAgent(ipc, scene: scene)
    agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
    await settle(agent)
    let state = try #require(ipc.screenStates.first)
    #expect(state["perceive_id"] as? Int == scene.registry.epoch)
    // An act planned against that perceive runs.
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": scene.registry.epoch, "op_id": "a1",
                               "action": ["type": "wait", "ms": 1]]))
    await settle(agent)
    #expect(lastOK(ipc.actResults))
}
#endif
