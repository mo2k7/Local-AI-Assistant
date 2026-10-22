#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Test @MainActor func feedbackFocusHoldsOnceAndAcknowledgementIsCorrelated() throws {
    let model = LiveOverlayModel()
    var phases: [String] = []
    model.onFeedback = { phase, _, _, _ in phases.append(phase) }
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    model.beginFeedbackEditing()
    #expect(phases == ["begin"])
    model.apply(kind: "feedback", payload: ["feedback_id": "old", "status": "accepted"])
    #expect(model.feedbackStatus == "editing")
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "error"])
    #expect(model.feedbackStatus == "error")
    #expect(model.feedbackID == id)
    model.endSession()
    model.apply(kind: "feedback", payload: ["feedback_id": id, "status": "accepted"])
    #expect(model.feedbackID == nil)
}

@Test @MainActor func feedbackAcknowledgementCannotReleasePauseOrStop() async throws {
    let ipc = FakeLiveIPC()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(),
                                 executor: FakeScene().executor(), startHalted: false)
    let sink = RecordingUISink()
    agent.uiSink = sink
    agent.sendFeedback(phase: "begin", id: "first")
    #expect(agent.feedbackHolds)
    agent.sendControl("pause")
    agent.sendFeedback(phase: "submit", id: "first", text: "use another page")
    for _ in 0..<100 where agent.feedbackHolds { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!agent.feedbackHolds)
    #expect(agent.ownerHolds)
    #expect(ipc.feedback.map(\.phase) == ["begin", "submit"])
    agent.sendFeedback(phase: "begin", id: "second")
    agent.sendFeedback(phase: "submit", id: "second", text: "late")
    agent.killSwitch()
    try await Task.sleep(for: .milliseconds(20))
    #expect(agent.halted)
    #expect(!ipc.feedback.contains { $0.id == "second" && $0.phase == "submit" })
}

@Test @MainActor func feedbackTransportErrorKeepsNativeHoldAndReportsRetry() async throws {
    let ipc = FakeLiveIPC()
    ipc.feedbackFails = true
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(),
                                 executor: FakeScene().executor(), startHalted: false)
    let sink = RecordingUISink()
    agent.uiSink = sink
    agent.sendFeedback(phase: "begin", id: "draft")
    for _ in 0..<100 where sink.events.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(agent.feedbackHolds)
    #expect(sink.events.last?.payload["status"] as? String == "error")
    ipc.feedbackFails = false
    agent.sendFeedback(phase: "submit", id: "draft", text: "retry this correction")
    for _ in 0..<100 where agent.feedbackHolds { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!agent.feedbackHolds)
    #expect(ipc.feedback.map(\.phase) == ["begin", "begin", "submit"])
}

@Test @MainActor func feedbackHandoffDoesNotRequireLeavingTheSendButton() async throws {
    let w = GlueWorld()
    w.startSession()
    let model = w.overlay.model
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    model.onFeedback?("submit", id, "Use the official page", nil)
    #expect(model.handoffPending)
    #expect(w.overlay.containsInteractivePoint(w.cursor))
    w.clock += 1
    w.glue.pollHandoff()
    for _ in 0..<100 where w.agent.feedbackHolds { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!model.handoffPending)
    #expect(!w.agent.feedbackHolds)
    #expect(w.ipc.feedback.map(\.phase) == ["begin", "submit"])
}

@Test @MainActor func feedbackHandoffWaitsForInjectionToFinish() async throws {
    let w = GlueWorld()
    w.startSession()
    let model = w.overlay.model
    model.beginFeedbackEditing()
    let id = try #require(model.feedbackID)
    let injection = w.glue.injectionBegan()
    model.onFeedback?("submit", id, "Inspect the changes", nil)
    w.clock += 1
    w.glue.pollHandoff()
    #expect(model.handoffPending)
    w.glue.injectionEnded(injection)
    w.clock += 1
    w.glue.pollHandoff()
    for _ in 0..<100 where w.agent.feedbackHolds { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!w.agent.feedbackHolds)
}

@Test @MainActor func feedbackGateReportsProvenNonDispatch() async throws {
    let ipc = FakeLiveIPC()
    let scene = FakeScene()
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(),
                                 executor: scene.executor(), registry: scene.registry, startHalted: false)
    agent.uiSink = RecordingUISink()
    agent.sendFeedback(phase: "begin", id: "before-action")
    agent.handle(event("act", ["op_id": "queued", "perceive_id": 1, "expires_at_ms": farFutureMs,
                              "action": ["type": "click", "element_id": scene.id("Save")]]))
    await settle(agent)
    let result = try #require(ipc.actResults.last)
    #expect((result["precheck"] as? [String: Any])?["dispatched"] as? Bool == false)
    #expect(scene.ax.calls.isEmpty)
    #expect(agent.feedbackHolds)
}

@Test(arguments: [nil, -32603, -32600] as [Int?])
@MainActor func feedbackOnlyValidationErrorIsDefinitive(code: Int?) async throws {
    let ipc = FakeLiveIPC()
    ipc.feedbackFailure = IPCRequestError.backend(message: "Test rejection", code: code)
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(),
                                 executor: FakeScene().executor(), startHalted: false)
    let sink = RecordingUISink()
    agent.uiSink = sink
    agent.sendFeedback(phase: "begin", id: "ambiguous")
    for _ in 0..<100 where sink.events.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(sink.events.last?.payload["status"] as? String == (code == -32600 ? "rejected" : "error"))
    #expect(agent.feedbackHolds)
}

@Test @MainActor func feedbackLateAcknowledgementCannotReopenStoppedSession() async throws {
    let ipc = FakeLiveIPC()
    ipc.suspendFeedback = true
    let agent = ComputerUseAgent(ipc: ipc, provider: fakeAgentProvider(),
                                 executor: FakeScene().executor(), startHalted: false)
    let sink = RecordingUISink()
    agent.uiSink = sink
    agent.sendFeedback(phase: "begin", id: "late-ack")
    for _ in 0..<100 where ipc.feedbackReply == nil { try await Task.sleep(for: .milliseconds(5)) }
    let reply = try #require(ipc.feedbackReply)
    agent.killSwitch()
    reply.resume()
    ipc.feedbackReply = nil
    try await Task.sleep(for: .milliseconds(20))
    #expect(agent.halted)
    #expect(sink.events.isEmpty)
}
#endif
