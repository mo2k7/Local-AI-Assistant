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
    /// `command` with invisible, direction-changing and control characters drawn visibly.
    /// Computed once.
    let displayCommand: String

    /// Output as received, up to the per-run cap. Everything past the cap is only counted.
    private(set) var output = ""
    /// UTF-8 bytes held in `output`.
    private(set) var outputBytes = 0
    /// Bytes received but not kept because the run had reached the cap.
    private(set) var droppedBytes = 0
    private(set) var phase: Phase = .running
    /// "Running…", "Exit 0 · 1.2 s", "Stopped · 3.0 s", "Timed out · 2 min", "Refused: …".
    /// Recomputed only when the run ends.
    private(set) var statusSummary = "Running…"
    /// The text to draw, kept up to date one chunk at a time.
    private var display: ShellDisplayBuffer

    init(id: String, sessionId: String, command: String, background: Bool, startedAt: Date,
         displayWindowBytes: Int = ShellDisplayBuffer.defaultWindowBytes) {
        self.id = id
        self.sessionId = sessionId
        self.command = command
        self.background = background
        self.startedAt = startedAt
        self.displayCommand = ApprovalDisplayText.visible(command)
        self.display = ShellDisplayBuffer(windowBytes: displayWindowBytes)
    }

    var isRunning: Bool { phase == .running }

    /// The last part of the output as it should be drawn: ANSI removed, `\r` progress
    /// collapsed, control and bidi characters visible. Bounded by the display window.
    var displayTail: String { display.text }

    /// Display bytes before `displayTail` that are not drawn.
    var hiddenLeadingBytes: Int { display.hiddenBytes }

    /// Output bytes the owner cannot see: dropped here plus dropped by the engine.
    var notShownBytes: Int {
        if case .finished(let outcome) = phase { return droppedBytes + outcome.truncatedBytes }
        return droppedBytes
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

    /// Adds output that fits under the cap, and counts what did not. True when anything
    /// the drawer shows changed. (Only the count of dropped bytes growing is not a change
    /// worth a re-render: the "not shown" line is already there.)
    mutating func appendKept(_ kept: String, dropped: Int) -> Bool {
        var changed = false
        if !kept.isEmpty {
            output.append(kept)
            outputBytes += kept.utf8.count
            display.append(kept)
            changed = true
        }
        if dropped > 0 {
            if droppedBytes == 0 { changed = true }
            droppedBytes += dropped
        }
        return changed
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

    /// Output kept per run. Anything past it is counted and shown as "[… N bytes not shown]".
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
    /// The drawer's body is showing. A new run opens it; the owner can collapse it.
    @Published var isDrawerOpen = false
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

    /// A run began. Opens the drawer. Announcing the same run again changes nothing.
    func runStarted(runId: String, sessionId: String, command: String, background: Bool = false) {
        guard !runId.isEmpty, run(id: runId) == nil else { return }
        runs.append(ShellRun(id: runId, sessionId: sessionId, command: command, background: background,
                             startedAt: Date(), displayWindowBytes: displayWindowBytes))
        isDrawerOpen = true
        flushNow()
    }

    /// A chunk of (already redacted) output, in arrival order. Kept up to the per-run
    /// cap, never splitting a character. Unknown runs are ignored.
    func appendOutput(runId: String, text: String) {
        guard !text.isEmpty, let index = runs.firstIndex(where: { $0.id == runId }) else { return }
        let room = max(outputCapBytes - runs[index].outputBytes, 0)
        let size = text.utf8.count
        let changed: Bool
        if size <= room {
            changed = runs[index].appendKept(text, dropped: 0)
        } else {
            var keep = room
            var kept = String(text.utf8.prefix(keep))
            while kept == nil, keep > 0 {       // the cut fell inside a character: back up
                keep -= 1
                kept = String(text.utf8.prefix(keep))
            }
            let keptText = kept ?? ""
            changed = runs[index].appendKept(keptText, dropped: size - keptText.utf8.count)
        }
        if changed { noteStreamingChange() }
    }

    /// The run ended (the fields of `shell.done`).
    func runFinished(
        runId: String, exitCode: Int32?, durationMs: Int, cwd: String = "",
        timedOut: Bool = false, stopped: Bool = false, refused: String? = nil,
        truncatedBytes: Int = 0
    ) {
        finish(runId, ShellRunOutcome(
            exitCode: exitCode, durationMs: durationMs, cwd: cwd, timedOut: timedOut,
            stopped: stopped, refused: refused, truncatedBytes: truncatedBytes))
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
                background: (event.payload["background"] as? Bool) ?? false)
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
    /// trailing flush. Nothing is sent while the drawer is collapsed (nothing shows the output).
    private func noteStreamingChange() {
        guard isDrawerOpen else { return }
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
