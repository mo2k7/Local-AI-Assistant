//
//  ShellState.swift
//  AIAgentUI
//
//  The model behind the terminal drawer: the shell tool's runs, their streamed
//  (already redacted) output, and the background jobs.
//
//  It is its own ObservableObject and is deliberately NOT part of ChatState or
//  AppState, so a chatty command never re-renders the chat. It runs nothing:
//  the shell engine and its IPC handler drive it through `runStarted`,
//  `appendOutput`, `runFinished` and `backgroundJobs`, and the drawer's Stop
//  buttons go back out through the injected `stop` closure (the handler routes
//  that to the engine and the backend).
//
//  Everything the LLM controls is untrusted when shown: the command is drawn
//  with `ApprovalDisplayText.visible` (the same escapes as the approval card),
//  and so is the output (see `ShellDisplayBuffer`).
//
//  Cost of a noisy command (this runs on the main actor, shared with the chat):
//  - Each chunk is processed once into a bounded display tail
//    (`ShellDisplayBuffer`); nothing rescans the window on a re-render.
//  - The stored output is a rolling window: past the per-run cap the oldest lines are
//    dropped and the newest are kept, so a command that keeps printing keeps showing.
//  - Change notifications for streaming output are coalesced to about 10 a
//    second. Starting or finishing a run, the Stop state, the job list and the
//    drawer being opened still update at once.
//

import Combine
import Foundation

// MARK: - Run

/// How a run ended. Mirrors the `shell.done` fields.
struct ShellRunOutcome: Equatable, Sendable {
    let exitCode: Int32?
    let durationMs: Int
    let cwd: String
    let timedOut: Bool
    let stopped: Bool
    let refused: String?
    /// Bytes the engine dropped past its own output cap (never sent to the app).
    let truncatedBytes: Int
    var signal: Int32? = nil
}

