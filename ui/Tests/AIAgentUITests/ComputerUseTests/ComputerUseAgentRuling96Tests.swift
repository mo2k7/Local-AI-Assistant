#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import AIAgentApp

// 13b-1 follow-ups (Ruling 96). Fakes only: no panel is shown, nothing is
// launched, no socket is opened.

@MainActor
private func panelAgent(_ ipc: FakeLiveIPC, scene: FakeScene, panels: PanelLog) -> ComputerUseAgent {
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                 registry: scene.registry, latch: ShellApprovalLatch(), startHalted: true,
                                 permissions: { (true, true) },
                                 presentApproval: { request, respond in panels.add(request.approvalId, respond) })
    agent.uiSink = RecordingUISink()
    return agent
}

private func approval(_ id: String, kind: String) -> IPCSystemEvent {
    event("approval_request", ["approval_id": id, "kind": kind, "reasons": ["run_shell"],
                               "action_type": kind == "task" ? "computer_use" : "run_shell", "summary": "ls"])
}

private func click(_ op: String, _ scene: FakeScene) -> IPCSystemEvent {
    event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": op,
                  "action": ["type": "click", "element_id": scene.id("Save")]])
}

// MARK: 1 — backend messages keep their order

@Test @MainActor func systemMessagesKeepArrivalOrderThroughDispatcher() async throws {
    let client = IPCClient()
    var got: [String] = []
    client.onSystemEvent = { e in got.append("\(e.domain):\((e.payload["n"] as? Int) ?? -1)") }
    let count = 300
    var lines: [Data] = []
    var expected: [String] = []
    for i in 0..<count {
        let domain = i % 3 == 0 ? "session" : "computer"
        let obj: [String: Any] = ["jsonrpc": "2.0", "id": "sys-\(i)", "type": "system",
                                  "system": ["event": "lifecycle", "domain": domain, "action": "ui",
                                             "payload": ["n": i, "kind": "state"]]]
        var line = try JSONSerialization.data(withJSONObject: obj)
        line.append(0x0A)
        lines.append(line)
        expected.append("\(domain):\(i)")
    }
    // Fed from a background queue in uneven chunks, like the socket's queue.
    let all = lines.reduce(Data(), +)
    let socket = client.socketManager
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            var start = 0, step = 7
            while start < all.count {
                let end = min(all.count, start + step)
                socket.ingest(all.subdata(in: start..<end))
                start = end
                step = step * 3 % 1_009 + 1
            }
            done.resume()
        }
    }
    for _ in 0..<400 where got.count < count { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(got == expected)
}

// MARK: 2 — the reopen is only reachable through the panel

@Test @MainActor func newTaskApprovalReopensOnlyThroughThePanel() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let panels = PanelLog()
    let agent = panelAgent(ipc, scene: scene, panels: panels)
    // A per-action approval does NOT reopen.
    agent.handle(approval("act-1", kind: "action"))
    panels.shown.last?.respond(true)
    #expect(agent.halted)
    // A denied task does not reopen either.
    agent.handle(approval("task-1", kind: "task"))
    panels.shown.last?.respond(false)
    #expect(agent.halted)
    // An approved task does.
    agent.handle(approval("task-2", kind: "task"))
    panels.shown.last?.respond(true)
    #expect(!agent.halted)
    agent.handle(click("a1", scene))
    await settle(agent)
    let ran = (ipc.actResults.last?["ok"] as? Bool) ?? false
    #expect(ran)
}

// MARK: 3 — Stop / session end deny pending approvals

@Test @MainActor func stopDeniesPendingNonTaskApprovals() async throws {
    for ending in ["stop", "done"] {
        let ipc = FakeLiveIPC()
        let scene = FakeScene()
        let panels = PanelLog()
        let agent = panelAgent(ipc, scene: scene, panels: panels)
        agent.handle(approval("task-1", kind: "task"))
        panels.shown.last?.respond(true)                       // session running
        agent.handle(approval("shell-1", kind: "action"))      // a per-action card is up
        if ending == "stop" { agent.sendControl("stop") } else { agent.handle(event("ui", ["kind": "done"])) }
        for _ in 0..<50 where !ipc.confirms.contains(where: { $0.requestId == "shell-1" }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let shellAnswers = ipc.confirms.filter { $0.requestId == "shell-1" }.map(\.approved)
        #expect(shellAnswers == [false], "\(ending)")
        // The stale card's late click sends nothing more (never a true).
        panels.shown.last?.respond(true)
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(nanoseconds: 20_000_000)
        let after = ipc.confirms.filter { $0.requestId == "shell-1" }.map(\.approved)
        #expect(after == [false], "\(ending)")
    }
}

@Test @MainActor func answeredApprovalIsNotDeniedAgainOnStop() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let panels = PanelLog()
    let agent = panelAgent(ipc, scene: scene, panels: panels)
    agent.handle(approval("task-1", kind: "task"))
    panels.shown.last?.respond(true)
    agent.handle(approval("shell-1", kind: "action"))
    panels.shown.last?.respond(true)
    agent.sendControl("stop")
    try await Task.sleep(nanoseconds: 30_000_000)
    #expect(ipc.confirms.filter { $0.requestId == "shell-1" }.map(\.approved) == [true])
}

