import Foundation
import Testing
@testable import AIAgentApp

// The terminal drawer's model. The (future) ShellIPCHandler drives it through
// runStarted / appendOutput / runFinished / backgroundJobs; the Stop button goes
// through the injected `stop` closure, which the handler routes to the shell
// engine and the backend (`shell.stop`). Nothing here runs a command.

@MainActor
private final class StopRecorder {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
}

@MainActor
private func makeState(_ recorder: StopRecorder, outputCap: Int = ShellState.defaultOutputCapBytes,
                       maxFinished: Int = ShellState.defaultMaxFinishedRuns) -> ShellState {
    ShellState(stop: { recorder.record($0) }, outputCapBytes: outputCap, maxFinishedRuns: maxFinished)
}

@Suite @MainActor struct ShellStateTests {

    // MARK: Streaming

    @Test func appendsStreamingChunksInOrder() {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "printf one two three")
        state.appendOutput(runId: "r1", text: "one\n")
        state.appendOutput(runId: "r1", text: "two\n")
        state.appendOutput(runId: "r1", text: "thr")
        state.appendOutput(runId: "r1", text: "ee\n")
        #expect(state.run(id: "r1")?.output == "one\ntwo\nthree\n")
        #expect(state.run(id: "r1")?.isRunning == true)

