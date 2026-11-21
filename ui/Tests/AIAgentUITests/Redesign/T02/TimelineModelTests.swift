import Foundation
import Testing
@testable import AIAgentApp

/// The live log is built only from what the app saw (BACKEND.md R7: no step events,
/// no totals, no corrections). These tests pin that down.
@Suite("T02 timeline model")
struct TimelineModelTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let rowID = UUID()
    let userID = UUID()

    func live(_ status: AgentStatus, streaming: Bool = true, tool: ToolCall? = nil, approval: String? = nil,
              cancelling: Bool = false, connected: Bool = true) -> TimelineLiveSnapshot {
        TimelineLiveSnapshot(
            streamingRowID: streaming ? rowID : nil, status: status, toolCall: tool, pendingApprovalID: approval,
            isCancellationInFlight: cancelling, isConnected: connected, mode: .plan, deepThink: true,
            attachmentCount: 2)
    }

    func rows(streaming: Bool, reply: String = "Done.", toolCall: ToolCall? = nil) -> [TimelineRowSnapshot] {
        [TimelineRowSnapshot(id: userID, role: .user, content: "Tidy Downloads", timestamp: t0,
                             isStreaming: false, toolCall: nil),
         TimelineRowSnapshot(id: rowID, role: .assistant, content: reply, timestamp: t0,
                             isStreaming: streaming, toolCall: toolCall)]
    }

    @Test func thoughtSummariesRemainSeparateAndRejectLateUpdates() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        ledger.appendThoughtSummary(rowID: rowID, delta: "Check the assumptions. ")
        ledger.appendThoughtSummary(rowID: rowID, delta: "Compare both options.")
        #expect(ledger.record(for: rowID)?.thoughtSummary == "Check the assumptions. Compare both options.")
        ledger.observe(live(.complete, streaming: false), now: t0.addingTimeInterval(2))
        ledger.appendThoughtSummary(rowID: rowID, delta: "LATE")
        #expect(ledger.record(for: rowID)?.thoughtSummary.contains("LATE") == false)
        let runs = TimelineBuilder.build(rows: rows(streaming: false, reply: "Answer only"),
                                         ledger: ledger, live: TimelineLiveContext(), now: t0)
        guard case .thinking(let thinking) = runs[0].items[0].kind else {
            Issue.record("Expected a separate thinking item"); return
        }
        #expect(thinking.summary == "Check the assumptions. Compare both options.")
        #expect(!thinking.isRunning)
        #expect(runs[0].items.contains { if case .text(let id, _) = $0.kind { return id == rowID }; return false })
    }

    @Test func thoughtSummaryStorageIsBounded() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        ledger.appendThoughtSummary(rowID: rowID, delta: String(repeating: "a", count: 20_000))
        #expect(ledger.record(for: rowID)?.thoughtSummary.count == 16_000)
    }

    @Test func thoughtPresentationFormatsMarkdownWithoutInteractiveLinks() {
        let rendered = TimelineThoughtPresentation.formatted(
            "**Checking launch details.** Read [the checklist](https://example.invalid/checklist)."
        )
        #expect(String(rendered.characters) == "Checking launch details. Read the checklist.")
        #expect(rendered.runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        })
        #expect(rendered.runs.allSatisfy { $0.link == nil })
    }

    @Test func thoughtPresentationEscapesControlsAndBoundsRenderedText() {
        let rendered = TimelineThoughtPresentation.formatted(
            "**Heading**\u{202E}\n" + String(repeating: "\u{2066}", count: 20_000)
        )
        let text = String(rendered.characters)
        #expect(text.hasPrefix("Heading"))
        #expect(!text.contains("**"))
        #expect(!text.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x2066 })
        #expect(text.count <= 16_000)
    }

    @Test func thoughtPresentationPreviewGrowsWithoutMovingItsBeginning() {
        let start = "Checking the chosen launch day. "
        let grown = start + String(repeating: "More detail. ", count: 100)
        let first = TimelineThoughtPresentation.stablePreview(previous: "", incoming: start)
        let second = TimelineThoughtPresentation.stablePreview(previous: first, incoming: grown)
        #expect(first == start)
        #expect(second == String(grown.prefix(600)))
        #expect(TimelineThoughtPresentation.stablePreview(
            previous: second, incoming: String(grown.dropFirst(100)) + " newest detail"
        ) == second)
        #expect(TimelineThoughtPresentation.stablePreview(previous: first, incoming: "Checking") == first)
    }

    @Test func thoughtPresentationPreviewAcceptsCombiningScalarGrowth() {
        #expect(TimelineThoughtPresentation.stablePreview(previous: "e", incoming: "e\u{0301}") == "e\u{0301}")
        let fullPreview = String(repeating: "a", count: 599) + "e"
        #expect(TimelineThoughtPresentation.stablePreview(
            previous: fullPreview, incoming: fullPreview + "\u{0301} more text"
        ) == fullPreview + "\u{0301}")
    }

    @Test func thoughtPresentationEscapesControlsDecodedByMarkdown() {
        let rendered = TimelineThoughtPresentation.formatted("**Title** &#x202E; &#x2066;")
        let scalars = String(rendered.characters).unicodeScalars
        #expect(!scalars.contains { $0.value == 0x202E || $0.value == 0x2066 })
        #expect(rendered.runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        })
    }

    @Test func thoughtPresentationExpandedHeightFitsShortTextAndCapsLongText() {
        #expect(TimelineThoughtPresentation.expandedHeight(for: 15) == 15)
        #expect(TimelineThoughtPresentation.expandedHeight(for: 45.2) == 46)
        #expect(TimelineThoughtPresentation.expandedHeight(for: 900) == 180)
        #expect(TimelineThoughtPresentation.expandedHeight(for: 0) == 0)
    }

    @Test func thoughtPresentationUsesOneActivityAnimation() {
        let node = TimelineThinkingNode(isRunning: true, interrupted: false, deep: false,
                                       startedAt: t0, duration: nil, liveDetail: "")
        let look = TimelineNodeLook(.thinking(node))
        #expect(look.halo == nil)
        guard case .icon = look.glyph else {
            Issue.record("The underline must be the only thinking animation"); return
        }
    }

    @Test func continuePromptLabelsPartialAnswerAndDoesNotClaimCompletion() {
        let prompt = TimelineContinuation.prompt(original: "Build a report", partial: "The first finding")
        #expect(prompt.contains("incomplete"))
        #expect(prompt.contains("The first finding"))
        #expect(prompt.contains("Do not repeat completed tool actions"))
    }

    // MARK: Ledger

    @Test func aNewStreamingRowStartsARunWithItsSettings() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        let record = ledger.record(for: rowID)
        #expect(record?.startedAt == t0)
        #expect(record?.mode == .plan)
        #expect(record?.deepThink == true)
        #expect(record?.attachmentCount == 2)
        #expect(ledger.liveRowID == rowID)
    }

    @Test func thinkingIsMeasuredFromWhatTheAppSaw() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        ledger.observe(live(.streaming), now: t0.addingTimeInterval(1.7))
        let record = ledger.record(for: rowID)
        #expect(record?.thinkingStartedAt == t0)
        #expect(record?.thinkingEndedAt == t0.addingTimeInterval(1.7))
    }

    @Test func eachToolCallIsRecordedOnceAndTimedToCompletion() {
        var ledger = TimelineRunLedger()
        var call = ToolCall(name: "shell", arguments: ["action": "run", "command": "ls"], status: .executing)
        ledger.observe(live(.callingTool(toolName: "shell"), tool: call), now: t0)
        call.status = .success
        ledger.observe(live(.callingTool(toolName: "shell"), tool: call), now: t0.addingTimeInterval(2.4))
        ledger.observe(live(.streaming, tool: nil), now: t0.addingTimeInterval(3))
        let tools = ledger.record(for: rowID)?.tools ?? []
        #expect(tools.count == 1)
        #expect(tools.first?.call.status == .success)
        #expect(tools.first?.endedAt == t0.addingTimeInterval(2.4))
    }

    /// A parallel batch arrives as interleaved updates with no per-call id, so the single
    /// current call changes identity on every update. The row's lane list keeps one identity
    /// per call: the timeline shows one step per call, timed from its own start to its own
    /// finish, and no unfinished twin that turns "failed" when the run ends.
    @Test func parallelCallsAreOneStepEachTimedToTheirOwnFinish() {
        func web(_ url: String) -> ToolCall {
            ToolCall(name: "browse_web", arguments: ["url": .string(url)], status: .executing)
        }
        var a = web("https://a.example"), b = web("https://b.example")
        var ledger = TimelineRunLedger()
        func observe(current: ToolCall, at seconds: TimeInterval) {
            var snapshot = live(.callingTool(toolName: "browse_web"), tool: current)
            snapshot.toolCalls = [a, b]
            ledger.observe(snapshot, now: t0.addingTimeInterval(seconds))
        }
        observe(current: web("https://b.example"), at: 0)    // both started in one redraw
        a.status = .success
        observe(current: ToolCall(name: a.name, arguments: a.arguments, status: .success), at: 0.4)
        b.status = .success
        observe(current: ToolCall(name: b.name, arguments: b.arguments, status: .success), at: 0.7)
        ledger.observe(live(.complete, streaming: false), now: t0.addingTimeInterval(1))

        let tools = ledger.record(for: rowID)?.tools ?? []
        #expect(tools.map(\.call.id) == [a.id, b.id])
        #expect(tools.allSatisfy { $0.call.status == .success })
        #expect(tools.map(\.firstSeenAt) == [t0, t0])
        #expect(tools.map(\.endedAt) == [t0.addingTimeInterval(0.4), t0.addingTimeInterval(0.7)])
    }

    @Test func aResultLineIsReadableTextNotMarkdown() {
        let fetched = "**Web Browse**\nSource: [Welcome to Python.org](https://www.python.org/)\nBrowse profile: `flexible`"
        #expect(TimelineFormat.resultLine(fetched, failed: false) == "Source: Welcome to Python.org")
        let blocked = "**Web Browse**\nSource: [https://kotlinlang.org](https://kotlinlang.org)\n"
            + "Browse profile: `flexible`\nPolicy notice: relaxed rules.\nCaution: hidden text was removed"
        #expect(TimelineFormat.resultLine(blocked, failed: true) == "Caution: hidden text was removed")
        #expect(TimelineFormat.resultLine("Permission denied\nwhile opening x", failed: true)
            == "Permission denied while opening x")
        #expect(TimelineFormat.resultLine("plain output\nmore", failed: false) == "plain output")
        #expect(TimelineFormat.resultLine("# Only a heading", failed: false) == "Only a heading")
        #expect(TimelineFormat.resultLine(nil, failed: false) == "")
    }

    @Test func approvalCardsAreNotSteps() {
        var ledger = TimelineRunLedger()
        let card = ToolCall(name: "files", arguments: ["approval_id": "approval-1", "title": "Move"], status: .pending)
        ledger.observe(live(.awaitingApproval(detail: ""), tool: card, approval: "approval-1"), now: t0)
        let record = ledger.record(for: rowID)
        #expect(record?.tools.isEmpty == true)
        #expect(record?.approvalSeenAt == t0)
    }

    @Test func runOutcomes() {
        var finished = TimelineRunLedger()
        finished.observe(live(.streaming), now: t0)
        finished.observe(live(.complete, streaming: false), now: t0.addingTimeInterval(5))
        #expect(finished.record(for: rowID)?.outcome == .finished)
        #expect(finished.record(for: rowID)?.endedAt == t0.addingTimeInterval(5))
        #expect(finished.liveRowID == nil)

        var stopped = TimelineRunLedger()
        stopped.observe(live(.thinking), now: t0)
        stopped.noteStopRequested()
        stopped.observe(live(.idle, streaming: false), now: t0.addingTimeInterval(1))
        #expect(stopped.record(for: rowID)?.outcome == .stoppedByYou)

        var cancelled = TimelineRunLedger()
        cancelled.observe(live(.thinking, cancelling: true), now: t0)
        cancelled.observe(live(.idle, streaming: false), now: t0.addingTimeInterval(1))
        #expect(cancelled.record(for: rowID)?.outcome == .stoppedByYou)

        var lost = TimelineRunLedger()
        lost.observe(live(.streaming), now: t0)
        lost.observe(live(.error(message: "Socket closed"), streaming: false, connected: false), now: t0.addingTimeInterval(1))
        #expect(lost.record(for: rowID)?.outcome == .failed(message: "Socket closed", connectionLost: true))
    }

    // MARK: Builder

    @Test func aRunFromHistoryShowsOnlyWhatWasKept() {
        let runs = TimelineBuilder.build(rows: rows(streaming: false), ledger: TimelineRunLedger(),
                                         live: TimelineLiveContext(), now: t0)
        #expect(runs.count == 1)
        #expect(runs[0].user?.text == "Tidy Downloads")
        // No thinking, no steps, no end node: none of that was seen in this session.
        #expect(runs[0].items.map(\.kind) == [.text(rowID: rowID, isStreaming: false)])
        #expect(runs[0].user?.mode == nil)
    }

    @Test func aLiveRunShowsThinkingStepsReplyAndEnd() {
        var ledger = TimelineRunLedger()
        let call = ToolCall(name: "files", arguments: ["action": "find", "query": "pdf"], status: .success)
        ledger.observe(live(.thinking), now: t0)
        ledger.observe(live(.callingTool(toolName: "files"), tool: call), now: t0.addingTimeInterval(1))
        ledger.observe(live(.complete, streaming: false), now: t0.addingTimeInterval(4))

        let runs = TimelineBuilder.build(rows: rows(streaming: false), ledger: ledger,
                                         live: TimelineLiveContext(), now: t0)
        let kinds = runs[0].items.map(\.kind)
        guard kinds.count == 4 else { Issue.record("expected 4 items, got \(kinds)"); return }
        if case .thinking(let node) = kinds[0] {
            #expect(node.duration == 1)
            #expect(!node.isRunning)
        } else { Issue.record("thinking first") }
        if case .tool(let node) = kinds[1] {
            #expect(node.status == .done)
            #expect(node.presentation.verb == "Searched files")
        } else { Issue.record("tool second") }
        #expect(kinds[2] == .text(rowID: rowID, isStreaming: false))
        #expect(kinds[3] == .endDone(duration: 4))
        #expect(runs[0].user?.mode == .plan)
        #expect(runs[0].user?.deepThink == true)
    }

    @Test func nothingFakeIsEverBuilt() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        let runs = TimelineBuilder.build(rows: rows(streaming: true), ledger: ledger,
                                         live: TimelineLiveContext(status: .thinking), now: t0)
        for item in runs.flatMap(\.items) {
            // STUB(T02) R7: corrections are never sent, so never shown.
            if case .correction = item.kind { Issue.record("a correction node was built from live state") }
        }
        // No "Step x of y": no total exists anywhere in the header.
        let header = TimelineHeaderStatus.derive(
            status: .callingTool(toolName: "shell"), isConnected: true, isCancelling: false,
            hasPendingApproval: false, currentTool: nil, liveRecord: ledger.record(for: rowID), lastRecord: nil)
        #expect(!header.label.contains(" of "))
        #expect(header.fixedTimer == nil)
    }

    @Test func anEmptyReplyIsNotANodeAndTheCardComesLast() {
        var ledger = TimelineRunLedger()
        ledger.observe(live(.thinking), now: t0)
        let quiet = TimelineBuilder.build(rows: rows(streaming: true, reply: ""), ledger: ledger,
                                          live: TimelineLiveContext(status: .thinking), now: t0)
        #expect(quiet[0].items.count == 1)   // thinking only, no empty reply bubble

        let request = ApprovalCardModel.Request(
            approvalId: "approval-3", title: "Run", detail: "", reasons: [], risk: .high,
            offersAlways: false, requiresOwnerAuth: true)
        let waiting = TimelineBuilder.build(rows: rows(streaming: true, reply: "I'd move them."), ledger: ledger,
                                            live: TimelineLiveContext(pendingApproval: request), now: t0)
        #expect(waiting[0].items.last?.id == "approval-approval-3")
    }

    @Test func thePendingApprovalSitsOnTheLastRunOnly() {
        let request = ApprovalCardModel.Request(
            approvalId: "approval-9", title: "Move", detail: "", reasons: [], risk: .medium,
            offersAlways: false, requiresOwnerAuth: true)
        let olderUser = UUID(), olderReply = UUID()
        let all = [TimelineRowSnapshot(id: olderUser, role: .user, content: "a", timestamp: t0, isStreaming: false, toolCall: nil),
                   TimelineRowSnapshot(id: olderReply, role: .assistant, content: "b", timestamp: t0, isStreaming: false, toolCall: nil)]
            + rows(streaming: true)
        let runs = TimelineBuilder.build(rows: all, ledger: TimelineRunLedger(),
                                         live: TimelineLiveContext(pendingApproval: request), now: t0)
        #expect(runs.count == 2)
        let approvals = runs.map { $0.items.filter { if case .approvalPending = $0.kind { return true }; return false }.count }
        #expect(approvals == [0, 1])
    }

    @MainActor @Test func aCancelledResponseNoLongerShowsItsCard() {
        let card = ToolCall(name: "shell", arguments: ["approval_id": "approval-2", "title": "Run"], status: .pending)
        #expect(TimelineLive.pendingApproval(toolCall: card, isCancellationInFlight: false)?.approvalId == "approval-2")
        #expect(TimelineLive.pendingApproval(toolCall: card, isCancellationInFlight: true) == nil)
        // The legacy alert route is not an inline card.
        let alert = ToolCall(name: "apply_ops", arguments: [:], status: .pending)
        #expect(TimelineLive.pendingApproval(toolCall: alert, isCancellationInFlight: false) == nil)
    }

    @Test func stoppedRunsClaimNothingChangedOnlyWhenNoStepFinished() {
        var none = TimelineRunLedger()
        none.observe(live(.thinking), now: t0)
        none.noteStopRequested()
        none.observe(live(.idle, streaming: false), now: t0.addingTimeInterval(1))
        let quiet = TimelineBuilder.build(rows: rows(streaming: false), ledger: none, live: .init(), now: t0)
        #expect(quiet[0].items.last?.kind == .endStopped(nothingChanged: true))

        var some = TimelineRunLedger()
        let call = ToolCall(name: "files", arguments: ["action": "apply"], status: .success)
        some.observe(live(.callingTool(toolName: "files"), tool: call), now: t0)
        some.noteStopRequested()
        some.observe(live(.idle, streaming: false), now: t0.addingTimeInterval(1))
        let busy = TimelineBuilder.build(rows: rows(streaming: false), ledger: some, live: .init(), now: t0)
        #expect(busy[0].items.last?.kind == .endStopped(nothingChanged: false))
    }

    @Test func aStepCutShortReadsStopped() {
        var ledger = TimelineRunLedger()
        let call = ToolCall(name: "shell", arguments: ["action": "run", "command": "sleep 9"], status: .executing)
        ledger.observe(live(.callingTool(toolName: "shell"), tool: call), now: t0)
        ledger.noteStopRequested()
        ledger.observe(live(.idle, streaming: false), now: t0.addingTimeInterval(1))
        let runs = TimelineBuilder.build(rows: rows(streaming: false), ledger: ledger, live: .init(), now: t0)
        guard case .tool(let node)? = runs[0].items.first?.kind else { Issue.record("tool"); return }
        #expect(node.status == .stopped)
    }

    // MARK: Header

    @Test func headerStatus() {
        func derive(_ status: AgentStatus, connected: Bool = true, approval: Bool = false,
                    last: TimelineRunRecord? = nil) -> TimelineHeaderStatus {
            TimelineHeaderStatus.derive(status: status, isConnected: connected, isCancelling: false,
                                        hasPendingApproval: approval, currentTool: nil, liveRecord: nil,
                                        lastRecord: last)
        }
        #expect(derive(.idle).label == "Ready")
        #expect(derive(.idle, connected: false).label == "Disconnected")
        #expect(derive(.thinking).label == "Thinking")
        #expect(derive(.thinking).isActive)
        #expect(derive(.streaming).label == "Writing")
        #expect(derive(.callingTool(toolName: "x"), approval: true).label == "Waiting for you")
        #expect(derive(.awaitingApproval(detail: "")).tone == .waiting)

        var done = TimelineRunRecord(startedAt: t0, mode: .direct, deepThink: false, attachmentCount: 0)
        done.endedAt = t0.addingTimeInterval(13.8)
        done.outcome = .finished
        #expect(derive(.idle, last: done).label == "Done")
        #expect(derive(.idle, last: done).fixedTimer == "13.8s")
        done.outcome = .stoppedByYou
        #expect(derive(.idle, last: done).label == "Stopped by you")
    }

    // MARK: Presentation

    @Test func toolPresentation() {
        let run = ToolStepPresentation.describe(
            ToolCall(name: "shell", arguments: ["action": "run", "command": "du -sh ~/Downloads/*"]))
        #expect(run.verb == "Ran")
        #expect(run.runningVerb == "Running")
        #expect(run.isMonospacedTarget)
        #expect(run.target == "du -sh ~/Downloads/*")

        let unknown = ToolStepPresentation.describe(ToolCall(name: "do_thing", arguments: [:]))
        #expect(unknown.target == "do thing")
    }

    @Test func modelTextCannotSpoofTheTimeline() {
        // A right-to-left override or a newline in an argument is drawn visibly, not obeyed.
        let call = ToolCall(name: "shell", arguments: ["action": "run", "command": "rm -rf x\u{202E}txt.exe\nok"])
        let target = ToolStepPresentation.describe(call).target
        #expect(!target.contains("\u{202E}"))
        #expect(!target.contains("\n"))
        #expect(target.contains("U+202E"))
    }

    @Test func formatting() {
        #expect(TimelineFormat.seconds(1.66) == "1.7s")
        #expect(TimelineFormat.minutes(66) == "1:06")
        #expect(TimelineFormat.display(String(repeating: "a", count: 100), limit: 10).count == 10)
        #expect(TimelineCopy.thoughtFor(1.7, deep: true) == "Thought deeply for 1.7s")
        #expect(TimelineCopy.finishedIn(13.8) == "Finished in 13.8s")
        #expect(TimelineCopy.greeting(hour: 9) == "Good morning")
        #expect(TimelineCopy.greeting(hour: 13) == "Good afternoon")
        #expect(TimelineCopy.greeting(hour: 20) == "Good evening")
        #expect(TimelineContextSummary.shortLabel(paths: []) == "No context")
        #expect(TimelineContextSummary.shortLabel(paths: ["/a/Downloads", "/b/x.pdf", "/c"]) == "Downloads +2")
    }
}

