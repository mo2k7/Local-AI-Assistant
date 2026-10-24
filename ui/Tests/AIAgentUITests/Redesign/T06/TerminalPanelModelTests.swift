import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private func makeState() -> ShellState {
    ShellState(stop: { _ in }, maxFinishedRuns: 50, notifyInterval: 0)
}

@MainActor
private func finished(
    _ state: ShellState, _ id: String, session: String = "s1", command: String = "ls", exit: Int32? = 0,
    ms: Int = 1_200, cwd: String = "/tmp", output: String = "", stopped: Bool = false,
    timedOut: Bool = false, refused: String? = nil
) {
    state.runStarted(runId: id, sessionId: session, command: command)
    if !output.isEmpty { state.appendOutput(runId: id, text: output) }
    state.runFinished(runId: id, exitCode: exit, durationMs: ms, cwd: cwd, timedOut: timedOut,
                      stopped: stopped, refused: refused)
}

private let rmRequest = ApprovalCardModel.Request(
    approvalId: "approval-1", title: "Run command", detail: "rm -rf build/", reasons: ["deletes files"],
    risk: .high, offersAlways: false, requiresOwnerAuth: true)

@Suite("T06 terminal panel model") @MainActor
struct TerminalPanelModelTests {

    // MARK: Status

    @Test func runsMapToTheFourResultsAndNeverInventAnExitCode() throws {
        let state = makeState()
        state.runStarted(runId: "run", sessionId: "s1", command: "sleep 9")
        finished(state, "ok", exit: 0)
        finished(state, "fail", exit: 2)
        finished(state, "stop", exit: 130, stopped: true)
        finished(state, "refused", exit: nil, refused: "outside the allowed folders")
        finished(state, "timeout", exit: nil, timedOut: true)
        finished(state, "unknown", exit: nil)

        func item(_ id: String) throws -> TerminalCommandItem { TerminalCommandItem(run: try #require(state.run(id: id))) }
        let now = Date()
        #expect(try item("run").status == .running)
        #expect(try item("ok").status == .succeeded)
        #expect(TerminalStatusText(try item("ok"), now: now).pill == "exit 0")
        #expect(try item("fail").status == .failed)
        #expect(TerminalStatusText(try item("fail"), now: now).pill == "exit 2")
        #expect(try item("stop").status == .stopped)
        #expect(TerminalStatusText(try item("stop"), now: now).pill == "exit 130 · stopped")
        #expect(try item("refused").status == .denied)
        #expect(TerminalStatusText(try item("refused"), now: now).pill == "Not run")
        #expect(try item("refused").refusal?.hasPrefix("Refused: ") == true)
        #expect(TerminalStatusText(try item("refused"), now: now).duration == "—")
        #expect(try item("timeout").status == .failed)
        #expect(TerminalStatusText(try item("timeout"), now: now).pill == "Timed out")
        #expect(try item("unknown").status == .ended)
        #expect(TerminalStatusText(try item("unknown"), now: now).pill == "Finished")
    }

    /// The panel's output is the drawer's display text: ANSI removed, controls visible.
    @Test func outputIsTheDisplayPathNeverTheRawStream() throws {
        let state = makeState()
        state.runStarted(runId: "r", sessionId: "s1", command: "echo \u{202E}x")
        state.appendOutput(runId: "r", text: "\u{1B}[31mred\u{1B}[0m\r\ngone\rkept\n\u{202E}\n")
        let run = try #require(state.run(id: "r"))
        let item = TerminalCommandItem(run: run)
        #expect(item.output == run.displayOutput)
        #expect(!item.output.unicodeScalars.contains("\u{1B}"))
        #expect(!item.output.unicodeScalars.contains("\u{202E}"))
        #expect(item.output.contains("⟨U+202E⟩"))
        #expect(item.output.hasPrefix("red\nkept\n"))
        #expect(item.displayCommand == run.displayCommand)
        #expect(!item.displayCommand.unicodeScalars.contains("\u{202E}"))
    }

    // MARK: Partition

    @Test func thisTaskIsTheCurrentPromptsRunsAndEarlierIsTheRestNewestFirst() {
        let state = makeState()
        finished(state, "old1", session: "other")
        finished(state, "old2", session: "other")
        let start = Date()
        finished(state, "a", session: "s1")
        finished(state, "b", session: "s1")
        let context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1")
        let split = TerminalPanelSnapshot.partition(runs: state.runs, context: context)
        #expect(split.current.map(\.id) == ["a", "b"])
        #expect(split.earlier.map(\.id) == ["old2", "old1"])
    }

    @Test func withoutATaskStartItFallsBackToTheDrawersSplit() {
        let state = makeState()
        finished(state, "a")
        finished(state, "b")
        let split = TerminalPanelSnapshot.partition(runs: state.runs, context: TerminalTaskContext())
        #expect(split.current.map(\.id) == state.currentRuns.map(\.id))
        #expect(split.earlier.map(\.id) == state.historyRuns.map(\.id))
    }

    // MARK: Filters and search

    @Test func runningAndWaitingCommandsAreNeverHiddenByAFilterOrASearch() {
        let state = makeState()
        let start = Date()
        finished(state, "ok", exit: 0)
        state.runStarted(runId: "live", sessionId: "s1", command: "swift build")
        let context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1", pendingApproval: rmRequest)
        for filter in TerminalFilter.allCases {
            let view = TerminalPanelViewState(filter: filter, query: "zzz-no-match")
            let snapshot = TerminalPanelSnapshot.make(runs: state.runs, context: context, view: view, now: Date())
            let rows = snapshot.sidebar.compactMap { entry -> String? in
                if case .row(let item, _, _) = entry { return item.id }
                return nil
            }
            #expect(rows.contains("live"), "\(filter)")
            #expect(rows.contains("approval-1"), "\(filter)")
            #expect(!rows.contains("ok"), "\(filter)")
        }
    }

    @Test func chipsCountFinishedCommandsAndHideEmptyResults() {
        let state = makeState()
        finished(state, "a", session: "x", exit: 0)
        finished(state, "b", session: "x", exit: 1)
        finished(state, "c", session: "x", exit: 1)
        let start = Date()
        state.runStarted(runId: "live", sessionId: "s1", command: "x")
        let snapshot = TerminalPanelSnapshot.make(
            runs: state.runs, context: TerminalTaskContext(taskStartedAt: start, sessionId: "s1"),
            view: TerminalPanelViewState(filter: .failed), now: Date())
        #expect(snapshot.chips.map(\.filter) == [.all, .succeeded, .failed])
        #expect(snapshot.chips.map(\.count) == [3, 1, 2])
        #expect(snapshot.chips.first { $0.filter == .failed }?.isOn == true)
        #expect(snapshot.isFiltering)
        // Filtering opens Earlier and says how many match.
        #expect(snapshot.sidebar.contains(.earlierToggle(label: "Earlier · 2 of 3 match", note: "2 failed", open: true)))
    }

    @Test func searchCountsMatchesInCommandsAndOutputAndHighlightsThem() {
        let state = makeState()
        finished(state, "a", command: "swift test", output: "Test Case 'x' failed (0.1 seconds).\nok\n")
        finished(state, "b", command: "echo failed", output: "failed\n")
        finished(state, "c", command: "ls", output: "fine\n")
        let snapshot = TerminalPanelSnapshot.make(
            runs: state.runs, context: TerminalTaskContext(taskStartedAt: .distantPast),
            view: TerminalPanelViewState(query: "  FAILED "), now: Date())
        #expect(snapshot.filterHint == "3 matches in 2 commands")
        let one = TerminalPanelSnapshot.make(
            runs: state.runs, context: TerminalTaskContext(taskStartedAt: .distantPast),
            view: TerminalPanelViewState(query: "fine"), now: Date())
        #expect(one.filterHint == "1 match in 1 command")
        let segments = TerminalSearch.segments("a Failed b failed", query: "failed")
        #expect(segments.map(\.text) == ["a ", "Failed", " b ", "failed"])
        #expect(segments.map(\.highlighted) == [false, true, false, true])
        #expect(TerminalPanelSnapshot.make(runs: [], context: TerminalTaskContext(), view: TerminalPanelViewState(),
                                           now: Date()).filterHint == "Running and waiting commands always show")
    }