        state.runFinished(runId: "r1", exitCode: 0, durationMs: 40)
        #expect(state.run(id: "r1")?.output == "one\ntwo\nthree\n")
        #expect(state.run(id: "r1")?.isRunning == false)
    }

    @Test func outputForAnUnknownRunIsIgnored() {
        let state = makeState(StopRecorder())
        state.appendOutput(runId: "ghost", text: "boo")
        state.runFinished(runId: "ghost", exitCode: 0, durationMs: 1)
        #expect(state.runs.isEmpty)
    }

    @Test func startingTheSameRunTwiceKeepsOneRunAndItsOutput() {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "ls")
        state.appendOutput(runId: "r1", text: "a\n")
        state.runStarted(runId: "r1", sessionId: "s1", command: "ls")   // handler + IPC both announce it
        #expect(state.runs.count == 1)
        #expect(state.run(id: "r1")?.output == "a\n")
    }

    // MARK: Output cap

    @Test func outputCappedPerRunInMemory() throws {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "yes")
        let chunk = String(repeating: "a", count: 600_000)
        for _ in 0..<3 { state.appendOutput(runId: "r1", text: chunk) }

        let run = try #require(state.run(id: "r1"))
        #expect(run.outputBytes == 1_048_576)
        #expect(run.output.utf8.count == 1_048_576)
        #expect(run.droppedBytes == 1_800_000 - 1_048_576)
        #expect(run.displayOutput(windowBytes: 2_000_000).hasSuffix("[… 751424 bytes not shown]"))

        // The cap is per run: a second run starts with an empty budget.
        state.runStarted(runId: "r2", sessionId: "s1", command: "echo hi")
        state.appendOutput(runId: "r2", text: "hi\n")
        #expect(state.run(id: "r2")?.output == "hi\n")
        #expect(state.run(id: "r2")?.droppedBytes == 0)

        // Bytes the engine already dropped before they reached the drawer are counted too.
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 10, truncatedBytes: 1_000)
        #expect(state.run(id: "r1")?.notShownBytes == 751_424 + 1_000)
        #expect(try #require(state.run(id: "r1")).displayOutput(windowBytes: 2_000_000).hasSuffix("[… 752424 bytes not shown]"))
        #expect(try #require(state.run(id: "r2")).displayOutput(windowBytes: 2_000_000) == "hi\n")   // no notice when nothing was dropped
    }

    @Test func capNeverSplitsACharacter() throws {
        let state = makeState(StopRecorder(), outputCap: 10)
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: "aaaaaaaaaé")      // 9 + 2 bytes, only 1 byte left
        let run = try #require(state.run(id: "r1"))
        #expect(run.output == "aaaaaaaaa")
        #expect(run.outputBytes == 9)
        #expect(run.droppedBytes == 2)
        state.appendOutput(runId: "r1", text: "bc")               // 1 byte of room left
        #expect(state.run(id: "r1")?.output == "aaaaaaaaab")
        #expect(state.run(id: "r1")?.droppedBytes == 3)
    }

    @Test func displayWindowShowsTheTailWithoutSplittingCharacters() throws {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: "héllo wörld\nsecond lïne\n")
        let run = try #require(state.run(id: "r1"))
        let windowed = run.displayOutput(windowBytes: 12)
        #expect(windowed.hasPrefix("[… "))
        #expect(windowed.contains("earlier bytes not shown here]\n"))
        #expect(windowed.hasSuffix("lïne\n"))
        #expect(!windowed.contains("\u{FFFD}"))
        #expect(run.displayOutput(windowBytes: 1_000) == "héllo wörld\nsecond lïne\n")
    }

    // MARK: Display text

    @Test func commandRenderedWithVisibleEscapes() throws {
        let state = makeState(StopRecorder())
        let raw = "echo \u{202E}gnp.txt\u{1B}[31m\u{200B}\nls"
        state.runStarted(runId: "r1", sessionId: "s1", command: raw)
        let run = try #require(state.run(id: "r1"))
        #expect(run.displayCommand == "echo ⟨U+202E⟩gnp.txt⟨U+001B⟩[31m⟨U+200B⟩\nls")
        #expect(run.displayCommand == ApprovalDisplayText.visible(raw))
        #expect(run.command == raw)                                  // raw text is never altered
    }

    @Test func outputIsAlsoShownWithVisibleEscapesAndTerminalLineEndings() throws {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: "ok\r\nevil \u{202E}txt\r\n")
        let shown = try #require(state.run(id: "r1")).displayOutput(windowBytes: 1_000)
        #expect(shown == "ok\nevil ⟨U+202E⟩txt\n")
        #expect(state.run(id: "r1")?.output == "ok\r\nevil \u{202E}txt\r\n")   // stored as received
    }

    @Test func finishedRunShowsExitStatusAndDuration() {
        let state = makeState(StopRecorder())
        func finish(_ id: String, exit: Int32?, ms: Int, timedOut: Bool = false, stopped: Bool = false,
                    refused: String? = nil) -> String {
            state.runStarted(runId: id, sessionId: "s1", command: "x")
            #expect(state.run(id: id)?.statusSummary == "Running…")
            state.runFinished(runId: id, exitCode: exit, durationMs: ms, cwd: "/tmp",
                              timedOut: timedOut, stopped: stopped, refused: refused)
            return state.run(id: id)?.statusSummary ?? "(missing)"
        }
        #expect(finish("a", exit: 0, ms: 45) == "Exit 0 · 45 ms")
        #expect(finish("b", exit: 2, ms: 1_234) == "Exit 2 · 1.2 s")
        #expect(finish("c", exit: nil, ms: 3_000, stopped: true) == "Stopped · 3.0 s")
        #expect(finish("d", exit: nil, ms: 120_000, timedOut: true) == "Timed out · 2 min")
        #expect(finish("e", exit: 0, ms: 125_000) == "Exit 0 · 2 min 5 s")
        #expect(finish("f", exit: nil, ms: 10, refused: "Interactive prompt detected")
                == "Refused: Interactive prompt detected")
    }

    // MARK: Drawer

    @Test func drawerOpensOnRunStart() {
        let state = makeState(StopRecorder())
        #expect(state.isDrawerOpen == false)
        #expect(state.hasActivity == false)

        state.runStarted(runId: "r1", sessionId: "s1", command: "ls")
        #expect(state.isDrawerOpen == true)
        #expect(state.hasActivity == true)
        #expect(state.run(id: "r1")?.isRunning == true)
        #expect(state.run(id: "r1")?.command == "ls")

        // Collapsing is the owner's choice, until the next run starts.
        state.isDrawerOpen = false
        state.appendOutput(runId: "r1", text: "more output\n")
        #expect(state.isDrawerOpen == false)
        state.runStarted(runId: "r2", sessionId: "s1", command: "pwd")
        #expect(state.isDrawerOpen == true)
    }

    @Test func historyIsCollapsedByDefaultAndHoldsOlderRuns() {
        let state = makeState(StopRecorder())
        #expect(state.isHistoryExpanded == false)
        state.runStarted(runId: "a", sessionId: "s1", command: "one")
        state.runFinished(runId: "a", exitCode: 0, durationMs: 1)
        state.runStarted(runId: "b", sessionId: "s1", command: "two")

        #expect(state.currentRuns.map(\.id) == ["b"])               // the running one
        #expect(state.historyRuns.map(\.id) == ["a"])

        state.runFinished(runId: "b", exitCode: 0, durationMs: 1)
        #expect(state.currentRuns.map(\.id) == ["b"])               // the latest stays in view
        #expect(state.historyRuns.map(\.id) == ["a"])
        #expect(state.isHistoryExpanded == false)

        state.runStarted(runId: "c", sessionId: "s1", command: "three")
        state.runFinished(runId: "c", exitCode: 0, durationMs: 1)
        #expect(state.historyRuns.map(\.id) == ["b", "a"])          // newest first
    }

    @Test func oldFinishedRunsAreTrimmedButRunningOnesAreKept() {
        let state = makeState(StopRecorder(), maxFinished: 3)
        state.runStarted(runId: "live", sessionId: "s1", command: "sleep 100")
        for index in 0..<6 {
            state.runStarted(runId: "r\(index)", sessionId: "s1", command: "echo \(index)")
            state.runFinished(runId: "r\(index)", exitCode: 0, durationMs: 1)
        }
        #expect(state.runs.filter { !$0.isRunning }.map(\.id) == ["r3", "r4", "r5"])
        #expect(state.run(id: "live")?.isRunning == true)
    }

    // MARK: Stop

    @Test func stopSendsShellStop() {
        let recorder = StopRecorder()
        let state = makeState(recorder)
        state.runStarted(runId: "r1", sessionId: "s1", command: "sleep 1e9")

        state.requestStop(runId: "r1")
        #expect(recorder.ids == ["r1"])
        #expect(state.isStopping("r1"))

        state.requestStop(runId: "r1")                              // a second click does not resend
        #expect(recorder.ids == ["r1"])

        state.runFinished(runId: "r1", exitCode: nil, durationMs: 900, stopped: true)
        #expect(state.isStopping("r1") == false)
        state.requestStop(runId: "r1")                              // nothing left to stop
        state.requestStop(runId: "never-started")
        #expect(recorder.ids == ["r1"])
    }

    @Test func stopIsUnavailableUntilAHandlerIsWired() {
        let state = ShellState()                                    // nothing routes a stop yet
        state.runStarted(runId: "r1", sessionId: "s1", command: "sleep 100")
        #expect(state.canStop == false)
        state.requestStop(runId: "r1")
        #expect(state.isStopping("r1") == false)                    // never claims "Stopping…" for a no-op

        let recorder = StopRecorder()
        state.stop = { recorder.record($0) }
        #expect(state.canStop)
        state.requestStop(runId: "r1")
        #expect(recorder.ids == ["r1"])
    }

    @Test func backgroundJobStopCallsStop() {
        let recorder = StopRecorder()
        let state = makeState(recorder)
        state.runStarted(runId: "bg1", sessionId: "s1", command: "python -m http.server &", background: true)
        state.runFinished(runId: "bg1", exitCode: 0, durationMs: 30)       // the launch finished
        state.backgroundJobs([ShellBackgroundJob(runId: "bg1", sessionId: "s1", command: "python -m http.server")])
        #expect(state.jobs.map(\.runId) == ["bg1"])

        state.requestStop(runId: "bg1")
        #expect(recorder.ids == ["bg1"])
        #expect(state.isStopping("bg1"))

        state.backgroundJobs([])                                             // the engine reports it gone
        #expect(state.jobs.isEmpty)
        #expect(state.isStopping("bg1") == false)
    }

    // MARK: Backend events

    @Test func shellEventsFromTheBackendDriveTheDrawer() {
        let recorder = StopRecorder()
        let state = makeState(recorder)
        func event(_ action: String, _ payload: [String: Any]) -> IPCSystemEvent {
            IPCSystemEvent(domain: "shell", action: action, payload: payload, seq: nil)
        }

        state.handle(event("run", ["run_id": "r1", "session_id": "s1", "command": "make -j4 &",
                                   "timeout_s": 120, "background": true]))
        #expect(state.isDrawerOpen)
        #expect(state.run(id: "r1")?.command == "make -j4 &")
        #expect(state.run(id: "r1")?.background == true)
        #expect(state.run(id: "r1")?.sessionId == "s1")

        // The handler may announce the same run directly. Still one run.
        state.runStarted(runId: "r1", sessionId: "s1", command: "make -j4 &", background: true)
        #expect(state.runs.count == 1)

        // shell.stop shows "Stopping…". The handler routes the real stop, so the drawer does not.
        state.handle(event("stop", ["run_id": "r1"]))
        #expect(state.isStopping("r1"))
        #expect(recorder.ids.isEmpty)

        // Malformed run events are ignored.
        state.handle(event("run", ["command": "no id"]))
        state.handle(event("nonsense", ["run_id": "r9"]))
        state.handle(IPCSystemEvent(domain: "computer", action: "run", payload: ["run_id": "r8", "command": "x"], seq: nil))
        #expect(state.runs.count == 1)
    }

    @Test func sessionEndFinishesItsRunningRunsAndDropsItsJobs() {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "a", sessionId: "s1", command: "sleep 100")
        state.runStarted(runId: "b", sessionId: "s2", command: "sleep 100")
        state.backgroundJobs([
            ShellBackgroundJob(runId: "j1", sessionId: "s1", command: "server"),
            ShellBackgroundJob(runId: "j2", sessionId: "s2", command: "watcher"),
        ])

        state.handle(IPCSystemEvent(domain: "shell", action: "end", payload: ["session_id": "s1"], seq: nil))

        #expect(state.run(id: "a")?.isRunning == false)
        #expect(state.run(id: "a")?.statusSummary.hasPrefix("Stopped") == true)
        #expect(state.run(id: "b")?.isRunning == true)
        #expect(state.jobs.map(\.runId) == ["j2"])
    }
}
