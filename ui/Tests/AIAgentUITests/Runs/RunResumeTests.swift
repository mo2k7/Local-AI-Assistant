import Foundation
import Testing
@testable import AIAgentApp

private let runID: RunID = "run-0123456789abcdef0123456789abcdef"

@MainActor
private func snapshot(_ state: RunState, lastSeq: Int = 0) -> RunSnapshot {
    RunSnapshot(id: runID, spec: RunSpec(task: "Tidy Downloads"), state: state, step: "Working",
                startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0,
                lastSeq: lastSeq)
}

@MainActor
private final class ResumeFakeRunsClient: RunsClient {
    var calls: [String] = []
    var subscribedFrom: [Int] = []
    var reply: RunState = .queued

    func startRun(_ spec: RunSpec) async throws -> RunSnapshot { calls.append("start"); return snapshot(.queued) }
    func stopRun(_ id: RunID) async throws -> RunSnapshot { calls.append("stop"); return snapshot(.stopped) }
    func listRuns() async throws -> [RunSnapshot] { [] }
    func subscribeRun(_ id: RunID, fromSeq: Int) async throws -> RunSnapshot {
        calls.append("subscribe"); subscribedFrom.append(fromSeq); return snapshot(reply, lastSeq: 7)
    }
    func unsubscribeRun(_ id: RunID) async throws {}
    func steerRun(_ id: RunID, text: String, how: SteerHow) async throws -> String { "steer-1" }
    func pinRule(_ id: RunID, rule: String) async throws -> String { "rule-1" }
    func unpinRule(_ id: RunID, ruleID: String) async throws {}
    func rewindRun(_ id: RunID, checkpoint: String) async throws -> (run: RunSnapshot, undone: Int) {
        calls.append("rewind"); return (snapshot(reply), 1)
    }
    func resumeRun(_ id: RunID) async throws -> RunSnapshot {
        calls.append("resume"); return snapshot(reply, lastSeq: 7)
    }
    func pauseRun(_ id: RunID) async throws -> RunSnapshot { calls.append("pause"); return snapshot(.paused) }
    func continueRun(_ id: RunID) async throws -> RunSnapshot { calls.append("continue"); return snapshot(.working) }
    func setRunBudget(_ id: RunID, _ budget: RunBudget) async throws -> RunSnapshot { snapshot(.working) }
    func answerRun(_ id: RunID, questionID: String, choice: String) async throws {}
    func confirmRunApproval(_ id: String, approved: Bool) async throws {}
}

@MainActor
@Suite struct RunPromptIDTests {
    @Test func aRestartedPromptBelongsToItsRun() {
        #expect(RunStore.runID(forRequest: runID) == runID)
        #expect(RunStore.runID(forRequest: runID + ".2") == runID)
        #expect(RunStore.runID(forRequest: runID + ".123456") == runID)
        for other in ["req-42", runID + ".", runID + ".0", runID + ".x", runID + ".1234567", "run-ABC"] {
            #expect(RunStore.runID(forRequest: other) == nil, "\(other)")
        }
        #expect(RunStore.isRunRequest(runID + ".3"))
    }

    @Test func aRestartedPromptsApprovalCardJoinsItsRun() {
        let store = RunStore()
        store.upsert(snapshot(.working))
        let call = ToolCall(name: "shell", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Run a command"),
            "detail": .string("rm -rf build"), "risk": .string("medium"),
            "reasons": .array([]), "offers_always": .bool(false), "requires_owner_auth": .bool(false),
        ], status: .pending)
        #expect(store.receiveApproval(call, requestID: runID + ".2"))
        #expect(store.entry(runID)?.approvalCards.count == 1)
    }
}

@MainActor
@Suite struct RunResumeTests {
    @Test func pauseAndContinueAskTheBackendAndShowItsReply() async throws {
        let store = RunStore()
        let client = ResumeFakeRunsClient()
        store.client = client
        store.upsert(snapshot(.working))
        try await store.pause(runID)
        #expect(store.entry(runID)?.snapshot.state == .paused)
        try await store.continueRun(runID)
        #expect(client.calls == ["pause", "continue"] && store.entry(runID)?.snapshot.state == .working)
    }

    @Test func aCardOffersPauseThenContinue() {
        #expect(RunCardActions.pauseControl(state: .working, reason: "") == .pause)
        #expect(RunCardActions.pauseControl(state: .needsYou, reason: "Waiting for your approval") == .pause)
        #expect(RunCardActions.pauseControl(state: .working, reason: "Pauses after this step") == .cancelPause)
        #expect(RunCardActions.title(.cancelPause) == "Don't Pause" && RunCardActions.title(.continueRun) == "Continue")
        #expect(RunCardActions.pauseControl(state: .paused, reason: "Paused after step 2") == .continueRun)
        for ended in [RunState.done, .failed, .stopped] {
            #expect(RunCardActions.pauseControl(state: ended, reason: "") == nil)
        }
        #expect(RunCardActions.pauseTitle == "Pause" && RunCardActions.continueTitle == "Continue")
    }

