#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

/// Session 2 · Resume after a restart (integrator for the owner, 2026-10-27): results offer
/// Resume before Run Again when the task can go on, show the backend's note, and the owner's
/// Quit is saved before the app quits (so those tasks never resume on their own).
@MainActor
@Suite struct InboxResumeTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func theNoteAndResumableDecodeAndOlderPayloadsStillDo() throws {
        let result = try decode(InboxResultWire.self, #"""
            {"outcome": "stopped", "error": "The agent restarted before it finished.",
             "note": "Not resumed on its own: you quit the app.", "resumable": true}
            """#)
        #expect(result.note == "Not resumed on its own: you quit the app.")
        #expect(result.resumable == true)
        let older = try decode(InboxResultWire.self, #"{"outcome": "done", "sentence": "Done."}"#)
        #expect(older.note == nil && older.resumable == nil)
        let running = try decode(InboxRunningWire.self, #"""
            {"run_id": "run-1", "title": "Index photos", "state": "working", "started_ms": 5,
             "cost_usd": 0.02, "note": "Resumed after the agent restarted.",
             "budget": {"max_tokens": null, "max_seconds": null, "max_cost_usd": null}}
            """#)
        #expect(running.note == "Resumed after the agent restarted.")
    }

    @Test func resumeComesBeforeRunAgainOnlyWhenTheTaskCanGoOn() {
        var result = InboxResultWire(outcome: "stopped", state: "stopped", taskID: nil, sentence: nil,
                                     error: "The app quit before it finished.", retryOf: nil,
                                     retriedBy: nil, costUSD: nil)
        #expect(InboxView.resultActions(result) == [.dismiss, .runAgain])
        result.resumable = false
        #expect(InboxView.resultActions(result) == [.dismiss, .runAgain])
        result.resumable = true
        #expect(InboxView.resultActions(result) == [.dismiss, .resume, .runAgain])
        #expect(InboxView.resultActions(nil) == [.dismiss, .runAgain])
    }

    @Test func resumeGoesOnWithTheSameRunAndTheQuitMarkReachesTheBackend() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox.items = [InboxItemWire(
            id: "inbox-result-run-7", kind: "result", runID: "run-7", workspaceID: "general",
            title: "Index photos", createdMs: 1, updatedMs: 1, background: true, question: nil,
            approval: nil, result: InboxResultWire(
                outcome: "stopped", state: "stopped", taskID: nil, sentence: nil,
                error: "The app quit before it finished.", retryOf: nil, retriedBy: nil,
                costUSD: nil, resumable: true))]
        let model = InboxModel(transport: transport, reloadDelay: .zero)
        await model.reload()
        #expect(await model.resume(id: "inbox-result-run-7") == "run-7")
        #expect(transport.calls.contains("inbox.act inbox-result-run-7 resume -"))
        #expect(model.items.isEmpty)
        #expect(await model.markOwnerQuit() == 0)
        #expect(transport.calls.last == "inbox.quit")
        #expect(await InboxModel(transport: nil, reloadDelay: .zero).markOwnerQuit() == 0)
    }

    @Test func quittingWithTasksRunningMarksThemFirstAndOnlyThen() async {
        var marks = 0
        var asked: [String] = []
        let none = await QuitGuard.decideAndMark(running: 0, ask: { asked.append($0); return true },
                                                 mark: { marks += 1 })
        #expect(none && asked.isEmpty && marks == 0)  // nothing running: quits without asking
        let cancelled = await QuitGuard.decideAndMark(running: 2, ask: { _ in false },
                                                      mark: { marks += 1 })
        #expect(!cancelled && marks == 0)
        let quit = await QuitGuard.decideAndMark(running: 2, ask: { asked.append($0); return true },
                                                 mark: { marks += 1 })
        #expect(quit && marks == 1)
        #expect(asked == ["2 background tasks are running — Quit anyway?"])
        #expect(QuitGuard.detail == "They stop when the app quits. Each one shows in the Inbox as "
            + "Stopped, with Resume and Run Again.")
    }

    @Test func aBackendThatNeverAnswersDoesNotHoldTheQuit() async {
        let started = ContinuousClock.now
        let quit = await QuitGuard.decideAndMark(
            running: 1, ask: { _ in true },
            mark: { try? await Task.sleep(for: .seconds(3600)) }, bound: .milliseconds(50))
        #expect(quit)
        #expect(ContinuousClock.now - started < .seconds(30))  // the bound, not the hour
    }

    @Test func aResumableResultRendersInBothThemes() async throws {
        let transport = FakeSkillsInboxTransport()
        let model = InboxModel(transport: transport, reloadDelay: .zero)
        transport.inbox.items = [InboxItemWire(
            id: "inbox-result-run-8", kind: "result", runID: "run-8", workspaceID: "general",
            title: "Compress the videos", createdMs: 1, updatedMs: 1, background: true,
            question: nil, approval: nil, result: InboxResultWire(
                outcome: "stopped", state: "stopped", taskID: nil, sentence: nil,
                error: "The app quit before it finished.", retryOf: nil, retriedBy: nil,
                costUSD: nil, note: "Not resumed on its own: you quit the app.", resumable: true))]
        await model.reload()
        #expect(model.items.first?.result?.resumable == true)
        let shots = WorkspaceRender.allModes(InboxView(model: model).frame(width: 640, height: 420),
                                             name: "inbox-resumable-result")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