    // MARK: Selection and follow

    @Test func nothingPickedFollowsTheLiveCommandAndPickingAnOlderOneOffersFollowLive() {
        let state = makeState()
        let start = Date()
        finished(state, "a")
        state.runStarted(runId: "live", sessionId: "s1", command: "swift build")
        let context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1")
        let following = TerminalPanelSnapshot.make(
            runs: state.runs, context: context, view: TerminalPanelViewState(), now: Date())
        #expect(following.selected?.id == "live")
        #expect(!following.showsFollowLive)

        let picked = TerminalPanelSnapshot.make(
            runs: state.runs, context: context, view: TerminalPanelViewState(selection: "a"), now: Date())
        #expect(picked.selected?.id == "a")
        #expect(picked.showsFollowLive)

        let gone = TerminalPanelSnapshot.make(
            runs: state.runs, context: context, view: TerminalPanelViewState(selection: "missing"), now: Date())
        #expect(gone.selected?.id == "live")
    }

    @Test func withAFilterOnTheOpenCommandIsOneTheListShows() {
        let state = makeState()
        finished(state, "old-fail", session: "x", exit: 1)
        let start = Date()
        finished(state, "a", exit: 1)
        finished(state, "b", exit: 0)
        let context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1")
        func selected(_ view: TerminalPanelViewState) -> String? {
            TerminalPanelSnapshot.make(runs: state.runs, context: context, view: view, now: Date()).selected?.id
        }
        #expect(selected(TerminalPanelViewState()) == "b")
        #expect(selected(TerminalPanelViewState(filter: .failed)) == "a")
        #expect(selected(TerminalPanelViewState(filter: .stopped)) == "b")          // nothing shown: unchanged
        #expect(selected(TerminalPanelViewState(filter: .failed, selection: "b")) == "b")   // a pick is kept
    }

