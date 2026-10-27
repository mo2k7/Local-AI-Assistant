import Foundation
import Testing
#if os(macOS)
import AppKit
#endif
@testable import AIAgentApp

@MainActor
private final class FakePromptSteering: PromptSteering {
    var sent: [(String, String, SteerHow)] = []
    var nextID = "steer-1"
    var failure: Error?

    func steerPrompt(requestId: String, text: String, how: SteerHow) async throws -> String {
        if let failure { throw failure }
        sent.append((requestId, text, how))
        return nextID
    }
}

private struct Refused: LocalizedError {
    var errorDescription: String? { "That request has already finished" }
}

private func status(_ steer: String, _ status: String, _ step: Int?) -> IPCSystemEvent {
    IPCSystemEvent(domain: "steer", action: "status",
                   payload: ["steer_id": steer, "status": status, "step": step.map { $0 as Any } ?? NSNull()],
                   seq: nil)
}

/// A recorder with one live run (the streaming row `row`).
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
@Suite struct ChatCorrectionsTests {
    @Test func aCorrectionJoinsTheLiveRunAndFollowsItsStatus() async throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let store = ChatCorrections()
        let client = FakePromptSteering()
        try await store.send(" Only the last week ", how: .nextStep, requestID: "req-1", client: client,
                             recorder: recorder, now: Date(timeIntervalSince1970: 10))
        #expect(client.sent.first?.0 == "req-1" && client.sent.first?.1 == "Only the last week")
        let sent = try #require(recorder.ledger.record(for: row)?.corrections.first)
        #expect(sent.text == "Only the last week" && sent.status == .sent && sent.steerID == "steer-1")
        #expect(sent.statusLabel == "applies from the next step")
        #expect(store.receive(status("steer-1", "applied", 2), recorder: recorder))
        let applied = try #require(recorder.ledger.record(for: row)?.corrections.first)
        #expect(applied.status == .applied && applied.step == 2 && applied.statusLabel == "Applied at step 2")
    }

    @Test func aStatusBeforeTheReplyIsKept() async throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let store = ChatCorrections()
        _ = store.receive(status("steer-1", "queued", nil), recorder: recorder)
        try await store.send("Then add a title", how: .queue, requestID: "req-1",
                             client: FakePromptSteering(), recorder: recorder)
        #expect(recorder.ledger.record(for: row)?.corrections.first?.status == .queued)
        #expect(recorder.ledger.record(for: row)?.corrections.first?.statusLabel == "Queued for after this answer")
    }

    @Test func aRefusedCorrectionSaysNotSent() async throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let client = FakePromptSteering()
        client.failure = Refused()
        await #expect(throws: Refused.self) {
            try await ChatCorrections().send("x", how: .nextStep, requestID: "req-1",
                                             client: client, recorder: recorder)
        }
        let correction = try #require(recorder.ledger.record(for: row)?.corrections.first)
        #expect(correction.failure == "That request has already finished" && correction.statusLabel == "Not sent")
    }

    @Test func emptyOrTooLongNotesAreNotSentAndOtherDomainsPass() async throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let store = ChatCorrections()
        let client = FakePromptSteering()
        try await store.send("   ", how: .nextStep, requestID: "req-1", client: client, recorder: recorder)
        try await store.send(String(repeating: "x", count: 4001), how: .nextStep, requestID: "req-1",
                             client: client, recorder: recorder)
        #expect(client.sent.isEmpty && recorder.ledger.record(for: row)?.corrections.isEmpty == true)
        #expect(store.receive(IPCSystemEvent(domain: "shell", action: "run", payload: [:], seq: nil),
                              recorder: recorder) == false)
    }

    @Test func aDroppedStatusAfterTheRunEndedStillLands() async throws {
        let row = UUID()
        let recorder = liveRecorder(row)
        let store = ChatCorrections()
        try await store.send("x", how: .queue, requestID: "req-1", client: FakePromptSteering(), recorder: recorder)
        recorder.observe(TimelineLiveSnapshot(
            streamingRowID: nil, status: .idle, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0))
        #expect(recorder.ledger.record(for: row)?.endedAt != nil)
        _ = store.receive(status("steer-1", "dropped", nil), recorder: recorder)
        #expect(recorder.ledger.record(for: row)?.corrections.first?.statusLabel == "Not applied: it had finished")
    }

    @Test func statusLabels() {
        var c = TimelineCorrection(id: "s", text: "t", sentAt: .now, status: nil, step: nil)
        #expect(c.statusLabel == "Sending")
        c.status = .interrupted; #expect(c.statusLabel == "Interrupted the step · applies next")
        c.status = .applied; #expect(c.statusLabel == "Applied")
    }
}

@Suite struct ComposerSteeringTests {
    @Test func returnSteersAtTheNextStepWhileBusy() {
        #expect(ComposerSteering.action(for: .submit, busy: true, canSteer: true, hasDraft: true) == .steer(.nextStep))
        #expect(ComposerSteering.action(for: .submit, busy: false, canSteer: true, hasDraft: true) == .none)
        #expect(ComposerSteering.action(for: .submit, busy: true, canSteer: false, hasDraft: true) == .none)
        #expect(ComposerSteering.action(for: .submit, busy: true, canSteer: true, hasDraft: false) == .none)
    }