// MARK: 4 — launchApp checks the halt after resolving

@Test func launchAppChecksHaltAfterResolve() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("LaunchHalt-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    try fm.createDirectory(at: dir.appendingPathComponent("Fakery.app/Contents"), withIntermediateDirectories: true)
    let opened = Calls()
    let reads = Calls()
    // Not halted at the top; halted by the time the app was resolved.
    let err = await LiveActionExecutor.launchApp(
        named: "Fakery", isHalted: { reads.add("r"); return reads.all.count >= 2 },
        directories: [dir], nestedRoots: [], open: { url in opened.add(url.lastPathComponent) })
    #expect((err ?? "").contains("Stopped"), "\(err ?? "nil")")
    #expect(opened.all.isEmpty)
    // Control: never halted, the resolved bundle is what gets opened.
    let ok = await LiveActionExecutor.launchApp(named: "Fakery", isHalted: { false }, directories: [dir],
                                                nestedRoots: [], open: { url in opened.add(url.lastPathComponent) })
    #expect(ok == nil)
    #expect(opened.all == ["Fakery.app"])
}
#endif

#if os(macOS)
// MARK: Final review M1 — a task approval the backend did not accept ends the session

@Test @MainActor func approvalTimeoutRaceEndsSession() async throws {
    for decision in ["timeout", "denied"] {
        let ipc = FakeLiveIPC()
        let scene = FakeScene()
        let panels = PanelLog()
        let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: scene.executor(),
                                     registry: scene.registry, latch: ShellApprovalLatch(), startHalted: true,
                                     permissions: { (true, true) },
                                     presentApproval: { request, respond in panels.add(request.approvalId, respond) })
        agent.uiSink = RecordingUISink()
        agent.handle(event("approval_request", ["approval_id": "t1", "kind": "task", "reasons": ["computer_use"],
                                                "action_type": "computer_use", "summary": "Do it"]))
        panels.shown.last?.respond(true)                 // the owner approved locally…
        #expect(!agent.halted)
        // …but the backend had already timed out / denied it.
        agent.handle(event("approval_resolved", ["approval_id": "t1", "decision": decision]))
        #expect(agent.halted, "\(decision)")
        agent.handle(event("act", ["expires_at_ms": farFutureMs, "perceive_id": 1, "op_id": "a1",
                                   "action": ["type": "click", "element_id": scene.id("Save")]]))
        await settle(agent)
        #expect(scene.nothingExecuted, "\(decision)")
    }
    // An approved resolution, and a per-action denial, leave the session running.
    let ipc = FakeLiveIPC()
    let panels = PanelLog()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(), executor: FakeScene().executor(),
                                 registry: ElementRegistry(), latch: ShellApprovalLatch(), startHalted: true,
                                 permissions: { (true, true) },
                                 presentApproval: { request, respond in panels.add(request.approvalId, respond) })
    agent.uiSink = RecordingUISink()
    agent.handle(event("approval_request", ["approval_id": "t2", "kind": "task", "reasons": ["computer_use"],
                                            "action_type": "computer_use", "summary": "Do it"]))
    panels.shown.last?.respond(true)
    agent.handle(event("approval_resolved", ["approval_id": "t2", "decision": "approved"]))
    agent.handle(event("approval_request", ["approval_id": "s1", "kind": "action", "reasons": ["run_shell"],
                                            "action_type": "run_shell", "summary": "ls"]))
    agent.handle(event("approval_resolved", ["approval_id": "s1", "decision": "denied"]))
    #expect(!agent.halted)
}
#endif