    @Test func thePendingShellApprovalIsTheWaitingCommandAtTheEndOfThisTask() throws {
        let state = makeState()
        let start = Date()
        finished(state, "a")
        let since = Date()
        let context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1",
                                          pendingApproval: rmRequest, pendingApprovalSince: since)
        let snapshot = TerminalPanelSnapshot.make(runs: state.runs, context: context,
                                                  view: TerminalPanelViewState(), now: Date())
        let waiting = try #require(snapshot.current.last)
        #expect(waiting.id == "approval-1")
        #expect(waiting.source == .approval)
        #expect(waiting.status == .waiting)
        #expect(waiting.displayCommand == "rm -rf build/")
        #expect(snapshot.selected?.id == "approval-1")
        #expect(snapshot.headerStatus == "Waiting for your approval")
        #expect(snapshot.headerTone == .waiting)
        #expect(snapshot.liveTarget?.id == "approval-1")
        #expect(TerminalStatusText.line2(waiting, when: "09:58:17", now: Date()) == "Needs approval · 09:58:17")
        // A waiting command is not counted by any chip.
        #expect(snapshot.chips.first { $0.filter == .all }?.count == 1)
    }

    @Test func headerStatusFollowsTheTask() {
        let state = makeState()
        let start = Date()
        var context = TerminalTaskContext(taskStartedAt: start, sessionId: "s1", isAgentBusy: true)
        #expect(TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
            .headerStatus == "Thinking about the next step")
        context.isAgentBusy = false
        #expect(TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
            .headerStatus == "No commands yet")
        state.runStarted(runId: "r", sessionId: "s1", command: "git status")
        #expect(TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
            .headerStatus == "Running git status")
        state.runFinished(runId: "r", exitCode: 0, durationMs: 300)
        let done = TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
        #expect(done.headerStatus.hasPrefix("Done · 1 command · "))
        #expect(done.headerTone == .done)
    }

    /// QA 06-#13: a task whose last command was stopped never reads "Done" with the green dot.
    @Test func aStoppedTaskReadsStoppedWithTheIdleDot() {
        let state = makeState()
        let context = TerminalTaskContext(taskStartedAt: Date().addingTimeInterval(-5), sessionId: "s1")
        finished(state, "ok", exit: 0)
        finished(state, "stop", exit: 130, stopped: true)
        let stopped = TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
        #expect(stopped.headerStatus == "Stopped")
        #expect(stopped.headerTone == .idle)
        #expect(stopped.sidebar.first == .section(label: "This Task", note: "Stopped"))
        // A later command that finishes makes the task "Done" again.
        finished(state, "after", exit: 0)
        let done = TerminalPanelSnapshot.make(runs: state.runs, context: context, view: .init(), now: Date())
        #expect(done.headerStatus.hasPrefix("Done · 3 commands · "))
        #expect(done.headerTone == .done)
    }

    @Test func emptyTaskSaysNoCommandsYetAndEarlierHidesWhenThereIsNone() {
        let snapshot = TerminalPanelSnapshot.make(
            runs: [], context: TerminalTaskContext(taskStartedAt: Date()), view: .init(), now: Date())
        #expect(snapshot.sidebar == [
            .section(label: "This Task", note: "No commands yet"),
            .section(label: "", note: "No commands yet"),
        ])
        #expect(snapshot.selected == nil)
    }

    // MARK: Formatting and tone

    @Test func formatting() {
        #expect(TerminalFormat.duration(6) == "6.0s")
        #expect(TerminalFormat.duration(0.3) == "0.3s")
        #expect(TerminalFormat.duration(125) == "2m 05s")
        #expect(TerminalFormat.folder("/h/Code/ledger", home: "/h") == "~/Code/ledger")
        #expect(TerminalFormat.folder("/h", home: "/h") == "~")
        #expect(TerminalFormat.folder("/hx/a", home: "/h") == "/hx/a")
        #expect(TerminalFormat.folder("/tmp/\u{202E}x", home: "/h") == "/tmp/⟨U+202E⟩x")
        #expect(TerminalFormat.title(fromPrompt: "Fix failing tests\nmore") == "Fix failing tests")
        #expect(TerminalFormat.title(fromPrompt: String(repeating: "a", count: 100)).count == 80)
        #expect(TerminalPanelCopy.earlierLabel(shown: 3, total: 11, filtering: true) == "Earlier · 3 of 11 match")
        #expect(TerminalPanelCopy.earlierLabel(shown: 3, total: 11, filtering: false) == "Earlier · 11 commands")
    }

    @Test func lineTonesFollowTheDesignsErrorAndSuccessColours() {
        #expect(TerminalLineTone.classify("LedgerTests.swift:212: error: XCTAssertEqual failed") == .error)
        #expect(TerminalLineTone.classify("Test Case '-[A b]' failed (0.021 seconds).") == .error)
        #expect(TerminalLineTone.classify("Executed 5 tests, with 2 failures (0 unexpected) in 0.155") == .error)
        #expect(TerminalLineTone.classify("Executed 5 tests, with 0 failures (0 unexpected) in 0.149") == .success)
        #expect(TerminalLineTone.classify("Build complete! (4.62s)") == .success)
        #expect(TerminalLineTone.classify("zsh: command not found: ffmpeg") == .error)
        #expect(TerminalLineTone.classify("fatal: could not read Username") == .error)
        #expect(TerminalLineTone.classify("[6/48] Compiling LedgerCore Account.swift") == .plain)
        #expect(TerminalLineTone.classify("[… 120 earlier bytes not shown here]") == .notice)
    }

    // MARK: Live approval source

    @Test func onlyAPendingShellApprovalBecomesTheWaitingCommand() {
        func call(_ name: String, status: ToolCallStatus = .pending) -> ToolCall {
            ToolCall(name: name, arguments: [
                "approval_id": .string("approval-9"), "title": .string("Run command"),
                "detail": .string("rm -rf build/"), "risk": .string("high"),
            ], status: status)
        }
        #expect(TerminalLive.pendingShellApproval(toolCall: call("shell"), isCancellationInFlight: false)?.approvalId
            == "approval-9")
        #expect(TerminalLive.pendingShellApproval(toolCall: call("files"), isCancellationInFlight: false) == nil)
        #expect(TerminalLive.pendingShellApproval(toolCall: call("shell"), isCancellationInFlight: true) == nil)
        #expect(TerminalLive.pendingShellApproval(toolCall: call("shell", status: .executing),
                                                  isCancellationInFlight: false) == nil)
        #expect(TerminalLive.pendingShellApproval(toolCall: nil, isCancellationInFlight: false) == nil)
    }
}