    @Test func optionReturnQueues() {
        #expect(ComposerSteering.action(for: .optionSubmit, busy: true, canSteer: true, hasDraft: true) == .steer(.queue))
        #expect(ComposerSteering.action(for: .optionSubmit, busy: false, canSteer: true, hasDraft: true) == .none)
    }

    @Test func commandPeriodInterruptsWithANoteAndStopsWithout() {
        #expect(ComposerSteering.action(for: .commandPeriod, busy: true, canSteer: true, hasDraft: true) == .steer(.interrupt))
        #expect(ComposerSteering.action(for: .commandPeriod, busy: true, canSteer: true, hasDraft: false) == .stop)
        #expect(ComposerSteering.action(for: .commandPeriod, busy: true, canSteer: false, hasDraft: true) == .stop)
        #expect(ComposerSteering.action(for: .commandPeriod, busy: false, canSteer: true, hasDraft: true) == .none)
    }

    @Test func runInBackgroundIsForAnIdleComposerOnly() {
        // While a task runs the field holds a correction; ⌘⌥⏎ must not turn it into a new task.
        #expect(ComposerSteering.canSendToBackground(busy: false, editable: true, hasDraft: true))
        #expect(!ComposerSteering.canSendToBackground(busy: true, editable: true, hasDraft: true))
        #expect(!ComposerSteering.canSendToBackground(busy: false, editable: false, hasDraft: true))
        #expect(!ComposerSteering.canSendToBackground(busy: false, editable: true, hasDraft: false))
    }

    @Test func placeholderAndHintsInviteACorrection() {
        #expect(ComposerText.placeholder(state: .running, mode: .direct, canSteer: true) == "Add a correction…")
        #expect(ComposerText.placeholder(state: .waiting, mode: .direct, canSteer: true) == "Reply, or tell it what to change…")
        #expect(ComposerText.placeholder(state: .running, mode: .direct) == ComposerCopy.correctionsUnavailable)
        let running = ComposerText.hints(state: .running, text: "", isFocused: true, hasLastMessage: false,
                                         menu: nil, isTalking: false, canSteer: true)
        #expect(running.left == "⌘. Stop · ⏎ Sends a correction")
        #expect(running.right == "⌥⏎ After this answer · ⇧⏎ Newline")
        let waiting = ComposerText.hints(state: .waiting, text: "", isFocused: true, hasLastMessage: false,
                                         menu: nil, isTalking: false, canSteer: true)
        #expect(waiting.left == "Approve or deny above, or type what to change")
    }

    @Test func flashesSayWhatHappened() {
        #expect(ComposerText.correctionFlash(.sent, how: .nextStep) == "Correction sent · applies from the next step")
        #expect(ComposerText.correctionFlash(.revising, how: .nextStep) == "Sent · the agent will revise before asking again")
        #expect(ComposerText.correctionFlash(.sent, how: .queue) == "Correction queued · applies after this answer")
        #expect(ComposerText.correctionFlash(.notSent, how: .nextStep) == "Correction not sent. It's back in the field.")
    }

    #if os(macOS)
    @Test func optionReturnIsItsOwnKey() throws {
        func key(_ flags: NSEvent.ModifierFlags) throws -> ComposerKey? {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            return ComposerNSTextView.key(for: event)
        }
        #expect(try key([]) == .submit)
        #expect(try key(.option) == .optionSubmit)
        #expect(try key(.shift) == nil)
        let pauseKey = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{03C0}", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
        #expect(ComposerNSTextView.key(for: pauseKey) == .commandOptionP)  // ⌘⌥P: pause or continue
    }
    #endif
}

@MainActor
@Suite struct TimelineCorrectionTests {
    @Test func aCorrectionIsAYouNodeInItsRunInTimeOrder() {
        let user = TimelineRowSnapshot(id: UUID(), role: .user, content: "Tidy Downloads",
                                       timestamp: Date(timeIntervalSince1970: 0), isStreaming: false, toolCall: nil)
        let row = UUID()
        var ledger = TimelineRunLedger()
        ledger.observe(TimelineLiveSnapshot(
            streamingRowID: row, status: .thinking, toolCall: nil, pendingApprovalID: nil,
            isCancellationInFlight: false, isConnected: true, mode: .direct, deepThink: false,
            attachmentCount: 0), now: Date(timeIntervalSince1970: 1))
        ledger.noteCorrection(TimelineCorrection(id: "you-1", text: "Skip the installers",
                                                 sentAt: Date(timeIntervalSince1970: 5), status: .applied, step: 2))
        let assistant = TimelineRowSnapshot(id: row, role: .assistant, content: "Working on it",
                                            timestamp: Date(timeIntervalSince1970: 1), isStreaming: true, toolCall: nil)
        let runs = TimelineBuilder.build(rows: [user, assistant], ledger: ledger, live: TimelineLiveContext(), now: Date())
        let item = runs.last?.items.first { if case .correction = $0.kind { return true } else { return false } }
        #expect(item?.correctionStatus == "Applied at step 2")
        if case .correction(let text)? = item?.kind { #expect(text == "Skip the installers") } else { Issue.record("no You node") }
    }
}