@Suite("Collapsed command activity")
struct TimelineCommandActivityTests {
    func tool(_ call: ToolCall, status: TimelineNodeStatus = .done) -> TimelineItem {
        TimelineItem(id: call.id.uuidString, kind: .tool(TimelineToolNode(
            call: call, presentation: .describe(call), status: status,
            startedAt: nil, duration: nil, liveDetail: "")))
    }

    @Test func adjacentCommandsShareADisclosureWithoutCrossingApprovalOrOwnerBoundaries() {
        let first = tool(ToolCall(name: "shell", arguments: ["action": "run", "command": "pwd"]))
        let second = tool(ToolCall(name: "shell", arguments: ["action": "run_many", "commands": ["one", "two"]]),
                          status: .failed)
        let approval = TimelineItem(id: "approval-1", kind: .approvalPending(
            request: .init(approvalId: "approval-1", title: "Review", detail: "", reasons: [],
                           risk: .high, offersAlways: false, requiresOwnerAuth: true), since: nil))
        let correction = TimelineItem(id: "correction", kind: .correction(text: "Try again"))
        let running = tool(ToolCall(name: "shell", arguments: ["command": "three"]), status: .running)
        let answer = TimelineItem(id: "answer", kind: .text(rowID: UUID(), isStreaming: false))
        let items = [first, second, approval, correction, running, answer]
        let rows = TimelineThreadEntry.grouping(items)
        #expect(rows.map(\.id) == [first.id, approval.id, correction.id, running.id, answer.id])
        guard case .commands(_, let finished) = rows.first, case .commands(_, let active) = rows[3] else {
            Issue.record("Expected separate command groups"); return
        }
        #expect(finished.map(\.number) == [1, 2])
        #expect(finished.flatMap(\.commands) == ["pwd", "one", "two"])
        #expect(TimelineCommandStep.groupTitle(finished) == "3 commands")
        #expect(TimelineCommandStep.groupStatus(finished) == "Failed")
        #expect(active.map(\.number) == [3])
        #expect(TimelineCommandStep.groupStatus(active) == "Running")
        #expect(TimelineThreadEntry.grouping([first]).first?.id == rows.first?.id)
    }

