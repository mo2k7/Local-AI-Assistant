#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 110: an owner hold (take_over / pause) that cancels an in-flight
// perceive or act is an interruption the backend must hear about: it gets an
// `owner_hold:` reply instead of silence. Fakes only.

/// Suspension ends only on cancellation, never because a wall-clock sleep
/// expired while another test occupied the main actor.
private final class CancellationSuspension: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    var entered: Bool { lock.withLock { started } }

    func wait() async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        lock.withLock { started = true }
        await withTaskCancellationHandler {
            for await _ in stream {}
        } onCancel: {
            continuation.finish()
        }
        try Task.checkCancellation()
    }
}

private func slowProvider(_ suspension: CancellationSuspension) -> ScreenStateProvider {
    var p = fakeAgentProvider()
    p.screenshot = { _ in
        try await suspension.wait()
        return LiveScreenshot(image: blank(), widthPt: 20, heightPt: 20, scale: 1, windows: [incidentalWindow])
    }
    return p
}

@MainActor
private func openAgent(_ ipc: FakeLiveIPC, provider: ScreenStateProvider = fakeAgentProvider(),
                       executor: LiveActionExecutor) -> ComputerUseAgent {
    let agent = ComputerUseAgent(ipc: ipc, provider: provider, executor: executor, registry: ElementRegistry(),
                                 latch: ShellApprovalLatch(), startHalted: false)
    agent.uiSink = RecordingUISink()
    return agent
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
}

@Test @MainActor func perceiveCancelledByTakeOverReplies() async throws {
    for hold in ["take_over", "pause"] {
        let ipc = FakeLiveIPC()
        let suspension = CancellationSuspension()
        let agent = openAgent(ipc, provider: slowProvider(suspension), executor: FakeScene().executor())
        defer { agent.backendDisconnected() }
        agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
        await waitUntil { suspension.entered }
        try #require(suspension.entered)
        agent.sendControl(hold)
        await waitUntil { !ipc.screenStates.isEmpty }
        let reply = try #require(ipc.screenStates.first)
        #expect(reply["op_id"] as? String == "p1", "\(hold)")
        #expect(reply["error"] as? String == "owner_hold: paused by the owner", "\(hold)")
        await settle(agent)
        #expect(ipc.screenStates.count == 1, "\(hold)")       // exactly one reply
    }
}

@Test @MainActor func actCancelledByTakeOverReplies() async throws {
    for hold in ["take_over", "pause"] {
        let ipc = FakeLiveIPC()
        let scene = FakeScene()
        var ex = scene.executor()
        let suspension = CancellationSuspension()
        ex.sleep = { _ in try await suspension.wait() }
        let agent = openAgent(ipc, executor: ex)
        defer { agent.backendDisconnected() }
        agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 0, "op_id": "a1",
                                   "action": ["type": "wait", "ms": 5_000]]))
        await waitUntil { suspension.entered }
        try #require(suspension.entered)
        agent.sendControl(hold)
        await waitUntil { !ipc.actResults.isEmpty }
        let reply = try #require(ipc.actResults.first)
        #expect(reply["op_id"] as? String == "a1", "\(hold)")
        let ok = (reply["ok"] as? Bool) ?? true
        #expect(!ok, "\(hold)")
        #expect(reply["error"] as? String == "owner_hold: paused by the owner — the action may not have completed",
                "\(hold)")
        await settle(agent)
        #expect(ipc.actResults.count == 1, "\(hold)")
    }
}

@Test @MainActor func holdDuringPerceiveReplyDoesNotReplyTwice() async throws {
    let ipc = FakeLiveIPC()
    let agent = openAgent(ipc, executor: FakeScene().executor())
    var held = false
    var replyCancelled = false
    ipc.onSend = { kind in
        if kind == "screen_state:committed-perceive", !held {
            held = true
            agent.sendControl("take_over")
            replyCancelled = Task.isCancelled
        }
    }
    agent.handle(event("perceive", ["op_id": "committed-perceive", "max_elements": 400]))
    await settle(agent)
    #expect(held)
    #expect(!replyCancelled)
    #expect(ipc.screenStates.count == 1)
    #expect(ipc.screenStates.first?["error"] == nil)
}

@Test @MainActor func holdDuringActReplyDoesNotReplyTwice() async throws {
    let ipc = FakeLiveIPC()
    let agent = openAgent(ipc, executor: FakeScene().executor())
    var held = false
    var replyCancelled = false
    ipc.onSend = { kind in
        if kind == "act_result:committed-act", !held {
            held = true
            agent.sendControl("pause")
            replyCancelled = Task.isCancelled
        }
    }
    agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 0,
                                "op_id": "committed-act", "action": ["type": "wait", "ms": 1]]))
    await settle(agent)
    #expect(held)
    #expect(!replyCancelled)
    #expect(ipc.actResults.count == 1)
    let reply = try #require(ipc.actResults.first)
    #expect(reply["ok"] as? Bool == true)
}

@Test @MainActor func repeatedHoldsKeepTheCommittedInterruptionReply() async throws {
    let ipc = FakeLiveIPC()
    let suspension = CancellationSuspension()
    let agent = openAgent(ipc, provider: slowProvider(suspension), executor: FakeScene().executor())
    defer { agent.backendDisconnected() }
    var cancellations: [Bool] = []
    ipc.onSend = { _ in cancellations.append(Task.isCancelled) }
    agent.handle(event("perceive", ["op_id": "held-twice", "max_elements": 400]))
    await waitUntil { suspension.entered }
    try #require(suspension.entered)
    agent.sendControl("pause")
    agent.sendControl("take_over")
    await settle(agent)
    #expect(ipc.screenStates.count == 1)
    #expect(cancellations == [false])
    #expect(ipc.screenStates.first?["error"] as? String == ComputerUseAgent.pausedPerceive)
}
#endif