    @Test func onePauseShortcutFollowsTheCard() async throws {
        let store = RunStore()
        let client = ResumeFakeRunsClient()
        store.client = client
        store.upsert(snapshot(.working))
        try await store.togglePause(runID)  // working → pause
        #expect(store.entry(runID)?.snapshot.state == .paused)
        try await store.togglePause(runID)  // paused → continue
        #expect(client.calls == ["pause", "continue"])
        store.upsert(snapshot(.done, lastSeq: 9))
        try await store.togglePause(runID)  // ended: nothing to pause
        #expect(client.calls == ["pause", "continue"])
        #expect(RunCardActions.pauseShortcut == "\u{2318}\u{2325}P")
    }

    @Test func thePausedComposerSaysHowToGoOn() {
        #expect(ComposerText.pausedHint("Paused after step 2") == "Paused after step 2 · \u{2318}\u{2325}P to go on")
        #expect(ComposerText.pausedHint("Pauses after this step") == "Pauses after this step · \u{2318}\u{2325}P keeps it going")
        #expect(ComposerText.pauseButtonTip("Paused after step 2") == "Continue: go on from the next step (\u{2318}\u{2325}P)")
        #expect(ComposerText.pauseButtonTip("Pauses after this step") == "Don't Pause: it goes on after this step (\u{2318}\u{2325}P)")
    }

    @Test func resumeReopensAndFollowsTheRunAgain() async throws {
        let store = RunStore()
        let client = ResumeFakeRunsClient()
        store.client = client
        store.upsert(snapshot(.stopped, lastSeq: 5))
        store.apply(event: AgentRunEvent(id: runID, seq: 5, kind: .status,
                                         payload: ["text": .string("Stopped by you")], atMs: 5))
        try await store.resume(runID)
        #expect(client.calls == ["resume", "subscribe"])
        #expect(client.subscribedFrom == [5])  // the run's seq goes on: no replay from zero
        #expect(store.entry(runID)?.snapshot.state == .queued)
    }

    @Test func rewindingAnEndedRunFollowsItAgain() async throws {
        let store = RunStore()
        let client = ResumeFakeRunsClient()
        store.client = client
        store.upsert(snapshot(.done, lastSeq: 9))
        let undone = try await store.rewind(runID, checkpoint: "ckpt-0001")
        #expect(undone == 1)
        #expect(client.calls == ["rewind", "subscribe"])
    }

    @Test func rewindingALiveRunKeepsItsSubscription() async throws {
        let store = RunStore()
        let client = ResumeFakeRunsClient()
        client.reply = .working
        store.client = client
        store.upsert(snapshot(.working, lastSeq: 3))
        _ = try await store.rewind(runID, checkpoint: "ckpt-0001")
        #expect(client.calls == ["rewind"])
    }
}

@Suite struct RunCardActionsTests {
    @Test func liveRunsSteerAndStopLast() {
        #expect(RunCardActions.leading(state: .working, hasCheckpoints: true) == [.steer, .rewind])
        #expect(RunCardActions.showsStop(state: .working) && RunCardActions.showsStop(state: .needsYou))
        #expect(RunCardActions.showsStop(state: .queued))
    }

    @Test func stoppedAndFailedRunsResume() {
        #expect(RunCardActions.leading(state: .stopped, hasCheckpoints: false) == [.resume])
        #expect(RunCardActions.leading(state: .failed, hasCheckpoints: true) == [.resume, .rewind])
        #expect(RunCardActions.leading(state: .done, hasCheckpoints: true) == [.rewind])
        for ended in [RunState.stopped, .failed, .done] { #expect(RunCardActions.showsStop(state: ended) == false) }
    }

    @Test func stopAsksFirstWithEqualAnswers() {
        #expect(RunCardActions.stopTitle(task: "Tidy Downloads") == "Stop \u{201C}Tidy Downloads\u{201D}?")
        let long = String(repeating: "a", count: 200)  // the task part is at most 60 characters
        #expect(RunCardActions.stopTitle(task: long) ==
                "Stop \u{201C}" + String(repeating: "a", count: 59) + "\u{2026}\u{201D}?")
        #expect(RunCardActions.keepRunning == "Keep Running" && RunCardActions.stopAgent == "Stop Agent")
        #expect(RunCardActions.stopMessage == "It stops now. You can resume it later from where it stopped.")
    }
}
