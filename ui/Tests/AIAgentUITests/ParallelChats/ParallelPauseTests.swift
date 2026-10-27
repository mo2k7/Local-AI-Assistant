#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Pause after this step (Session 1's `ChatPause`) with several chats answering at once: one
/// state per prompt, ended only by that prompt's end, notes in the prompt's own chat, and a
/// run whose chat goes off screen stays open in the timeline (Session 6).
@MainActor
private final class ContinuingClient: PromptPausing {
    var continued: [String] = []
    func pausePrompt(requestId: String) async throws -> String { "requested" }
    func continuePrompt(requestId: String) async throws -> String {
        continued.append(requestId)
        return "running"
    }
}

private func paused(_ request: String, step: Int) -> IPCSystemEvent {
    IPCSystemEvent(domain: "steer", action: "pause", payload: ["state": "paused", "step": step],
                   seq: nil, requestID: request)
}

@MainActor
private func snapshot(streaming row: UUID?) -> TimelineLiveSnapshot {
    TimelineLiveSnapshot(streamingRowID: row, status: row == nil ? .idle : .thinking, toolCall: nil,
                         pendingApprovalID: nil, isCancellationInFlight: false, isConnected: true,
                         mode: .direct, deepThink: false, attachmentCount: 0)
}

@MainActor
@Suite("Parallel chats: pause after this step")
struct ParallelPauseTests {
    @Test func twoChatsPausedAtOnceKeepTheirOwnStateAndContinueAlone() async throws {
        let pause = ChatPause()
        let recorder = TimelineRunRecorder()
        pause.receive(paused("req-a", step: 1), recorder: recorder)
        pause.receive(paused("req-b", step: 3), recorder: recorder)
        #expect(pause.label(for: "req-a") == "Paused after step 1")
        #expect(pause.label(for: "req-b") == "Paused after step 3")

        let client = ContinuingClient()
        try await pause.resume(requestID: "req-b", client: client)
        #expect(client.continued == ["req-b"])
        #expect(pause.phase(for: "req-b") == nil)
        #expect(pause.label(for: "req-a") == "Paused after step 1", "continuing B leaves A paused")
        pause.promptEnded("req-b")  // another prompt's end doesn't touch A either
        #expect(pause.phase(for: "req-a") == .paused)
    }

    @Test func theBoundedStoreEvictsOnlyPromptsThatEnded() {
        let pause = ChatPause()
        let recorder = TimelineRunRecorder()
        var live: Set<String> = []
        pause.isInFlight = { live.contains($0) }

        // Three prompts whose end was never heard, then enough live ones to pass the bound.
        for id in ["ended-1", "ended-2", "ended-3"] {
            live.insert(id)
            pause.receive(paused(id, step: 1), recorder: recorder)
        }
        live.subtract(["ended-1", "ended-2", "ended-3"])
        let stillPaused = (1...(ChatPause.capacity + 1)).map { "live-\($0)" }
        for id in stillPaused {
            live.insert(id)
            pause.receive(paused(id, step: 1), recorder: recorder)
        }
        #expect(["ended-1", "ended-2", "ended-3"].allSatisfy { pause.phase(for: $0) == nil })
        #expect(stillPaused.allSatisfy { pause.phase(for: $0) == .paused }, "a live pause is never evicted")

        // A late status of a prompt that already ended is not kept.
        pause.receive(paused("gone", step: 2), recorder: recorder)
        #expect(pause.phase(for: "gone") == nil)
    }

    @Test func aPauseNoteGoesIntoItsOwnChatsRunNeverTheOneOnScreen() throws {
        let recorder = TimelineRunRecorder(clock: { Date(timeIntervalSince1970: 1) })
        let rowA = UUID(), rowB = UUID()
        recorder.observe(snapshot(streaming: rowA))
        recorder.park(rowA)                        // chat A goes off screen, still answering
        recorder.observe(snapshot(streaming: rowB))  // chat B answers on screen
        let pause = ChatPause()
        pause.place = { $0 == "req-a" ? .row(rowA) : .live }
        pause.receive(paused("req-a", step: 2), recorder: recorder)
        pause.receive(paused("req-b", step: 1), recorder: recorder)
        #expect(recorder.ledger.record(for: rowA)?.pauseNotes.map(\.text) == ["Paused after step 2"])
        #expect(recorder.ledger.record(for: rowB)?.pauseNotes.map(\.text) == ["Paused after step 1"])

        pause.place = { _ in .nowhere }  // a prompt with no chat to show it: dropped, not misplaced
        pause.receive(paused("req-c", step: 1), recorder: recorder)
        #expect(recorder.ledger.record(for: rowB)?.pauseNotes.count == 1)
    }

    @Test func aRunWhoseChatGoesOffScreenStaysOpenUntilItsPromptEnds() throws {
        var clock = Date(timeIntervalSince1970: 1)
        let recorder = TimelineRunRecorder(clock: { clock })
        let rowA = UUID(), rowB = UUID()
        recorder.observe(snapshot(streaming: rowA))

        // Off screen: the chat now shown is idle, then answers. A's run is neither ended nor live.
        recorder.park(rowA)
        recorder.observe(snapshot(streaming: nil))
        recorder.observe(snapshot(streaming: rowB))
        #expect(recorder.ledger.record(for: rowA)?.endedAt == nil)
        #expect(recorder.ledger.liveRowID == rowB)

        // Back to A while B answers off screen: A is live again, B stays open.
        recorder.park(rowB)
        recorder.resume(rowA)
        recorder.observe(snapshot(streaming: rowA))
        #expect(recorder.ledger.liveRowID == rowA)
        #expect(recorder.ledger.record(for: rowB)?.endedAt == nil)

        // B fails off screen: it ends then, with that outcome; the live run can't be ended so.
        clock = Date(timeIntervalSince1970: 9)
        recorder.endParked(rowB, outcome: .failed(message: "Quota", connectionLost: false), usage: nil)
        recorder.endParked(rowA, outcome: .finished, usage: nil)
        #expect(recorder.ledger.record(for: rowB)?.outcome == .failed(message: "Quota", connectionLost: false))
        #expect(recorder.ledger.record(for: rowB)?.endedAt == clock)
        #expect(recorder.ledger.record(for: rowA)?.endedAt == nil)
        recorder.resume(rowB)  // an ended run never comes back to life
        #expect(recorder.ledger.liveRowID == rowA)

        // A ends on screen as before.
        recorder.observe(snapshot(streaming: nil))
        #expect(recorder.ledger.record(for: rowA)?.outcome == .finished)
    }
}

#endif