    @Test func fullCommandAndResultSurviveGroupingAndShellLookupsAreNotCountedAsInvocations() {
        let command = String(repeating: "a", count: 300) + "\nsecond\tline"
        let result = String(repeating: "line\n", count: 100) + "last line"
        let run = tool(ToolCall(name: "shell", arguments: ["command": .string(command)], result: result))
        let lookup = tool(ToolCall(name: "shell", arguments: ["action": "logs", "job_id": "bg1"]))
        let files = tool(ToolCall(name: "files", arguments: ["action": "propose"]))
        let request = tool(ToolCall(name: "shell", arguments: ["approval_id": "approval-only"]), status: .waiting)
        let rows = TimelineThreadEntry.grouping([run, lookup, files, request])
        #expect(rows.count == 3)
        guard case .commands(_, let steps) = rows.first else { Issue.record("Expected commands"); return }
        #expect(steps[0].commands == [command])
        #expect(steps[0].node.call.result == result)
        #expect(TimelineCommandStep.groupTitle(steps) == "Terminal activity")
        guard case .item(_, let stepNumber) = rows.last else { Issue.record("Expected visible request"); return }
        #expect(stepNumber == 4)
    }

    @Test func commandDetailsUseOnlyTheArgumentsForTheRequestedShellAction() {
        let batch = tool(ToolCall(name: "shell", arguments: ["action": "run_many",
            "command": "unused", "commands": ["first", "second"]]))
        let lookup = tool(ToolCall(name: "shell", arguments: ["action": "logs", "command": "unused"]))
        let rows = TimelineThreadEntry.grouping([batch, lookup])
        guard case .commands(_, let steps) = rows.first else { Issue.record("Expected commands"); return }
        #expect(steps[0].commandArgument == "commands")
        #expect(steps[0].commands == ["first", "second"])
        #expect(steps[1].commandArgument == nil)
        #expect(steps[1].commands.isEmpty)
    }

