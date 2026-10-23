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
//  and so is the output.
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
    /// Output as received, up to the per-run cap. Everything past the cap is only counted.
    var output: String = ""
    /// UTF-8 bytes held in `output`.
    var outputBytes: Int = 0
    /// Bytes received but not kept because the run had reached the cap.
    var droppedBytes: Int = 0
    var phase: Phase = .running

    var isRunning: Bool { phase == .running }

    /// The command with invisible, direction-changing and control characters drawn visibly.
    var displayCommand: String { ApprovalDisplayText.visible(command) }

    /// Output bytes the owner cannot see: dropped here plus dropped by the engine.
    var notShownBytes: Int {
        if case .finished(let outcome) = phase { return droppedBytes + outcome.truncatedBytes }
        return droppedBytes
    }

    /// "Running…", "Exit 0 · 1.2 s", "Stopped · 3.0 s", "Timed out · 2 min", "Refused: …".
    var statusSummary: String {
        guard case .finished(let outcome) = phase else { return "Running…" }
        if let refused = outcome.refused, !refused.isEmpty {
            return "Refused: \(ApprovalDisplayText.visible(refused))"
        }
        let duration = Self.formatDuration(ms: outcome.durationMs)
        if outcome.timedOut { return "Timed out · \(duration)" }
        if outcome.stopped { return "Stopped · \(duration)" }
        if let code = outcome.exitCode { return "Exit \(code) · \(duration)" }
        return "Finished · \(duration)"
    }

    /// The text to draw: the last `windowBytes` of the output (a very long output
    /// would make the text view crawl), terminal line endings turned into plain
    /// newlines, control and bidi characters made visible, and a closing
    /// "[… N bytes not shown]" line when anything was dropped.
    func displayOutput(windowBytes: Int) -> String {
        var text = output
        var prefix = ""
        if windowBytes >= 0, outputBytes > windowBytes {
            let (tail, hidden) = Self.tail(of: output, maxBytes: windowBytes)
            text = tail
            prefix = "[… \(hidden) earlier bytes not shown here]\n"
        }
        var shown = prefix + ApprovalDisplayText.visible(text.replacingOccurrences(of: "\r\n", with: "\n"))
        if notShownBytes > 0 {
            if !shown.isEmpty, !shown.hasSuffix("\n") { shown += "\n" }
            shown += "[… \(notShownBytes) bytes not shown]"
        }
        return shown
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

    /// The last `maxBytes` UTF-8 bytes of `text`, starting on a character boundary,
    /// and how many bytes were left out in front.
    private static func tail(of text: String, maxBytes: Int) -> (String, Int) {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return (text, 0) }
        let scalars = text.unicodeScalars
        var start = utf8.index(utf8.endIndex, offsetBy: -maxBytes)
        while start < utf8.endIndex, start.samePosition(in: scalars) == nil {
            start = utf8.index(after: start)
        }
        return (String(scalars[start...]), utf8.distance(from: utf8.startIndex, to: start))
    }
}

/// A background job the engine is still holding (`command &`).
struct ShellBackgroundJob: Identifiable, Equatable, Sendable {
    /// The run that launched it. Stopping the job stops this run id.
    let runId: String
    let sessionId: String
    let command: String
    let startedAt: Date?

    var id: String { runId }
    var displayCommand: String { ApprovalDisplayText.visible(command) }

    init(runId: String, sessionId: String = "", command: String, startedAt: Date? = nil) {
        self.runId = runId
        self.sessionId = sessionId
        self.command = command
        self.startedAt = startedAt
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

    /// Every run, oldest first. Mutated in place (the output can be 1 MB), so it
    /// notifies through `willSet` instead of `@Published`.
    private(set) var runs: [ShellRun] = [] {
        willSet { objectWillChange.send() }
    }
    /// Background jobs the engine reported, as last given to `backgroundJobs(_:)`.
    @Published private(set) var jobs: [ShellBackgroundJob] = []
    /// Run ids with a stop in flight (the Stop button shows "Stopping…").
    @Published private(set) var stoppingIds: Set<String> = []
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

    init(
        stop: (@MainActor (String) -> Void)? = nil,
        outputCapBytes: Int = ShellState.defaultOutputCapBytes,
        maxFinishedRuns: Int = ShellState.defaultMaxFinishedRuns
    ) {
        self.stop = stop
        self.outputCapBytes = max(outputCapBytes, 0)
        self.maxFinishedRuns = max(maxFinishedRuns, 0)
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

    /// A stop handler is wired, so the Stop buttons work.
    var canStop: Bool { stop != nil }

    // MARK: Driven by the shell engine / IPC handler

    /// A run began. Opens the drawer. Announcing the same run again changes nothing.
    func runStarted(runId: String, sessionId: String, command: String, background: Bool = false) {
        guard !runId.isEmpty, run(id: runId) == nil else { return }
        runs.append(ShellRun(id: runId, sessionId: sessionId, command: command,
                             background: background, startedAt: Date()))
        isDrawerOpen = true
    }

    /// A chunk of (already redacted) output, in arrival order. Kept up to the per-run
    /// cap, never splitting a character. Unknown runs are ignored.
    func appendOutput(runId: String, text: String) {
        guard !text.isEmpty, let index = runs.firstIndex(where: { $0.id == runId }) else { return }
        let room = max(outputCapBytes - runs[index].outputBytes, 0)
        let size = text.utf8.count
        if size <= room {
            runs[index].output.append(text)
            runs[index].outputBytes += size
            return
        }
        var keep = room
        var kept = String(text.utf8.prefix(keep))
        while kept == nil, keep > 0 {       // the cut fell inside a character: back up
            keep -= 1
            kept = String(text.utf8.prefix(keep))
        }
        let keptText = kept ?? ""
        if !keptText.isEmpty {
            runs[index].output.append(keptText)
            runs[index].outputBytes += keptText.utf8.count
        }
        runs[index].droppedBytes += size - keptText.utf8.count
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

    /// The engine's current background jobs. Replaces the list.
    func backgroundJobs(_ list: [ShellBackgroundJob]) {
        jobs = list
        pruneStopping()
    }

    // MARK: Stop

    /// The Stop button (a running run, or a background job). Sends one stop per run
    /// until it ends; anything not running or not a job is ignored.
    func requestStop(runId: String) {
        guard let stop, isStoppable(runId), !stoppingIds.contains(runId) else { return }
        stoppingIds.insert(runId)
        stop(runId)
    }

    /// The backend asked to stop a run (`shell.stop`). The handler routes the real
    /// stop to the engine, so this only shows "Stopping…".
    func stopRequestedByBackend(runId: String) {
        guard isStoppable(runId) else { return }
        stoppingIds.insert(runId)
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

    // MARK: Private

    private func isStoppable(_ runId: String) -> Bool {
        run(id: runId)?.isRunning == true || jobs.contains { $0.runId == runId }
    }

    private func finish(_ runId: String, _ outcome: ShellRunOutcome) {
        guard let index = runs.firstIndex(where: { $0.id == runId }), runs[index].isRunning else { return }
        runs[index].phase = .finished(outcome)
        pruneStopping()
        trimFinishedRuns()
    }

    private func pruneStopping() {
        let live = stoppingIds.filter { isStoppable($0) }
        if live != stoppingIds { stoppingIds = live }
    }

    private func trimFinishedRuns() {
        let finished = runs.filter { !$0.isRunning }
        guard finished.count > maxFinishedRuns else { return }
        let drop = Set(finished.prefix(finished.count - maxFinishedRuns).map(\.id))
        runs.removeAll { drop.contains($0.id) }
    }
}
