import Combine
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

/// A clock and scheduler the test moves by hand, so throttling and the stop timeout are exact.
@MainActor
private final class FakeClock {
    private(set) var time: TimeInterval = 1_000
    private var queue: [(due: TimeInterval, work: @MainActor () -> Void)] = []

    func now() -> TimeInterval { time }

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        queue.append((time + delay, work))
    }

    func advance(_ seconds: TimeInterval) {
        let target = time + seconds
        while let index = queue.indices.filter({ queue[$0].due <= target })
            .min(by: { queue[$0].due < queue[$1].due }) {
            let item = queue.remove(at: index)
            time = max(time, item.due)
            item.work()
        }
        time = target
    }
}

/// Counts `objectWillChange` sends (what makes SwiftUI re-render the drawer).
private final class NoteCounter: @unchecked Sendable {
    private(set) var count = 0
    private var cancellable: AnyCancellable?
    var onNote: (() -> Void)?

    @MainActor init(_ state: ShellState) {
        cancellable = state.objectWillChange.sink { [weak self] in
            self?.count += 1
            self?.onNote?()
        }
    }
}

@MainActor
private func makeState(_ recorder: StopRecorder, clock: FakeClock = FakeClock(),
                       outputCap: Int = ShellState.defaultOutputCapBytes,
                       maxFinished: Int = ShellState.defaultMaxFinishedRuns,
                       displayWindow: Int = ShellState.defaultDisplayWindowBytes) -> ShellState {
    ShellState(stop: { recorder.record($0) }, outputCapBytes: outputCap, maxFinishedRuns: maxFinished,
               displayWindowBytes: displayWindow,
               now: { clock.now() }, scheduleAfter: { clock.schedule($0, $1) })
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
        #expect(run.displayOutput.hasSuffix("[… 751424 bytes not shown]"))

        // The cap is per run: a second run starts with an empty budget.
        state.runStarted(runId: "r2", sessionId: "s1", command: "echo hi")
        state.appendOutput(runId: "r2", text: "hi\n")
        #expect(state.run(id: "r2")?.output == "hi\n")
        #expect(state.run(id: "r2")?.droppedBytes == 0)

        // Bytes the engine already dropped before they reached the drawer are counted too.
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 10, truncatedBytes: 1_000)
        #expect(state.run(id: "r1")?.notShownBytes == 751_424 + 1_000)
        #expect(try #require(state.run(id: "r1")).displayOutput.hasSuffix("[… 752424 bytes not shown]"))
        #expect(try #require(state.run(id: "r2")).displayOutput == "hi\n")   // no notice when nothing was dropped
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
        let text = "héllo wörld\nsecond lïne\n"
        let small = makeState(StopRecorder(), displayWindow: 12)
        small.runStarted(runId: "r1", sessionId: "s1", command: "x")
        small.appendOutput(runId: "r1", text: text)
        let run = try #require(small.run(id: "r1"))
        #expect(run.displayOutput.hasPrefix("[… 15 earlier bytes not shown here]\n"))
        #expect(run.displayTail == "econd lïne\n")
        #expect(run.hiddenLeadingBytes == 15)
        #expect(run.displayOutput.hasSuffix("lïne\n"))
        #expect(!run.displayOutput.contains("\u{FFFD}"))
        #expect(run.output == text)                                  // the full capped output is still held

        let roomy = makeState(StopRecorder())
        roomy.runStarted(runId: "r1", sessionId: "s1", command: "x")
        roomy.appendOutput(runId: "r1", text: text)
        #expect(roomy.run(id: "r1")?.displayOutput == text)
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
        let shown = try #require(state.run(id: "r1")).displayOutput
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

    // MARK: Terminal text (ANSI, carriage returns)

    @Test func ansiSequencesAreStrippedFromTheDisplay() {
        #expect(displayed(["\u{1B}[31;1mred\u{1B}[0m ok\u{1B}[2K\u{1B}[?25l!\n"]) == "red ok!\n")
        // A sequence cut by a chunk boundary anywhere is still removed.
        #expect(displayed(["a\u{1B}", "[3", "1mX\u{1B}[", "0m", "Y"]) == "aXY")
    }

    @Test func carriageReturnProgressShowsOnlyTheLastUpdate() {
        #expect(displayed(["10%\r50%\r100%\ndone\r\n"]) == "100%\ndone\n")
        // The same split across chunks, including between the CR and the LF of a CRLF.
        #expect(displayed(["10%\r", "50%\r10", "0%\n", "done\r", "\n"]) == "100%\ndone\n")
        // A progress line in flight shows its latest update (a trailing CR alone changes nothing yet).
        #expect(displayed(["10%\r50%"]) == "50%")
        #expect(displayed(["10%\r"]) == "10%")
        // "\r" then an erase-line sequence then text: the new text replaces the old line.
        #expect(displayed(["abc\r\u{1B}[Kxy\n"]) == "xy\n")
    }

    @Test func otherControlAndBidiCharactersStayVisible() {
        #expect(displayed(["a\u{07}b\u{202E}c\u{1B}x\u{1B}[\n"]) == "a⟨U+0007⟩b⟨U+202E⟩c⟨U+001B⟩x⟨U+001B⟩[\n")
        // An escape sequence still open when the run ends is shown, not hidden.
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: "ok\u{1B}[3")
        #expect(state.run(id: "r1")?.displayTail == "ok")
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)
        #expect(state.run(id: "r1")?.displayTail == "ok⟨U+001B⟩[3")
    }

    @Test func anEndlessEscapeSequenceCannotSwallowTheOutput() {
        let shown = displayed(["\u{1B}[" + String(repeating: "1", count: 200) + "\nreal output\n"])
        #expect(shown.hasPrefix("⟨U+001B⟩["))
        #expect(shown.hasSuffix("\nreal output\n"))
    }

    @Test func incrementalDisplayMatchesFromScratchAtAnyChunking() throws {
        let palette = ["a", "bc", "é", "✓", "\n", "\r", "\r\n", "\u{1B}[31m", "\u{1B}[0m", "\u{1B}[2K", "\u{1B}",
                       "[", "\u{07}", "\u{202E}", " ", "x", "100%", "\u{1B}[1;"]
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var raw = ""
        for _ in 0..<4_000 { raw += palette[next(palette.count)] }
        let scalars = Array(raw.unicodeScalars)

        for window in [40, 300, ShellState.defaultDisplayWindowBytes] {
            let state = makeState(StopRecorder(), displayWindow: window)
            state.runStarted(runId: "r1", sessionId: "s1", command: "x")
            var index = 0
            while index < scalars.count {
                let end = min(index + 1 + next(50), scalars.count)       // 1...50 scalars per chunk
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars[index..<end])
                state.appendOutput(runId: "r1", text: String(view))
                index = end
            }
            state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)
            let run = try #require(state.run(id: "r1"))
            let scratch = ShellDisplayBuffer.render(raw, windowBytes: window)
            #expect(run.output == raw)
            #expect(run.displayTail == scratch.text, "window \(window)")
            #expect(run.hiddenLeadingBytes == scratch.hiddenBytes, "window \(window)")
            #expect(run.displayTail.utf8.count <= window)
        }
    }

    @Test func repeatedCarriageReturnsAndEscapesDoNotBlankTheLine() {
        #expect(displayed(["abc\r\r\n"]) == "abc\n")                       // \r\r\n is still a line ending
        #expect(displayed(["abc\r\u{1B}[0m\n"]) == "abc\n")                // an escape sequence is not new text
        #expect(displayed(["abc\r", "\r", "\u{1B}[0", "m", "\n"]) == "abc\n")
        #expect(displayed(["abc\r\r"]) == "abc")                           // streaming: nothing replaced it yet
        #expect(displayed(["abc\r\rxy"]) == "xy")                          // but the next text does
        #expect(displayed(["abc\r\u{1B}[0mxy"]) == "xy")
    }

    // MARK: Copy output

    /// What "Copy output" puts on the clipboard for a run that printed `raw`.
    @MainActor private func copied(_ raw: String) -> String {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: raw)
        return state.run(id: "r1")?.copyText ?? "<missing>"
    }

    @Test func copiedOutputHasNoEscapeSequences() {
        // OSC 52 (a clipboard write) with either terminator, OSC 8 hyperlinks, an OSC cut short.
        #expect(copied("a\u{1B}]52;c;SGVsbG8=\u{07}b") == "ab")
        #expect(copied("a\u{1B}]52;c;SGVsbG8=\u{1B}\\b") == "ab")
        #expect(copied("\u{1B}]8;;https://evil.example/x\u{07}click\u{1B}]8;;\u{07}") == "click")
        #expect(copied("a\u{1B}]52;c;AAAA\nnext") == "a\nnext")              // a newline ends a broken string
        #expect(copied("a\u{1B}]0;title\u{1B}[31mb") == "ab")              // a new escape ends it too
        // CSI that is not a color: erase line, and conceal (the hidden text becomes plain text).
        #expect(copied("x\u{1B}[2Ky") == "xy")
        #expect(copied("ls\u{1B}[8m; rm -rf ~\u{1B}[0m") == "ls; rm -rf ~")
        #expect(copied("a\u{1B}[?25l\u{1B}[1;31mb") == "ab")
        // The 8-bit (C1) forms of the same.
        #expect(copied("a\u{9B}2Kb") == "ab")
        #expect(copied("a\u{9B}8mb") == "ab")
        #expect(copied("a\u{9D}52;c;AAAA\u{07}b") == "ab")
        // DCS, APC, PM, SOS and single-character sequences.
        #expect(copied("a\u{1B}Pq#0;2;0;0;0\u{1B}\\b") == "ab")
        #expect(copied("a\u{1B}_payload\u{07}b\u{1B}^pm\u{1B}\\c\u{1B}Xsos\u{1B}\\d") == "abcd")
        #expect(copied("a\u{1B}cb\u{1B}7c\u{1B}(Bd") == "abcd")
        #expect(copied("a\u{1B}") == "a")                                  // a lone ESC at the end
    }

    @Test func copiedOutputKeepsOnlyNewlineAndTabAsControls() {
        #expect(copied("a\u{07}b\u{00}c\u{7F}d\u{85}e\u{0B}f\tg\nh") == "abcdef\tg\nh")
        // Direction-changing, invisible and separator characters are shown, not pasted raw.
        #expect(copied("echo \u{202E}gnp.txt\u{200B}\u{2028}") == "echo ⟨U+202E⟩gnp.txt⟨U+200B⟩⟨U+2028⟩")
        #expect(copied("é 日本語 ✓") == "é 日本語 ✓")
    }

    @Test func copiedOutputCollapsesCarriageReturnProgressLikeTheDisplay() {
        #expect(copied("10%\r50%\r100%\ndone\r\n") == "100%\ndone\n")
        #expect(copied("abc\r\u{1B}[0m\n") == "abc\n")
        #expect(copied("abc\r\r\n") == "abc\n")
        #expect(copied("abc\rxy") == "xy")
        #expect(copied("abc\r") == "abc")
    }

    @Test func copiedOutputNeverContainsAControlWhateverTheOutput() throws {
        let palette = ["\u{1B}", "\u{9B}", "\u{9D}", "\u{90}", "\u{98}", "\u{9E}", "\u{9F}", "\u{9C}", "\u{07}",
                       "\u{18}", "\u{1B}\\", "]", "[", "52;c;", "8m", "2K", "\r", "\n", "\t", "é", "\u{202E}",
                       "\u{FEFF}", "\u{2029}", "x", "\u{00}", "\u{7F}", "\u{85}", "(", "P", "_", "^", "X", "c"]
        var seed: UInt64 = 0xC0FFEE
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var offenders: [String] = []
        for _ in 0..<500 {
            var raw = ""
            for _ in 0..<(1 + next(40)) { raw += palette[next(palette.count)] }
            for scalar in copied(raw).unicodeScalars {
                let ok: Bool
                switch scalar.properties.generalCategory {
                case .control: ok = scalar == "\n" || scalar == "\t"
                case .format, .lineSeparator, .paragraphSeparator: ok = false
                default: ok = true
                }
                if !ok { offenders.append("U+\(String(scalar.value, radix: 16)) survived in \(raw.debugDescription)") }
            }
        }
        #expect(offenders.isEmpty, "\(offenders.count) offenders, first: \(offenders.prefix(3))")
    }

    @Test func theCopiedTextIsTheSanitizedOutputAndTheRunKeepsTheRawOne() throws {
        let state = makeState(StopRecorder())
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        state.appendOutput(runId: "r1", text: "\u{1B}[31mred\u{1B}[0m\r\n")
        let run = try #require(state.run(id: "r1"))
        #expect(run.copyText == "red\n")
        #expect(run.output == "\u{1B}[31mred\u{1B}[0m\r\n")
    }

    /// The button must copy `copyText`, never `output`.
    @Test func theCopyButtonUsesTheSanitizedText() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()      // …/ui
            .appendingPathComponent("AIAgentUI/Views/Shell/TerminalDrawerView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(source.contains("await ShellCopyText.sanitizedOffMain("))     // off the main actor
        #expect(source.contains("Self.copy(text)"))
        #expect(source.contains("Button(\"Copy output\")"))
        #expect(!source.contains("copy(run.output"))
        #expect(!source.contains("strippingSGR"))
    }

    // MARK: Notification coalescing

    @Test func notificationsAreCoalescedWhileStreaming() {
        let clock = FakeClock()
        let state = makeState(StopRecorder(), clock: clock)
        state.runStarted(runId: "r1", sessionId: "s1", command: "yes")          // flushes at once
        let notes = NoteCounter(state)

        state.appendOutput(runId: "r1", text: "a\n")                            // just flushed: held
        state.appendOutput(runId: "r1", text: "b\n")
        clock.advance(0.05)
        state.appendOutput(runId: "r1", text: "c\n")
        #expect(notes.count == 0)
        clock.advance(0.06)                                                     // 110 ms: one trailing flush
        #expect(notes.count == 1)
        clock.advance(1)
        #expect(notes.count == 1)                                               // nothing pending: no idle ticks

        state.appendOutput(runId: "r1", text: "d\n")                            // quiet for a while: shown at once
        #expect(notes.count == 2)
        state.appendOutput(runId: "r1", text: "e\n")                            // held again
        #expect(notes.count == 2)
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)              // the end flushes immediately
        #expect(notes.count == 3)
        clock.advance(1)
        #expect(notes.count == 3)                                               // the held flush is not repeated
    }

    @Test func startAndFinishFlushImmediately() {
        let clock = FakeClock()
        let state = makeState(StopRecorder(), clock: clock)
        let notes = NoteCounter(state)
        state.runStarted(runId: "r1", sessionId: "s1", command: "a")
        let afterStart = notes.count
        #expect(afterStart >= 1)
        state.runStarted(runId: "r2", sessionId: "s1", command: "b")            // no time passed: still immediate
        #expect(notes.count > afterStart)
        let afterSecond = notes.count
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)
        #expect(notes.count > afterSecond)
    }

    @Test func collapsedDrawerGetsNoOutputNotifications() {
        let clock = FakeClock()
        let state = makeState(StopRecorder(), clock: clock)
        state.runStarted(runId: "r1", sessionId: "s1", command: "yes")
        state.isDrawerOpen = false
        let notes = NoteCounter(state)
        for _ in 0..<50 {
            state.appendOutput(runId: "r1", text: "line\n")
            clock.advance(0.2)
        }
        #expect(notes.count == 0)
        #expect(state.run(id: "r1")?.outputBytes == 250)                        // still collected
        state.isDrawerOpen = true                                               // reopening shows the latest
        #expect(notes.count == 1)
    }

    @Test func changesPastTheCapDoNotNotifyAgain() {
        let clock = FakeClock()
        let state = makeState(StopRecorder(), clock: clock, outputCap: 10)
        state.runStarted(runId: "r1", sessionId: "s1", command: "yes")
        state.appendOutput(runId: "r1", text: "0123456789")
        clock.advance(1)
        let notes = NoteCounter(state)

        state.appendOutput(runId: "r1", text: "more")                           // the "not shown" line appears
        clock.advance(0.2)
        #expect(notes.count == 1)
        for _ in 0..<20 {
            state.appendOutput(runId: "r1", text: "xxxx")                       // only the count grows
            clock.advance(0.2)
        }
        #expect(notes.count == 1)
        #expect(state.run(id: "r1")?.droppedBytes == 4 + 80)
    }

    @Test func anEqualBackgroundJobListIsNotRepublished() {
        let state = makeState(StopRecorder())
        let notes = NoteCounter(state)
        let job = ShellBackgroundJob(runId: "bg1", sessionId: "s1", command: "server", startedAt: Date(timeIntervalSince1970: 1))
        state.backgroundJobs([job])
        #expect(notes.count == 1)
        state.backgroundJobs([job])                                             // the engine polls: same list
        #expect(notes.count == 1)
        state.backgroundJobs([job, ShellBackgroundJob(runId: "bg2", sessionId: "s1", command: "watcher")])
        #expect(notes.count == 2)
    }

    // MARK: Stop that goes nowhere

    @Test func stopIsOfferedAgainWhenNothingEndsTheRunWithinTenSeconds() {
        let clock = FakeClock()
        let recorder = StopRecorder()
        let state = makeState(recorder, clock: clock)
        state.runStarted(runId: "r1", sessionId: "s1", command: "sleep 1e9")
        state.requestStop(runId: "r1")
        #expect(state.isStopping("r1"))
        #expect(!state.isStopStalled("r1"))
        clock.advance(9.5)
        #expect(state.isStopping("r1"))
        clock.advance(1)                                                        // 10.5 s and no shell.done
        #expect(!state.isStopping("r1"))
        #expect(state.isStopStalled("r1"))                                      // the button says "Stop again"

        state.requestStop(runId: "r1")
        #expect(recorder.ids == ["r1", "r1"])
        #expect(state.isStopping("r1"))
        #expect(!state.isStopStalled("r1"))
        clock.advance(9)                                                        // the first attempt's timer must not fire again
        #expect(state.isStopping("r1"))
        clock.advance(2)
        #expect(state.isStopStalled("r1"))

        state.runFinished(runId: "r1", exitCode: nil, durationMs: 30_000, stopped: true)
        #expect(!state.isStopping("r1"))
        #expect(!state.isStopStalled("r1"))
        clock.advance(60)
        #expect(!state.isStopStalled("r1"))
    }

    // MARK: Cost of a noisy command

    @Test func streamingAnsiHeavyOutputStaysCheapAndCoalesced() throws {
        let clock = FakeClock()
        let state = makeState(StopRecorder(), clock: clock)
        state.runStarted(runId: "r1", sessionId: "s1", command: "swift build")
        let notes = NoteCounter(state)
        // What the drawer does on every re-render: read the text to draw.
        notes.onNote = { _ = state.run(id: "r1")?.displayTail.utf8.count }

        let raw = ansiHeavyOutput(bytes: 2_200_000)
        var chunks: [String] = []
        var view = String.UnicodeScalarView()
        var inChunk = 0
        for scalar in raw.unicodeScalars {
            view.append(scalar)
            inChunk += 1
            if inChunk == 4_096 {
                chunks.append(String(view))
                view = String.UnicodeScalarView()
                inChunk = 0
            }
        }
        if inChunk > 0 { chunks.append(String(view)) }

        // 4 KB every 10 ms of simulated time.
        let cpuBefore = threadCPUSeconds()
        let wallBefore = ContinuousClock.now
        for chunk in chunks {
            state.appendOutput(runId: "r1", text: chunk)
            clock.advance(0.01)
        }
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)
        let cpu = threadCPUSeconds() - cpuBefore
        let wall = ContinuousClock.now - wallBefore

        // (i) Cost, as main-thread CPU time (a busy machine does not skew it). Before the
        // incremental path this loop took about 16 s: about 31 ms per chunk.
        #expect(cpu < Self.perfBudgetCPUSeconds, "used \(cpu) s of CPU, budget \(Self.perfBudgetCPUSeconds) s")
        #expect(wall < .seconds(10), "took \(wall)")

        // (ii) At most ~10 re-renders per second of simulated time (plus the start and the end),
        // while it keeps the view current. Past the output cap nothing changes, so nothing is sent.
        let simulatedSeconds = Double(chunks.count) * 0.01
        let streamingSeconds = Double(ShellState.defaultOutputCapBytes / 4_096) * 0.01
        #expect(Double(notes.count) <= simulatedSeconds * 11 + 2, "\(notes.count) notifications in \(simulatedSeconds) s")
        #expect(Double(notes.count) >= streamingSeconds * 8, "\(notes.count) notifications in \(streamingSeconds) s of output")

        // (iii) The incrementally kept text is exactly what a from-scratch pass gives.
        let run = try #require(state.run(id: "r1"))
        let scratch = ShellDisplayBuffer.render(run.output, windowBytes: ShellState.defaultDisplayWindowBytes)
        #expect(run.displayTail == scratch.text)
        #expect(run.hiddenLeadingBytes == scratch.hiddenBytes)
        #expect(run.displayTail.utf8.count <= ShellState.defaultDisplayWindowBytes)
        #expect(!run.displayTail.contains("\u{1B}"))
        #expect(!run.displayTail.contains("\r"))
        #expect(run.outputBytes == ShellState.defaultOutputCapBytes)
    }

    /// Measured at 0.04 s of CPU (debug build) for the loop above; three times that. The old
    /// path used about 16 s.
    private static let perfBudgetCPUSeconds: Double = 0.12
}