    @Test func replayedShellLanesCompleteRecordedStepsAndAddUnseenCallsOnce() {
        let fixtures = TimelineModelTests()
        let first = ToolCall(name: "shell", arguments: ["command": "one"], status: .executing,
                             timestamp: fixtures.t0)
        let second = ToolCall(name: "shell", arguments: ["command": "two"], status: .success,
                              timestamp: fixtures.t0.addingTimeInterval(1))
        var ledger = TimelineRunLedger()
        ledger.observe(fixtures.live(.callingTool(toolName: "shell"), tool: first), now: fixtures.t0)
        ledger.observe(fixtures.live(.idle, streaming: false), now: fixtures.t0.addingTimeInterval(3))
        var completed = first
        completed.status = .success
        completed.result = "Finished before switching back"
        var rows = fixtures.rows(streaming: false, reply: "Done.")
        rows[1].laneCalls = [completed, second]
        let run = TimelineBuilder.build(rows: rows, ledger: ledger, live: .init(), now: fixtures.t0)[0]
        let commands = run.items.compactMap { item -> TimelineToolNode? in
            guard case .tool(let tool) = item.kind else { return nil }; return tool
        }
        #expect(commands.map(\.call.id) == [first.id, second.id])
        #expect(commands.allSatisfy { $0.status == .done })
        #expect(commands.first?.call.result == completed.result)
    }
}
