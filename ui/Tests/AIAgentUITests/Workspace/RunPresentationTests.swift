import Testing
@testable import AIAgentApp

private func ev(_ seq: Int, _ kind: RunEventKind, _ payload: [String: RunPayloadValue]) -> AgentRunEvent {
    AgentRunEvent(id: "run-a", seq: seq, kind: kind, payload: payload, atMs: seq)
}

private func snap(_ state: RunState, stepIndex: Int = 2, reason: String = "") -> RunSnapshot {
    var s = RunSnapshot(id: "run-a", spec: RunSpec(task: "Fix invoice tests"), state: state, step: "Running pytest",
                        startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
    s.stepIndex = stepIndex
    s.reason = reason
    return s
}

@Suite("Run presentation")
@MainActor
struct RunPresentationTests {
    @Test func timelineBuildsYouNodeFromSteerEvent() {
        let items = RunPresentation.timeline(events: [
            ev(1, .steer, ["steer_id": .string("steer-1"), "text": .string("Prefer refurbished"), "how": .string("next_step")]),
        ], isLive: true)
        #expect(items == [.you(id: "e1", text: "Prefer refurbished", how: "next_step")])
    }

    @Test func nonCommandToolUpdatesStillMergeIntoOneRow() {
        let items = RunPresentation.timeline(events: [
            ev(1, .tool, ["name": .string("files"), "status": .string("executing"), "summary": .string("read")]),
            ev(2, .tool, ["name": .string("files"), "status": .string("success"), "summary": .string("Read 1 file")]),
        ], isLive: true)
        #expect(items == [.tool(id: "e1", name: "files", status: "success", summary: "Read 1 file")])
    }

    @Test func parallelCommandStartsAndResultsKeepTheirIDsAndBeginSeparateGroupsAtApprovals() throws {
        func shell(_ seq: Int, _ status: String, _ summary: String) -> AgentRunEvent {
            ev(seq, .tool, ["name": .string("shell"), "status": .string(status), "summary": .string(summary)])
        }
        let events = [
            shell(1, "executing", "pwd"),
            shell(2, "executing", "ls"),
            ev(3, .approval, ["approval_id": .string("approval-7"), "title": .string("Review")]),
            shell(4, "failed", "Permission denied"),
            shell(5, "success", "Finished"),
            ev(6, .text, ["delta": .string("All done")]),
        ]
        let items = RunPresentation.timeline(events: events, isLive: false)
        let groups = RunTimelineSection.group(items)
        try #require(groups.count == 4)
        #expect(groups.map(\.id) == ["e1", "approval-7", "e4", "e6"])
        guard case .commands(_, let starts) = groups.first,
              case .commands(_, let results) = groups[2] else {
            Issue.record("Expected the pending approval to separate command groups")
            return
        }
        #expect(starts.map(\.id) == ["e1", "e2"])
        #expect(starts.map(\.summary) == ["pwd", "ls"])
        #expect(results.map(\.id) == ["e4", "e5"])
        #expect(results.map(\.label) == ["Failed", "Succeeded"])
        #expect(results.map(\.summary) == ["Permission denied", "Finished"])
        #expect(RunTimelineSection.group(Array(items.prefix(1))).first?.id == groups.first?.id)
    }

    @Test func terminalOnlyHistoryRetainsAResultWithoutInventingACommand() throws {
        let item = RunTimelineItem.tool(id: "e9", name: "shell", status: "success", summary: "Exit 0")
        let update = try #require(RunCommandUpdate(item))
        #expect(update.label == "Succeeded")
        #expect(update.summary == "Exit 0")
        #expect(RunTimelineSection.group([item]) == [.commands(id: "e9", updates: [update])])
    }

    @Test func checkpointRowsCarryRewindID() {
        let items = RunPresentation.timeline(events: [
            ev(4, .checkpoint, ["checkpoint": .string("ckpt-9"), "step": .int(2), "label": .string("After files")]),
        ], isLive: true)
        #expect(items == [.checkpoint(id: "ckpt-9", label: "After files", step: 2)])
    }

    @Test func lastAnswerStreamsOnlyWhileLive() {
        let events = [ev(1, .text, ["delta": .string("Hello")])]
        #expect(RunPresentation.timeline(events: events, isLive: true) == [.answer(id: "e1", text: "Hello", streaming: true)])
        #expect(RunPresentation.timeline(events: events, isLive: false) == [.answer(id: "e1", text: "Hello", streaming: false)])
    }

    @Test func questionsProblemsAndFinish() {
        let items = RunPresentation.timeline(events: [
            ev(1, .question, ["question_id": .string("q-1"), "text": .string("Budget reached"),
                              "choices": .array([.string("Continue"), .string("Stop")])]),
            ev(2, .error, ["message": .string("Couldn't undo one file")]),
            ev(3, .finished, ["outcome": .string("done"), "task_id": .string("t1"), "sentence": .string("Changed 3 files.")]),
        ], isLive: false)
        #expect(items == [.question(id: "q-1", text: "Budget reached", choices: ["Continue", "Stop"]),
                          .problem(id: "e2", message: "Couldn't undo one file"),
                          .finished(id: "e3", outcome: "done", sentence: "Changed 3 files.")])
    }

    @Test func toolNamesInOrder() {
        let names = RunPresentation.toolNames(events: [
            ev(1, .tool, ["name": .string("shell"), "status": .string("executing"), "summary": .string("")]),
            ev(2, .tool, ["name": .string("shell"), "status": .string("success"), "summary": .string("")]),
            ev(3, .tool, ["name": .string("browse_web"), "status": .string("executing"), "summary": .string("")]),
        ])
        #expect(names == ["shell", "browse_web"])
    }

    @Test func stepLabelPerState() {
        #expect(RunPresentation.stepLabel(snap(.working)) == "Step 3")
        #expect(RunPresentation.stepLabel(snap(.queued)) == "Waiting for a free slot")
        #expect(RunPresentation.stepLabel(snap(.needsYou, reason: "Budget reached")) == "Budget reached")
        #expect(RunPresentation.stepLabel(snap(.needsYou)) == "Waiting for you")
        #expect(RunPresentation.stepLabel(snap(.done)) == "Finished")
        #expect(RunPresentation.stepLabel(snap(.failed)) == "Failed")
        #expect(RunPresentation.stepLabel(snap(.stopped)) == "Stopped")  // the backend's reason says who
        #expect(RunPresentation.stepLabel(snap(.stopped, reason: "Stopped by you")) == "Stopped by you")
    }

    @Test func steerChipFromLatestSteer() {
        let update = SteerStatusUpdate(id: "run-a", seq: 3, steerID: "steer-1", status: .applied, step: 5)
        #expect(RunPresentation.steerChip(update)?.text == "Applied at step 5")
        #expect(RunPresentation.steerChip(nil) == nil)
    }

    @Test func targetInfoNamesTaskAndLiveness() {
        #expect(RunPresentation.targetInfo(snap(.working)) ==
                SteerTargetInfo(id: "run-a", task: "Fix invoice tests", isLive: true, stepLabel: "Step 3"))
        #expect(RunPresentation.targetInfo(snap(.done)).isLive == false)
    }
}