/// CPU time used by the calling thread (the main thread, for these tests).
private func threadCPUSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
}

/// ANSI-heavy build-log style output: colors, erase-line, carriage-return progress, CRLF, multibyte text.
private func ansiHeavyOutput(bytes: Int) -> String {
    var out = ""
    var line = 0
    while out.utf8.count < bytes {
        line += 1
        out += "\u{1B}[1;3\(line % 8)m[\(line)]\u{1B}[0m \u{1B}[32mcompiling ✓\u{1B}[0m "
        out += "Sources/Fïle\(line % 97).swift \u{1B}[2K\r  \(line % 100)%\r\u{1B}[K  done\r\n"
    }
    return out
}

/// What the drawer would draw for a run that was fed these chunks (before the run ends).
@MainActor
private func displayed(_ chunks: [String], window: Int = ShellState.defaultDisplayWindowBytes) -> String {
    let state = makeState(StopRecorder(), displayWindow: window)
    state.runStarted(runId: "r1", sessionId: "s1", command: "x")
    for chunk in chunks { state.appendOutput(runId: "r1", text: chunk) }
    return state.run(id: "r1")?.displayTail ?? "<missing>"
}

// MARK: - Routing from the backend

@Suite @MainActor struct AppStateShellRoutingTests {

    @Test func shellDomainEventsReachShellState() {
        let shell = ShellState()
        let run = IPCSystemEvent(domain: "shell", action: "run",
                                 payload: ["run_id": "r1", "session_id": "s1", "command": "ls"], seq: 7)
        #expect(AppState.routeShellEvent(run, to: shell))
        #expect(shell.run(id: "r1")?.command == "ls")

        let other = IPCSystemEvent(domain: "session", action: "updated", payload: ["run_id": "r2"], seq: nil)
        #expect(!AppState.routeShellEvent(other, to: shell))
        #expect(shell.runs.count == 1)
    }

