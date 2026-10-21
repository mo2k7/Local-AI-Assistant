#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 110: an owner hold (take_over / pause) that cancels an in-flight
// perceive or act is an interruption the backend must hear about: it gets an
// `owner_hold:` reply instead of silence. Fakes only.

private func slowProvider() -> ScreenStateProvider {
    var p = fakeAgentProvider()
    p.screenshot = { _ in
        try await Task.sleep(nanoseconds: 5_000_000_000)        // cancelled by the hold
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
        let agent = openAgent(ipc, provider: slowProvider(), executor: FakeScene().executor())
        agent.handle(event("perceive", ["op_id": "p1", "max_elements": 400]))
        try await Task.sleep(nanoseconds: 30_000_000)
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
        ex.sleep = { ms in try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
        let agent = openAgent(ipc, executor: ex)
        agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 0, "op_id": "a1",
                                   "action": ["type": "wait", "ms": 5_000]]))
        try await Task.sleep(nanoseconds: 30_000_000)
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
#endif
