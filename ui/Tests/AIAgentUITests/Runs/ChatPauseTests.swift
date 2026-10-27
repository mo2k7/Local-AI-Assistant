import Foundation
import Testing
@testable import AIAgentApp

/// Pause after this step for the owner's chat prompt (`prompt.pause` / `prompt.continue`,
/// `steer.pause` events, runs protocol §2.13 / §3.5).
@MainActor
private final class FakePromptPausing: PromptPausing {
    var calls: [(String, String)] = []
    var failure: Error?
    var pauseReply = "requested"

    func pausePrompt(requestId: String) async throws -> String {
        if let failure { throw failure }
        calls.append(("pause", requestId))
        return pauseReply
    }

    func continuePrompt(requestId: String) async throws -> String {
        if let failure { throw failure }
        calls.append(("continue", requestId))
        return "running"
    }
}

private func pauseEvent(_ state: String, _ step: Int?, request: String = "req-1") -> IPCSystemEvent {
    IPCSystemEvent(domain: "steer", action: "pause",
                   payload: ["state": state, "step": step.map { $0 as Any } ?? NSNull()], seq: nil,
                   requestID: request)
}

@MainActor
private func liveRecorder(_ row: UUID) -> TimelineRunRecorder {
    let recorder = TimelineRunRecorder(clock: { Date(timeIntervalSince1970: 1) })
    recorder.observe(TimelineLiveSnapshot(
        streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
        isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
        attachmentCount: 0))
    return recorder
}

@MainActor
@Suite struct ChatPauseTests {
    @Test func pausingAsksTheBackendAndWaitsForTheBoundary() async throws {
        let pause = ChatPause()
        let client = FakePromptPausing()
        try await pause.pause(requestID: "req-1", client: client)
        #expect(client.calls.first?.0 == "pause" && client.calls.first?.1 == "req-1")
        #expect(pause.phase(for: "req-1") == .requested)
        #expect(pause.label(for: "req-1") == "Pauses after this step")
        #expect(pause.phase(for: "req-2") == nil)  // another prompt isn't paused
    }

    /// ⌘⌥P: a running prompt pauses; one that waits, or is about to, goes on.
    @Test func oneShortcutPausesAndGoesOn() async throws {
        let pause = ChatPause()
        let client = FakePromptPausing()
        try await pause.toggle(requestID: "req-1", client: client)  // running → pause
        #expect(pause.phase(for: "req-1") == .requested)
        try await pause.toggle(requestID: "req-1", client: client)  // about to pause → don't
        #expect(pause.phase(for: "req-1") == nil)
        client.pauseReply = "paused"
        try await pause.toggle(requestID: "req-1", client: client)
        try await pause.toggle(requestID: "req-1", client: client)  // paused → continue
        #expect(client.calls.map(\.0) == ["pause", "continue", "pause", "continue"])
        #expect(pause.phase(for: "req-1") == nil)
    }

    @Test func pausedAndContinuedEventsMoveTheStateAndMarkTheTimeline() throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let pause = ChatPause()
        #expect(pause.receive(pauseEvent("requested", nil), recorder: recorder))
        #expect(pause.receive(pauseEvent("paused", 2), recorder: recorder))
        #expect(pause.phase(for: "req-1") == .paused && pause.label(for: "req-1") == "Paused after step 2")
        #expect(pause.receive(pauseEvent("running", 2), recorder: recorder))
        #expect(pause.phase(for: "req-1") == nil)
        let notes = try #require(recorder.ledger.record(for: row)?.pauseNotes)
        #expect(notes.map(\.text) == ["Paused after step 2", "Continued"])
    }

    @Test func continuingSendsContinueAndAFailureLeavesTheStateAlone() async throws {
        let pause = ChatPause()
        let client = FakePromptPausing()
        _ = pause.receive(pauseEvent("paused", 1), recorder: liveRecorder(UUID()))
        try await pause.resume(requestID: "req-1", client: client)
        #expect(client.calls.last?.0 == "continue" && pause.phase(for: "req-1") == nil)
        _ = pause.receive(pauseEvent("paused", 3), recorder: liveRecorder(UUID()))
        client.failure = IPCRequestError.refused(reason: "not_in_flight", message: "That request has already finished")
        await #expect(throws: IPCRequestError.self) { try await pause.resume(requestID: "req-1", client: client) }
        #expect(pause.phase(for: "req-1") == .paused)
    }

    @Test func aPauseBeforeTheFirstStepAndOtherDomains() {
        let pause = ChatPause()
        _ = pause.receive(pauseEvent("paused", 0), recorder: liveRecorder(UUID()))
        #expect(pause.label(for: "req-1") == "Paused before the first step")
        #expect(pause.receive(IPCSystemEvent(domain: "shell", action: "run", payload: [:], seq: nil),
                              recorder: liveRecorder(UUID())) == false)
        pause.promptEnded("req-1")
        #expect(pause.phase(for: "req-1") == nil)
    }

    @Test func aPauseNoteIsAnEventNodeInItsRun() {
        let user = TimelineRowSnapshot(id: UUID(), role: .user, content: "Tidy Downloads",
                                       timestamp: Date(timeIntervalSince1970: 0), isStreaming: false, toolCall: nil)
        let row = UUID()
        var ledger = TimelineRunLedger()
        ledger.observe(TimelineLiveSnapshot(
            streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0), now: Date(timeIntervalSince1970: 1))
        ledger.notePause(TimelinePauseNote(text: "Paused after step 2", at: Date(timeIntervalSince1970: 5), paused: true))
        let assistant = TimelineRowSnapshot(id: row, role: .assistant, content: "",
                                            timestamp: Date(timeIntervalSince1970: 1), isStreaming: true, toolCall: nil)
        let runs = TimelineBuilder.build(rows: [user, assistant], ledger: ledger, live: TimelineLiveContext(), now: Date())
        let event = runs.last?.items.compactMap { item -> (String, IconKey)? in
            if case .event(let text, let icon, _) = item.kind { return (text, icon) } else { return nil }
        }.first
        #expect(event?.0 == "Paused after step 2" && event?.1 == .pause)
    }
}