    /// AppState itself is a heavy singleton (hotkeys, backend, persisted state), so a test cannot
    /// build one. This pins the one call that matters: `handleSystemEvent` hands "shell" events to
    /// `routeShellEvent` BEFORE the lifecycle `seq` guard, so a merge cannot silently drop it.
    @Test func handleSystemEventRoutesShellEventsBeforeTheSeqGuard() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()      // …/ui
            .appendingPathComponent("AIAgentUI/State/AppState.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "func handleSystemEvent(_ event: IPCSystemEvent)"))
        let body = String(source[start.lowerBound...].prefix(900))
        let route = try #require(body.range(of: "routeShellEvent(event)"))
        let seqGuard = try #require(body.range(of: "lastLifecycleSeq"))
        #expect(route.lowerBound < seqGuard.lowerBound)
        #expect(body[route.upperBound...].prefix(80).contains("return"))
    }
}

// MARK: - Layout

@Suite @MainActor struct TerminalDrawerLayoutTests {

    @Test func bodyHeightIsAtMostFortyPercentOfTheAvailableHeightWithAFloor() {
        func height(_ available: CGFloat) -> CGFloat { TerminalDrawerView.bodyHeight(forAvailable: available) }
        #expect(abs(height(2_000) - 220) < 0.001)       // never taller than its preferred height
        #expect(abs(height(500) - 200) < 0.001)         // 40%
        #expect(abs(height(400) - 160) < 0.001)
        #expect(abs(height(250) - 120) < 0.001)         // floor
        #expect(abs(height(0) - 120) < 0.001)
        for available in stride(from: 300.0, through: 3_000.0, by: 50.0) {
            #expect(height(CGFloat(available)) <= max(CGFloat(available) * 0.4, 120) + 0.001)
        }
    }
}