/// One shell tool run, as the drawer shows it.
struct ShellRun: Identifiable, Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case running
        case finished(ShellRunOutcome)
    }

    /// The backend's `run_id`.
    let id: String
    let sessionId: String
    /// The command exactly as the backend sent it. Never altered; see `displayCommand`.
    let command: String
    let background: Bool
    let startedAt: Date
    /// The folder `shell.run` named, absolute, or "". Display only (the Terminal tab's meta
    /// line while the command runs); the finished folder is `shell.done`'s `cwd`.
    let startCwd: String
    /// `command` with invisible, direction-changing and control characters drawn visibly.
    /// Computed once.
    let displayCommand: String

    /// Output as received: the newest part, at most the per-run cap after the marker. When
    /// more arrives the oldest lines are dropped (see `append(_:cap:)`) and `output`
    /// starts with one `omittedMarker` line, never more than one.
    private(set) var output = ""
    /// UTF-8 bytes of output received so far, including bytes the rolling window has since
    /// dropped. It only grows, so it is also the "output changed" token the drawer scrolls on
    /// (the bytes held are `output.utf8.count`).
    private(set) var outputBytes = 0
    /// Bytes dropped from the start of `output` by the rolling window (the marker is not counted).
    private(set) var droppedBytes = 0
    /// The one line `output` starts with once its oldest text has been dropped.
    static let omittedMarker = "[… earlier output omitted …]\n"
    private(set) var phase: Phase = .running
    /// "Running…", "Exit 0 · 1.2 s", "Stopped · 3.0 s", "Timed out · 2 min", "Refused: …".
    /// Recomputed only when the run ends.
    private(set) var statusSummary = "Running…"
    /// The text to draw, kept up to date one chunk at a time.
    private var display: ShellDisplayBuffer

    init(id: String, sessionId: String, command: String, background: Bool, startedAt: Date,
         startCwd: String = "",
         displayWindowBytes: Int = ShellDisplayBuffer.defaultWindowBytes) {
        self.id = id
        self.sessionId = sessionId
        self.command = command
        self.background = background
        self.startedAt = startedAt
        self.startCwd = startCwd.hasPrefix("/") ? startCwd : ""
        self.displayCommand = ApprovalDisplayText.visible(command)
        self.display = ShellDisplayBuffer(windowBytes: displayWindowBytes)
    }

    var isRunning: Bool { phase == .running }

    /// The last part of the output as it should be drawn: ANSI removed, `\r` progress
    /// collapsed, control and bidi characters visible. Bounded by the display window.
    var displayTail: String { display.text }

    /// Display bytes before `displayTail` that are not drawn.
    var hiddenLeadingBytes: Int { display.hiddenBytes }

    /// Output bytes after the end of what was shown: dropped by the engine past its own cap.
    /// (Text the rolling window dropped is at the start, and is marked there.)
    var notShownBytes: Int {
        if case .finished(let outcome) = phase { return outcome.truncatedBytes }
        return 0
    }

    var earlierHiddenNotice: String? {
        display.hiddenBytes > 0 ? "[… \(display.hiddenBytes) earlier bytes not shown here]" : nil
    }

    var droppedNotice: String? {
        notShownBytes > 0 ? "[… \(notShownBytes) bytes not shown]" : nil
    }

    /// Everything the output box says, as one string (the pieces are drawn separately).
    var displayOutput: String {
        var shown = ""
        if let notice = earlierHiddenNotice { shown = notice + "\n" }
        shown += display.text
        if let notice = droppedNotice {
            if !shown.isEmpty, !shown.hasSuffix("\n") { shown += "\n" }
            shown += notice
        }
        return shown
    }

    /// What "Copy output" copies: `output` as plain text, with no escape sequence or control
    /// character in it (see `ShellCopyText`). Computed when asked; `output` is never changed.
    var copyText: String { ShellCopyText.sanitized(output) }

    /// Adds output. Past `cap` bytes the oldest text is dropped, so the newest `cap` bytes are
    /// kept: the cut is on a line boundary (a line longer than half the cap is cut inside the
    /// line instead, so a run of one huge line is not lost whole), never inside a character,
    /// and `output` then starts with a single `omittedMarker` line. True when anything the
    /// drawer shows changed.
    mutating func append(_ text: String, cap: Int) -> Bool {
        guard !text.isEmpty else { return false }
        output.append(text)
        outputBytes += text.utf8.count
        display.append(text)
        trim(toNewest: cap)
        return true
    }

    /// The marker is present exactly when something has been dropped.
    private var markerBytes: Int { droppedBytes > 0 ? Self.omittedMarker.utf8.count : 0 }

    private mutating func trim(toNewest cap: Int) {
        let total = output.utf8.count
        let marker = markerBytes
        guard total - marker > cap else { return }
        output.makeContiguousUTF8()
        let held = output.utf8
        let cut: Int
        if let direct = held.withContiguousStorageIfAvailable({ Self.cutOffset(in: $0, keeping: cap) }) {
            cut = direct
        } else {
            cut = Array(held).withUnsafeBufferPointer { Self.cutOffset(in: $0, keeping: cap) }
        }
        var kept = Self.omittedMarker
        kept.reserveCapacity(Self.omittedMarker.utf8.count + total - cut)
        kept.append(contentsOf: output[held.index(held.startIndex, offsetBy: cut)...])
        droppedBytes += cut - marker
        output = kept
    }

    /// Where the kept text starts: the first line start at or after `bytes.count - cap` (so at
    /// most `cap` bytes are kept), as long as that drops no more than half a cap extra; else the
    /// first character start at or after it. Always a character boundary, so what is kept is
    /// valid UTF-8.
    private static func cutOffset(in bytes: UnsafeBufferPointer<UInt8>, keeping cap: Int) -> Int {
        let total = bytes.count
        let keepFrom = total - cap
        if keepFrom <= 0 || bytes[keepFrom - 1] == 0x0A { return max(keepFrom, 0) }
        for i in keepFrom..<min(total, keepFrom + cap / 2) where bytes[i] == 0x0A { return i + 1 }
        var start = keepFrom
        while start < total, bytes[start] & 0xC0 == 0x80 { start += 1 }
        return start
    }

    mutating func finish(_ outcome: ShellRunOutcome) {
        display.finalize()
        phase = .finished(outcome)
        statusSummary = Self.summary(of: outcome)
    }

    private static func summary(of outcome: ShellRunOutcome) -> String {
        if let refused = outcome.refused, !refused.isEmpty {
            return "Refused: \(ApprovalDisplayText.visible(refused))"
        }
        let duration = formatDuration(ms: outcome.durationMs)
        if outcome.timedOut { return "Timed out · \(duration)" }
        if outcome.stopped { return "Stopped · \(duration)" }
        if let signal = outcome.signal { return "Signal \(signal) · \(duration)" }
        if let code = outcome.exitCode { return "Exit \(code) · \(duration)" }
        return "Finished · \(duration)"
    }

    static func formatDuration(ms: Int) -> String {
        let clamped = max(ms, 0)
        if clamped < 1_000 { return "\(clamped) ms" }
        let seconds = Double(clamped) / 1_000
        if seconds < 59.95 { return String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let rest = total % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
}

/// A background job the engine is still holding (`command &`).
struct ShellBackgroundJob: Identifiable, Equatable, Sendable {
    /// The run that launched it. Stopping the job stops this run id.
    let runId: String
    let sessionId: String
    let command: String
    let startedAt: Date?
    let displayCommand: String

    var id: String { runId }

    init(runId: String, sessionId: String = "", command: String, startedAt: Date? = nil) {
        self.runId = runId
        self.sessionId = sessionId
        self.command = command
        self.startedAt = startedAt
        self.displayCommand = ApprovalDisplayText.visible(command)
    }
}

// MARK: - State

@MainActor
final class ShellState: ObservableObject {
    static let shared = ShellState()

    /// Output kept per run: the newest this many bytes. Older lines are dropped as more
    /// arrives, and the output then starts with one "[… earlier output omitted …]" line.
    static let defaultOutputCapBytes = 1_048_576
    /// Finished runs kept in History. Older ones are dropped so memory stays bounded.
    static let defaultMaxFinishedRuns = 20
    /// How much of a run's output is kept ready to draw.
    static let defaultDisplayWindowBytes = ShellDisplayBuffer.defaultWindowBytes

    /// Real-time delay on the main actor. Tests inject their own.
    static let defaultSchedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
            work()
        }
    }

    /// Every run, oldest first. Not `@Published`: it is mutated in place on every chunk, and
    /// its notifications are coalesced by hand (see `noteStreamingChange`).
    private(set) var runs: [ShellRun] = []
    /// Background jobs the engine reported, as last given to `backgroundJobs(_:)`.
    @Published private(set) var jobs: [ShellBackgroundJob] = []
    /// Run ids with a stop in flight (the Stop button shows "Stopping…").
    @Published private(set) var stoppingIds: Set<String> = []
    /// Run ids whose stop got no answer in time (the Stop button shows "Stop again").
    @Published private(set) var stalledStopIds: Set<String> = []
    /// The drawer's body is showing. Only the owner opens or closes it: a run shows in the
    /// collapsed bar and never pops it open (the timeline already shows the command).
    @Published var isDrawerOpen = false

    /// Views other than the drawer that show streaming output (the Terminal tab, T06 request 5).
    /// They add themselves while on screen (`addOutputObserver` / `removeOutputObserver`).
    private(set) var outputObservers = 0

    func addOutputObserver() { outputObservers += 1 }

    func removeOutputObserver() { outputObservers = max(0, outputObservers - 1) }
    /// History is collapsed until the owner opens it.
    @Published var isHistoryExpanded = false

    /// Sends a stop for a run id (a running run or a background job). The shell IPC
    /// handler sets this to stop the engine's run and tell the backend (`shell.stop`).
    /// Until something is wired, Stop is disabled rather than pretending to work.
    var stop: (@MainActor (String) -> Void)?

    private let outputCapBytes: Int
    private let maxFinishedRuns: Int
    private let displayWindowBytes: Int
    private let notifyInterval: TimeInterval
    private let stopRetryDelay: TimeInterval
    private let now: @MainActor () -> TimeInterval
    private let scheduleAfter: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    private var lastNotify: TimeInterval = -.infinity
    private var notifyDirty = false
    private var notifyScheduled = false
    private var stopAttempts: [String: Int] = [:]

    init(
        stop: (@MainActor (String) -> Void)? = nil,
        outputCapBytes: Int = ShellState.defaultOutputCapBytes,
        maxFinishedRuns: Int = ShellState.defaultMaxFinishedRuns,
        displayWindowBytes: Int = ShellState.defaultDisplayWindowBytes,
        notifyInterval: TimeInterval = 0.1,
        stopRetryDelay: TimeInterval = 10,
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        scheduleAfter: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
            = ShellState.defaultSchedule
    ) {
        self.stop = stop
        self.outputCapBytes = max(outputCapBytes, 0)
        self.maxFinishedRuns = max(maxFinishedRuns, 0)
        self.displayWindowBytes = displayWindowBytes
        self.notifyInterval = notifyInterval
        self.stopRetryDelay = stopRetryDelay
        self.now = now
        self.scheduleAfter = scheduleAfter
    }

    // MARK: Reading

    /// Anything to show at all (the drawer is hidden otherwise).
    var hasActivity: Bool { !runs.isEmpty || !jobs.isEmpty }

    /// The runs shown open: all that are running, else the latest one.
    var currentRuns: [ShellRun] {
        let running = runs.filter(\.isRunning)
        if !running.isEmpty { return running }
        return runs.last.map { [$0] } ?? []
    }

    /// Everything else, newest first.
    var historyRuns: [ShellRun] {
        let current = Set(currentRuns.map(\.id))
        return runs.reversed().filter { !current.contains($0.id) }
    }

    func run(id: String) -> ShellRun? { runs.first { $0.id == id } }

    func isStopping(_ runId: String) -> Bool { stoppingIds.contains(runId) }

    /// A stop was sent and nothing ended the run in time: offer Stop again.
    func isStopStalled(_ runId: String) -> Bool { stalledStopIds.contains(runId) }

    /// A stop handler is wired, so the Stop buttons work.
    var canStop: Bool { stop != nil }

    // MARK: Driven by the shell engine / IPC handler

    /// A run began (the drawer stays as the owner left it). Announcing the same run again
    /// changes nothing.
    func runStarted(runId: String, sessionId: String, command: String, background: Bool = false,
                    cwd: String = "") {
        guard !runId.isEmpty, run(id: runId) == nil else { return }
        runs.append(ShellRun(id: runId, sessionId: sessionId, command: command, background: background,
                             startedAt: Date(), startCwd: cwd, displayWindowBytes: displayWindowBytes))
        flushNow()
    }

    /// A chunk of (already redacted) output, in arrival order. The newest `outputCapBytes` of
    /// a run are kept (older lines are dropped, see `ShellRun.append`), so a run that keeps
    /// printing keeps showing. Unknown runs are ignored.
    func appendOutput(runId: String, text: String) {
        guard !text.isEmpty, let index = runs.firstIndex(where: { $0.id == runId }) else { return }
        if runs[index].append(text, cap: outputCapBytes) { noteStreamingChange() }
    }

    /// The run ended (the fields of `shell.done`).
    func runFinished(
        runId: String, exitCode: Int32?, durationMs: Int, cwd: String = "",
        timedOut: Bool = false, stopped: Bool = false, refused: String? = nil,
        truncatedBytes: Int = 0, signal: Int32? = nil
    ) {
        finish(runId, ShellRunOutcome(
            exitCode: exitCode, durationMs: durationMs, cwd: cwd, timedOut: timedOut,
            stopped: stopped, refused: refused, truncatedBytes: truncatedBytes, signal: signal))
    }

    /// The engine's current background jobs. Replaces the list (an equal list changes nothing).
    func backgroundJobs(_ list: [ShellBackgroundJob]) {
        guard list != jobs else { return }
        jobs = list
        pruneStopping()
    }

    // MARK: Stop

    /// The Stop button (a running run, or a background job). Sends one stop per run
    /// until it ends or goes unanswered (then it can be sent again); anything not
    /// running or not a job is ignored.
    func requestStop(runId: String) {
        guard let stop, isStoppable(runId), !stoppingIds.contains(runId) else { return }
        markStopping(runId)
        stop(runId)
    }

    /// The backend asked to stop a run (`shell.stop`). The handler routes the real
    /// stop to the engine, so this only shows "Stopping…".
    func stopRequestedByBackend(runId: String) {
        guard isStoppable(runId) else { return }
        markStopping(runId)
    }

    /// The chat session ended (`shell.end`): its runs are over and its jobs are gone.
    func sessionEnded(sessionId: String) {
        guard !sessionId.isEmpty else { return }
        for run in runs where run.isRunning && run.sessionId == sessionId {
            finish(run.id, ShellRunOutcome(
                exitCode: nil,
                durationMs: Int(Date().timeIntervalSince(run.startedAt) * 1_000),
                cwd: "", timedOut: false, stopped: true, refused: nil, truncatedBytes: 0))
        }
        jobs.removeAll { $0.sessionId == sessionId }
        pruneStopping()
    }

    // MARK: Backend events (domain "shell")

    /// `shell.run`, `shell.stop` and `shell.end` from the backend. (`shell.output` and
    /// `shell.done` go the other way: the engine reports them through the methods above.)
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "shell" else { return }
        switch event.action {
        case "run":
            guard let runId = event.payload["run_id"] as? String, !runId.isEmpty else { return }
            runStarted(
                runId: runId,
                sessionId: (event.payload["session_id"] as? String) ?? "",
                command: (event.payload["command"] as? String) ?? "",
                background: (event.payload["background"] as? Bool) ?? false,
                cwd: (event.payload["cwd"] as? String) ?? "")
        case "stop":
            if let runId = event.payload["run_id"] as? String { stopRequestedByBackend(runId: runId) }
        case "end":
            if let sessionId = event.payload["session_id"] as? String { sessionEnded(sessionId: sessionId) }
        default:
            break
        }
    }

    // MARK: Notifications

    /// Streaming output changed what is shown. Re-renders at most `1 / notifyInterval` times a
    /// second: the first change after a quiet spell goes out at once, later ones wait for one
    /// trailing flush. Nothing is sent while nothing shows the output: the drawer is collapsed
    /// and no other view (the full window's Terminal tab) has registered as an observer.
    private func noteStreamingChange() {
        guard isDrawerOpen || outputObservers > 0 else { return }
        notifyDirty = true
        let elapsed = now() - lastNotify
        if elapsed >= notifyInterval {
            flushNow()
            return
        }
        guard !notifyScheduled else { return }
        notifyScheduled = true
        scheduleAfter(notifyInterval - elapsed) { [weak self] in
            guard let self else { return }
            self.notifyScheduled = false
            if self.notifyDirty { self.flushNow() }
        }
    }

    /// Tells SwiftUI now. For a run starting or ending, which must not wait.
    private func flushNow() {
        notifyDirty = false
        lastNotify = now()
        objectWillChange.send()
    }

    // MARK: Private

    private func isStoppable(_ runId: String) -> Bool {
        run(id: runId)?.isRunning == true || jobs.contains { $0.runId == runId }
    }

    /// Shows "Stopping…" and starts the clock: if nothing ends the run in `stopRetryDelay`,
    /// the button turns into "Stop again".
    private func markStopping(_ runId: String) {
        stalledStopIds.remove(runId)
        stoppingIds.insert(runId)
        let attempt = (stopAttempts[runId] ?? 0) + 1
        stopAttempts[runId] = attempt
        scheduleAfter(stopRetryDelay) { [weak self] in
            guard let self, self.stopAttempts[runId] == attempt,
                  self.stoppingIds.contains(runId), self.isStoppable(runId) else { return }
            self.stoppingIds.remove(runId)
            self.stalledStopIds.insert(runId)
        }
    }

    private func finish(_ runId: String, _ outcome: ShellRunOutcome) {
        guard let index = runs.firstIndex(where: { $0.id == runId }), runs[index].isRunning else { return }
        runs[index].finish(outcome)
        pruneStopping()
        trimFinishedRuns()
        flushNow()
    }

    private func pruneStopping() {
        let stopping = stoppingIds.filter { isStoppable($0) }
        if stopping != stoppingIds { stoppingIds = stopping }
        let stalled = stalledStopIds.filter { isStoppable($0) }
        if stalled != stalledStopIds { stalledStopIds = stalled }
        if !stopAttempts.isEmpty { stopAttempts = stopAttempts.filter { isStoppable($0.key) } }
    }

    private func trimFinishedRuns() {
        let finished = runs.filter { !$0.isRunning }
        guard finished.count > maxFinishedRuns else { return }
        let drop = Set(finished.prefix(finished.count - maxFinishedRuns).map(\.id))
        runs.removeAll { drop.contains($0.id) }
    }
}
