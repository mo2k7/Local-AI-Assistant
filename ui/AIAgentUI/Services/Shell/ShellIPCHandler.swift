#if os(macOS)
import Combine
import Foundation

/// One chat's shell as the bridge drives it. `ShellSession` (S3) is the
/// production engine; tests substitute their own.
protocol ShellEngineSession: AnyObject, Sendable {
    var sessionId: String { get }
    var backgroundJobs: BackgroundJobs { get }
    func run(_ r: ShellRunRequest, onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult
    func stop(runId: String) async
    func terminate() async
    /// The PATH the session's next command will use (`shell.done.path`).
    func nextCommandPath() async -> String
    /// Start a fresh session in `directory` (an absolute, usable directory)
    /// instead of home. False when it isn't one.
    func adoptWorkingDirectory(_ directory: String) async -> Bool
    /// Ruling 82f: the exit status a background job left when it ended, or nil.
    func jobExitCode(runId: String) -> Int32?
    /// Ruling 82e: the names of the variables the session carries (never values).
    func carriedVariableNames() async -> [String]
    /// M4: rotate background job logs past their cap.
    func rotateJobLogs() async
}

extension ShellEngineSession {
    func jobExitCode(runId: String) -> Int32? { nil }
    func carriedVariableNames() async -> [String] { [] }
    func rotateJobLogs() async {}
}

extension ShellSession: ShellEngineSession {}

/// The app → backend shell RPCs (docs/shell-protocol.md §3). `IPCClient`
/// sends them; the backend answers each with "ok".
@MainActor
protocol ShellIPCSending: AnyObject {
    func sendShellOutput(runId: String, text: String, seq: Int) async throws
    func sendShellDone(_ params: [String: Any]) async throws
    func sendShellStop(runId: String) async throws
    func sendShellJobs(sessionId: String, jobs: [BackgroundJobs.Job]) async throws
    /// Phase F: `bridge.redeem` (the backend's decision for one `mac` call, as JSON).
    func sendBridgeRedeem(_ params: [String: Any]) async throws -> String
}

/// The app side of the `shell` tool (Task S4b; docs/shell-protocol.md).
///
/// The backend sends `shell.run` / `shell.stop` / `shell.end` as `shell`-domain
/// system events. Each run executes in that chat's `ShellSession` (created from
/// the first run's `allowed_roots`, `home` and `base_path`); its redacted drawer
/// stream goes to `ShellState` and to the backend as `shell.output` (strictly
/// increasing `seq`), and then exactly one `shell.done` carries the engine's
/// model text (`output`, Ruling 62h) and the session's next PATH (`path`).
/// Background jobs are reported with `shell.jobs` whenever the list changes,
/// the drawer's Stop goes to the engine (and `shell.stop` to the backend), and
/// losing the backend ends every shell session (both sides restart fresh).
///
/// Untrusted-input rules: a malformed `shell.run` is refused (a `shell.done`
/// with `refused`) and never runs; a privileged argv must be exactly
/// `["sudo", "-k", program, args…]` with no shell metacharacter or control
/// character in any element (the backend's own `sudo_argv` rule). Nothing here
/// logs a command, its output or typed text: only ids, counts and flags.
@MainActor
final class ShellIPCHandler {
    struct SessionConfig: Equatable, Sendable {
        let sessionId: String
        let allowedRoots: [String]
        let home: String
        let basePath: String
        let hardDeniedWrites: [String]
        /// The folders the sandbox lets commands write (`write_roots`); nil: `allowedRoots`.
        var writeRoots: [String]? = nil
    }

    typealias SessionFactory = (SessionConfig) -> any ShellEngineSession

    /// The production engine: one sandboxed `ShellSession` per chat.
    static let productionSession: SessionFactory = { config in
        ShellSession(sessionId: config.sessionId,
                     allowedRoots: config.allowedRoots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                     home: URL(fileURLWithPath: config.home, isDirectory: true), path: config.basePath,
                     hardDeniedWrites: config.hardDeniedWrites.map { URL(fileURLWithPath: $0) },
                     writeRoots: config.writeRoots?.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    /// Output chunks waiting behind an unanswered send are merged up to this size.
    static let maxMergedChunkBytes = 64 * 1024
    /// Run ids remembered so a repeated `shell.run` never runs twice.
    static let rememberedRunIds = 4096

    let state: ShellState
    private let ipc: ShellIPCSending
    private let makeSession: SessionFactory
    private let jobsPollInterval: TimeInterval

    private final class SessionEntry {
        let config: SessionConfig
        let engine: any ShellEngineSession
        var lastCwd: String?
        var lastPath: String
        var jobs: [BackgroundJobs.Job] = []
        var reportedJobs: [BackgroundJobs.Job]?

        init(config: SessionConfig, engine: any ShellEngineSession) {
            self.config = config
            self.engine = engine
            lastPath = config.basePath
        }
    }

    private struct RunState {
        let sessionId: String
        let epoch: Int
        let engine: any ShellEngineSession
        /// Set when this run's session was just recreated (M-5): the cwd the
        /// backend classified the command against, which the fresh session
        /// must start in.
        let resetCwd: String?
        var stopRequested = false
    }

    private enum Outgoing {
        case output(runId: String, text: String)
        case done(runId: String, params: [String: Any])
        case stop(runId: String)
        case jobs(sessionId: String, jobs: [BackgroundJobs.Job])
    }

    private var sessions: [String: SessionEntry] = [:]
    private var runs: [String: RunState] = [:]
    private var seenRunIds = Set<String>()
    private var seenOrder: [String] = []
    /// Bumped when the backend connection is lost: anything from an older
    /// epoch is never sent on the new connection.
    private var epoch = 0
    private var connected = true
    private var connectionCancellable: AnyCancellable?
    private var outbox: [(message: Outgoing, epoch: Int)] = []
    private var draining = false
    private var seqs: [String: Int] = [:]
    private var pendingTerminations = 0
    private var jobsPollTask: Task<Void, Never>?

    init(ipc: ShellIPCSending, state: ShellState = .shared,
         makeSession: @escaping SessionFactory = ShellIPCHandler.productionSession,
         jobsPollInterval: TimeInterval = 1) {
        ShellBridgeLink.ipc = ipc
        self.ipc = ipc
        self.state = state
        self.makeSession = makeSession
        self.jobsPollInterval = max(jobsPollInterval, 0.05)
        Self.registry = Self.registry.filter { $0.value.value != nil }
        Self.registry[ObjectIdentifier(state)] = WeakHandler(self)
        state.stop = { [weak self] runId in self?.ownerStop(runId: runId) }
        ShellBridgeLink.rootsForRun = { [weak self] runId in self?.allowedRoots(forRun: runId) }
    }

    // MARK: Registry (AppState.routeShellEvent finds the handler for a ShellState)

    private final class WeakHandler {
        weak var value: ShellIPCHandler?
        init(_ value: ShellIPCHandler) { self.value = value }
    }

    private static var registry: [ObjectIdentifier: WeakHandler] = [:]

    static func handler(for state: ShellState) -> ShellIPCHandler? {
        guard let handler = registry[ObjectIdentifier(state)]?.value, handler.state === state else { return nil }
        return handler
    }

    // MARK: Observed state

    /// Live shell sessions (one per chat).
    var sessionCount: Int { sessions.count }

    /// Nothing running, nothing waiting to be sent, no session still ending.
    var isIdle: Bool { runs.isEmpty && outbox.isEmpty && !draining && pendingTerminations == 0 }

    // MARK: Connection

    /// Follows the backend connection: when it drops, every shell session ends.
    func bindConnection(_ isConnected: AnyPublisher<Bool, Never>) {
        connectionCancellable = isConnected.sink { [weak self] value in
            MainActor.assumeIsolated { self?.connectionChanged(value) }
        }
    }

    private func connectionChanged(_ isConnected: Bool) {
        if isConnected {
            connected = true
        } else if connected {
            connectionLost()
        }
    }

    /// The backend connection is gone: the backend forgets its shell sessions,
    /// so the app ends all of them too, and nothing pending is sent later on a
    /// new connection.
    func connectionLost() {
        connected = false
        epoch += 1
        outbox.removeAll()
        seqs.removeAll()
        let ended = sessions
        sessions.removeAll()
        for entry in ended.values {
            terminate(entry)
            state.sessionEnded(sessionId: entry.config.sessionId)
        }
        if !ended.isEmpty {
            DebugLogger.log("shell_sessions_ended", fields: ["reason": "disconnect", "count": String(ended.count)])
        }
        updateDrawerJobs()
    }

    // MARK: Backend events

    /// `shell.run`, `shell.stop` and `shell.end` (domain "shell").
    func handle(_ event: IPCSystemEvent) {
        guard event.domain == "shell" else { return }
        switch event.action {
        case "run":
            startRun(event.payload)
        case "stop":
            guard let runId = event.payload["run_id"] as? String, !runId.isEmpty else { return }
            // M-2: act only on a run or job of the chat the stop names.
            guard let sessionId = event.payload["session_id"] as? String, owner(of: runId) == sessionId else {
                DebugLogger.log("shell_stop_ignored", fields: ["run_id": runId, "reason": "session"])
                return
            }
            state.stopRequestedByBackend(runId: runId)
            stop(runId: runId)
        case "end":
            guard let sessionId = event.payload["session_id"] as? String, !sessionId.isEmpty else { return }
            endSession(sessionId)
        case "governor":
            // I3: the backend's concurrency limit shapes the agent's VM (lanes and memory).
            guard let limit = (event.payload["limit"] as? NSNumber)?.doubleValue else { return }
            Task { await AgentVMRunner.shared.applyGovernor(limit: limit) }
        default:
            break
        }
    }

    /// The drawer's Stop: stop the run or job, and tell the backend (informational).
    func ownerStop(runId: String) {
        let isRun = runs[runId] != nil
        guard isRun || sessions.values.contains(where: { $0.engine.backgroundJobs.job(runId: runId) != nil })
        else { return }
        if !isRun || runs[runId]?.epoch == epoch { enqueue(.stop(runId: runId)) }
        stop(runId: runId)
    }

    /// The chat a live run or background job belongs to.
    /// The granted folders of the chat whose run or job `runId` is (the `mac` bridge
    /// re-checks a path against them at use).
    func allowedRoots(forRun runId: String) -> [String]? {
        guard let sessionId = owner(of: runId) else { return nil }
        return sessions[sessionId]?.config.allowedRoots
    }

    private func owner(of runId: String) -> String? {
        if let run = runs[runId] { return run.sessionId }
        return sessions.first { $0.value.engine.backgroundJobs.job(runId: runId) != nil }?.key
    }

    // MARK: Runs

    private func startRun(_ payload: [String: Any]) {
        guard let runId = payload["run_id"] as? String, !runId.isEmpty, runId.utf8.count <= 256 else {
            DebugLogger.log("shell_run_ignored", fields: ["reason": "run_id"])
            return
        }
        guard connected else {
            DebugLogger.log("shell_run_ignored", fields: ["reason": "disconnected", "run_id": runId])
            return
        }
        guard remember(runId) else {
            DebugLogger.log("shell_run_ignored", fields: ["reason": "duplicate", "run_id": runId])
            return
        }
        let sessionId = payload["session_id"] as? String
        state.runStarted(runId: runId, sessionId: sessionId ?? "", command: payload["command"] as? String ?? "",
                         background: payload["background"] as? Bool == true)
        let request: ShellRunPayload
        switch ShellRunPayload.parse(payload) {
        case .failure(let refusal):
            refuse(runId: runId, sessionId: sessionId, reason: refusal.message, payload: payload)
            return
        case .success(let parsed):
            request = parsed
        }
        let (entry, wasReset) = sessionEntry(for: request)
        if let cwd = request.cwd, let last = entry.lastCwd, cwd != last {
            DebugLogger.log("shell_cwd_mismatch", fields: ["run_id": runId])   // informational (§2.1)
        }
        runs[runId] = RunState(sessionId: request.sessionId, epoch: epoch, engine: entry.engine,
                               resetCwd: wasReset ? request.cwd ?? "" : nil)
        DebugLogger.log("shell_run", fields: [
            "run_id": runId, "session_id": request.sessionId, "background": String(request.run.background),
            "privileged": String(request.run.privileged), "network": String(request.run.allowNetwork),
            "open": String(request.run.allowOpen), "extra_write_paths": String(request.run.extraWritePaths.count),
            "env_overrides": String(request.run.envOverrides.count), "command_chars": String(request.run.command.count),
        ])
        let runEpoch = epoch
        Task { [weak self] in await self?.execute(request.run, entry: entry, epoch: runEpoch) }
    }

    private func execute(_ request: ShellRunRequest, entry: SessionEntry, epoch runEpoch: Int) async {
        let runId = request.runId
        let engine = entry.engine
        let result: ShellRunResult
        if let resetCwd = runs[runId]?.resetCwd,
           let refusal = await startFreshSession(entry, in: resetCwd) {
            result = ShellRunResult(exitCode: nil, durationMs: 0, cwd: entry.lastCwd ?? entry.config.home,
                                    timedOut: false, stopped: false, refused: refusal, truncatedBytes: 0)
        } else if runs[runId]?.stopRequested == true {
            // Stopped (or its session ended) before it reached the engine.
            result = ShellRunResult(exitCode: nil, durationMs: 0, cwd: entry.lastCwd ?? entry.config.home,
                                    timedOut: false, stopped: true, refused: nil, truncatedBytes: 0)
        } else {
            result = await engine.run(request) { [weak self] chunk in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.receiveChunk(runId: runId, text: chunk) }
                }
            }
            // Every chunk the engine forwarded is queued on the main queue ahead
            // of this: let them land before the run is reported finished.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { done.resume() }
            }
        }
        let path = await engine.nextCommandPath()
        let carried = await engine.carriedVariableNames()
        let logPath = request.background ? engine.backgroundJobs.job(runId: runId)?.logPath ?? result.logPath : nil
        let current = sessions[entry.config.sessionId] === entry
        if current {
            if result.cwd.hasPrefix("/") { entry.lastCwd = result.cwd }
            entry.lastPath = path
        }
        finish(runId: runId, result: result, path: path, background: request.background, logPath: logPath,
               epoch: runEpoch, carried: carried)
        if request.background, result.backgroundPid != nil, current {
            await refreshJobs(entry)
            ensureJobsPolling()
        }
    }

    static let resetRefusal = "The shell restarted because its allowed folders changed, and the folder this "
        + "command was meant to run in isn't available in the new shell. Nothing was run; run it again."

    /// M-5: a recreated session runs the command where the backend classified
    /// it: its fresh start (home), or a directory inside the new allowed roots.
    /// Anywhere else is refused, never silently run elsewhere. Nil = go ahead.
    private func startFreshSession(_ entry: SessionEntry, in cwd: String) async -> String? {
        let config = entry.config
        if cwd == config.home { return nil }
        guard Self.isInside(cwd, roots: config.allowedRoots), await entry.engine.adoptWorkingDirectory(cwd) else {
            return Self.resetRefusal
        }
        entry.lastCwd = cwd
        return nil
    }

    /// `path` equals or lies below one of `roots` (symlinks resolved, case-folded).
    nonisolated static func isInside(_ path: String, roots: [String]) -> Bool {
        let resolved = ShellSession.normalise(SandboxProfile.canonicalPath(path) ?? path)
        return roots.contains { root in
            let r = ShellSession.normalise(SandboxProfile.canonicalPath(root) ?? root)
            return resolved == r || resolved.hasPrefix(r == "/" ? "/" : r + "/")
        }
    }

    private func receiveChunk(runId: String, text: String) {
        guard let run = runs[runId] else { return }
        state.appendOutput(runId: runId, text: text)
        if run.epoch == epoch { enqueue(.output(runId: runId, text: text)) }
    }

    /// Reports a run that was refused before it reached the engine. Its cwd and
    /// PATH are the session's current ones (or a new session's, if none exists).
    private func refuse(runId: String, sessionId: String?, reason: String, payload: [String: Any]) {
        let entry = sessionId.flatMap { sessions[$0] }
        let home = (payload["home"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
        let basePath = (payload["base_path"] as? String).flatMap { $0.isEmpty || $0.contains("\0") ? nil : $0 }
        let result = ShellRunResult(exitCode: nil, durationMs: 0, cwd: entry?.lastCwd ?? home ?? "", timedOut: false,
                                    stopped: false, refused: reason, truncatedBytes: 0)
        DebugLogger.log("shell_run_refused", fields: ["run_id": runId])
        // M-4: never an empty path. With no session and no usable base_path the
        // backend's base PATH is any session's (it is one value); with none at
        // all `path` is left out, so the backend treats the PATH as unknown.
        let path = entry?.lastPath ?? basePath ?? sessions.values.first?.config.basePath
        finish(runId: runId, result: result, path: path, background: false, logPath: nil, epoch: epoch)
    }

    private func finish(runId: String, result: ShellRunResult, path: String?, background: Bool, logPath: String?,
                        epoch runEpoch: Int, carried: [String] = []) {
        runs[runId] = nil
        if !background || result.backgroundPid == nil || result.stopped || result.refused != nil {
            state.runFinished(runId: runId, exitCode: result.exitCode, durationMs: result.durationMs, cwd: result.cwd,
                          timedOut: result.timedOut, stopped: result.stopped, refused: result.refused,
                          // Ruling 85e: the drawer is streamed every byte (82c); `truncatedBytes` counts
                          // only what the model's head/tail capture left out, so it is not a drawer gap.
                          truncatedBytes: 0, signal: result.signal)
        }
        DebugLogger.log("shell_done", fields: [
            "run_id": runId, "exit_code": result.exitCode.map { String($0) } ?? "none",
            "duration_ms": String(result.durationMs), "output_chars": String(result.modelOutput.count),
            "refused": String(result.refused != nil), "stopped": String(result.stopped),
            "timed_out": String(result.timedOut),
        ])
        guard runEpoch == epoch else { return }   // that connection is gone
        var params = ShellWire.doneParams(runId: runId, result: result, path: path, background: background,
                                          logPath: logPath)
        params["carried"] = carried                 // Ruling 82e: names only
        enqueue(.done(runId: runId, params: params))
    }

    /// Stops a run (even one that hasn't reached the engine yet) or the
    /// background job it started.
    private func stop(runId: String) {
        if var run = runs[runId] {
            run.stopRequested = true
            runs[runId] = run
            let engine = run.engine
            // The engine remembers a stop for a run it hasn't started yet, and
            // kills a background job whose launch the stop just missed (M-1).
            Task { await engine.stop(runId: runId) }
            return
        }
        guard let entry = sessions.values.first(where: { $0.engine.backgroundJobs.job(runId: runId) != nil })
        else { return }
        let engine = entry.engine
        Task { [weak self] in
            await engine.stop(runId: runId)
            await self?.refreshJobs(entry)
        }
    }

    // MARK: Sessions

    /// The chat's session, created on its first run. `reset` is true when an
    /// existing session was replaced because its roots, home or base PATH changed.
    private func sessionEntry(for request: ShellRunPayload) -> (SessionEntry, reset: Bool) {
        let config = SessionConfig(sessionId: request.sessionId, allowedRoots: request.allowedRoots,
                                   home: request.home, basePath: request.basePath,
                                   hardDeniedWrites: request.hardDeniedWrites, writeRoots: request.writeRoots)
        var reset = false
        if let existing = sessions[request.sessionId] {
            if existing.config == config { return (existing, false) }
            // The owner's folders (or home / base PATH) changed: the old sandbox
            // must not outlive them. Start the chat's shell fresh; the done's
            // cwd and path tell the backend.
            DebugLogger.log("shell_session_reset", fields: ["session_id": request.sessionId])
            sessions[request.sessionId] = nil
            terminate(existing)
            // Its jobs die with it: tell the backend they ended.
            if existing.reportedJobs?.isEmpty == false {
                enqueue(.jobs(sessionId: request.sessionId, jobs: []))
            }
            updateDrawerJobs()
            reset = true
        }
        let entry = SessionEntry(config: config, engine: makeSession(config))
        sessions[request.sessionId] = entry
        return (entry, reset)
    }

    private func endSession(_ sessionId: String) {
        if let entry = sessions.removeValue(forKey: sessionId) { terminate(entry) }
        state.sessionEnded(sessionId: sessionId)
        updateDrawerJobs()
    }

    /// Kills the session's foreground run and every background job.
    private func terminate(_ entry: SessionEntry) {
        for (runId, run) in runs where run.engine === entry.engine {
            runs[runId]?.stopRequested = true
        }
        entry.jobs = []
        pendingTerminations += 1
        let engine = entry.engine
        Task { [weak self] in
            await engine.terminate()
            self?.pendingTerminations -= 1
        }
    }

    // MARK: Background jobs

    private func refreshJobs(_ entry: SessionEntry) async {
        let engine = entry.engine
        await engine.rotateJobLogs()                // M4
        let jobs = await Task.detached { engine.backgroundJobs.snapshot() }.value
        guard sessions[entry.config.sessionId] === entry else { return }   // ended meanwhile
        entry.jobs = jobs.filter(\.running)
        for job in jobs where !job.running {
            guard state.run(id: job.runId)?.isRunning == true else { continue }
            state.runFinished(runId: job.runId, exitCode: job.exitCode,
                              durationMs: Int((job.endedAt ?? Date()).timeIntervalSince(job.startedAt) * 1_000),
                              cwd: job.cwd, stopped: job.stopped, signal: job.signal)
        }
        if entry.reportedJobs != jobs {
            entry.reportedJobs = jobs
            enqueue(.jobs(sessionId: entry.config.sessionId, jobs: jobs))
        }
        updateDrawerJobs()
    }

    /// Polls while any session has a job: a job can end on its own at any time.
    private func ensureJobsPolling() {
        guard jobsPollTask == nil else { return }
        let interval = UInt64(jobsPollInterval * 1_000_000_000)
        jobsPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard let self else { return }
                let withJobs = self.sessions.values.filter { !$0.jobs.isEmpty }
                if withJobs.isEmpty {
                    self.jobsPollTask = nil
                    return
                }
                for entry in withJobs { await self.refreshJobs(entry) }
            }
        }
    }

    private func updateDrawerJobs() {
        let list = sessions.values.flatMap { entry in
            entry.jobs.map { ShellBackgroundJob(runId: $0.runId, sessionId: entry.config.sessionId,
                                                command: $0.command, startedAt: $0.startedAt) }
        }.sorted { ($0.startedAt ?? .distantPast, $0.runId) < ($1.startedAt ?? .distantPast, $1.runId) }
        state.backgroundJobs(list)
    }

    // MARK: Sending (one at a time, in order)

    private func enqueue(_ message: Outgoing) {
        switch message {
        case .output(let runId, let text):
            if let last = outbox.last, last.epoch == epoch, case .output(let lastRun, let lastText) = last.message,
               lastRun == runId, lastText.utf8.count + text.utf8.count <= Self.maxMergedChunkBytes {
                outbox[outbox.count - 1].message = .output(runId: runId, text: lastText + text)
            } else {
                outbox.append((message, epoch))
            }
        case .jobs(let sessionId, _):
            // Only the newest list of a session matters.
            outbox.removeAll {
                if case .jobs(let pending, _) = $0.message { return pending == sessionId }
                return false
            }
            outbox.append((message, epoch))
        case .done, .stop:
            outbox.append((message, epoch))
        }
        drainIfNeeded()
    }

    private func drainIfNeeded() {
        guard !draining, !outbox.isEmpty else { return }
        draining = true
        Task { [weak self] in
            while let self, !self.outbox.isEmpty {
                let next = self.outbox.removeFirst()
                guard next.epoch == self.epoch else { continue }
                await self.send(next.message)
            }
            self?.draining = false
        }
    }

    private func send(_ message: Outgoing) async {
        do {
            switch message {
            case .output(let runId, let text):
                let seq = (seqs[runId] ?? 0) + 1
                seqs[runId] = seq
                try await ipc.sendShellOutput(runId: runId, text: text, seq: seq)
            case .done(let runId, let params):
                seqs[runId] = nil
                try await ipc.sendShellDone(params)
            case .stop(let runId):
                try await ipc.sendShellStop(runId: runId)
            case .jobs(let sessionId, let jobs):
                try await ipc.sendShellJobs(sessionId: sessionId, jobs: jobs)
            }
        } catch {
            DebugLogger.log("shell_send_failed", fields: ["error": String(describing: type(of: error))])
        }
    }

    // MARK: Helpers

    private func remember(_ runId: String) -> Bool {
        guard seenRunIds.insert(runId).inserted else { return false }
        seenOrder.append(runId)
        if seenOrder.count > Self.rememberedRunIds {
            seenRunIds.remove(seenOrder.removeFirst())
        }
        return true
    }
}

// MARK: - shell.run payload

/// A validated `shell.run` payload (§2.1). Anything malformed is refused.
struct ShellRunPayload {
    struct Refusal: Error { let message: String }

    let sessionId: String
    let allowedRoots: [String]
    let home: String
    let basePath: String
    let hardDeniedWrites: [String]
    /// Slice B: a project's run writes only here (each inside `allowedRoots`); nil: everywhere
    /// in `allowedRoots`, as before. Reads and the cwd keep `allowedRoots`.
    let writeRoots: [String]?
    /// Informational: the cwd the backend classified against.
    let cwd: String?
    let run: ShellRunRequest


    static func parse(_ payload: [String: Any]) -> Result<ShellRunPayload, Refusal> {
        func refuse(_ message: String) -> Result<ShellRunPayload, Refusal> {
            .failure(Refusal(message: "The app refused this run: \(message). Nothing was run."))
        }
        func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") && !path.contains("\0") }
        /// A missing or null flag is false; anything but a JSON boolean is invalid (nil).
        func flag(_ key: String) -> Bool? {
            switch payload[key] {
            case nil, is NSNull: return false
            case let value as Bool: return value
            default: return nil
            }
        }

        guard let runId = payload["run_id"] as? String, !runId.isEmpty else { return refuse("no run_id") }
        guard let sessionId = payload["session_id"] as? String, !sessionId.isEmpty, !sessionId.contains("\0")
        else { return refuse("invalid session_id") }
        guard let command = payload["command"] as? String else { return refuse("invalid command") }
        guard let roots = payload["allowed_roots"] as? [String], roots.allSatisfy(isAbsolute)
        else { return refuse("invalid allowed_roots") }
        let writeRoots: [String]?
        switch payload["write_roots"] {
        case nil: writeRoots = nil
        // Only ever narrows: each write root is an existing folder, spelled plainly, that is
        // one of the allowed roots or inside one; kept as its canonical path, which the
        // sandbox then uses verbatim (never resolved again, so a swap can't widen it).
        case let value as [String] where value.count <= 64:
            var resolved: [String] = []
            for path in value {
                guard isAbsolute(path), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                      let real = SandboxProfile.canonicalPath(path), Self.isFolder(real),
                      ShellIPCHandler.isInside(real, roots: roots) else {
                    return refuse("invalid write_roots (each must be an existing folder inside allowed_roots)")
                }
                resolved.append(real)
            }
            writeRoots = resolved
        default: return refuse("invalid write_roots (each must be an existing folder inside allowed_roots)")
        }
        guard let hardDenied = ShellWire.hardDeniedWrites(payload["hard_denied_writes"])
        else { return refuse("missing or invalid backend install protection; update the backend") }
        guard let home = payload["home"] as? String, isAbsolute(home) else { return refuse("invalid home") }
        guard let basePath = payload["base_path"] as? String, !basePath.isEmpty, !basePath.contains("\0")
        else { return refuse("invalid base_path") }
        let timeout: Double
        switch payload["timeout_s"] {
        case let value as Int: timeout = Double(value)
        case let value as Double: timeout = value
        default: return refuse("invalid timeout_s")
        }
        guard timeout.isFinite, (1...1800).contains(timeout) else { return refuse("timeout_s out of range") }
        guard let background = flag("background"), let allowNetwork = flag("allow_network"),
              let allowOpen = flag("allow_open"), let privileged = flag("privileged")
        else { return refuse("invalid flag") }
        let extraPaths: [String]
        switch payload["extra_write_paths"] {
        case nil, is NSNull: extraPaths = []
        case let value as [String] where value.allSatisfy(isAbsolute): extraPaths = value
        default: return refuse("invalid extra_write_paths")
        }
        let argv: [String]
        switch payload["privileged_argv"] {
        case nil, is NSNull: argv = []
        case let value as [String]: argv = value
        default: return refuse("invalid privileged_argv")
        }
        let gitArgv: [String]
        switch payload["git_argv"] {
        case nil, is NSNull: gitArgv = []
        case let value as [String] where value.count <= 16: gitArgv = value
        default: return refuse("invalid git_argv")
        }
        if !gitArgv.isEmpty, privileged || background { return refuse("a git_argv run can't be privileged or background") }
        let env: [String: String]
        switch payload["env_overrides"] {
        case nil, is NSNull: env = [:]
        case let value as [String: String] where value.allSatisfy(isAllowedOverride): env = value
        default:
            return refuse("env_overrides may only set git hardening and bound proxy variables ("
                          + allowedEnvOverrides.sorted().joined(separator: ", ")
                          + ") to short single-line values")
        }
        guard privileged == !argv.isEmpty else { return refuse("privileged and privileged_argv disagree") }
        if privileged {
            if let problem = privilegedProblem(argv) { return refuse(problem) }
            if background { return refuse("a privileged run can't be a background job") }
            if !env.isEmpty { return refuse("a privileged run can't take env_overrides") }
        }

        let proxyPort: Int?
        if let raw = payload["network_proxy_port"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = raw as? Int, (1...65535).contains(value) else { return refuse("invalid network_proxy_port") }
            proxyPort = value
        } else { proxyPort = nil }
        guard ShellNetworkScope.valid(port: proxyPort, environment: env, network: allowNetwork, privileged: privileged, allowOpen: allowOpen)
        else { return refuse(ShellNetworkScope.refusal) }
        var run = ShellRunRequest(runId: runId, command: command, timeout: timeout,
                                  extraWritePaths: extraPaths.map { URL(fileURLWithPath: $0) },
                                  allowNetwork: allowNetwork, background: background)
        switch payload["log_read_job_id"] {
        case nil: break
        case let id as String where !id.isEmpty && id.utf8.count <= 200:
            run.logReadJobId = id
        default: return refuse("invalid log_read_job_id")
        }
        run.allowOpen = allowOpen
        run.privilegedArgv = argv
        run.envOverrides = env
        run.networkProxyPort = proxyPort
        run.gitArgv = gitArgv
        run.sharedTextRule = true      // Ruling 82a: the backend carded it under the same rule
        switch payload["vm"] {
        case nil: break
        case let flag as Bool: run.vm = flag
        case let mode as String where mode == "edit":
            guard let edit = ShellWire.vmWorkspace(payload["vm_workspace"]) else {
                return refuse("invalid vm_workspace")
            }
            run.vm = true
            run.vmEdit = edit
        default: return refuse("invalid vm")
        }
        if let rawTickets = payload["mac_tickets"] {
            guard run.vm, let list = rawTickets as? [[String: Any]], list.count <= 64,
                  let tickets = try? list.map({ try JSONSerialization.data(withJSONObject: $0) }) else {
                return refuse("invalid mac_tickets")
            }
            run.macTickets = tickets
        }
        switch payload["vm_install"] {
        case nil: break
        case let install as Bool where run.vm && run.vmEdit == nil: run.vmInstall = install
        default: return refuse("invalid vm_install")
        }
        switch payload["visible_roots"] {
        case nil: break
        // Slice C: like write_roots, only ever narrows (plain paths inside allowed_roots).
        case let value as [String] where value.count <= 64 && value.allSatisfy({
            isAbsolute($0) && !$0.split(separator: "/").contains { $0 == "." || $0 == ".." }
                && ShellIPCHandler.isInside($0, roots: roots) }):
            run.visibleRoots = value
        default: return refuse("invalid visible_roots (each must be inside allowed_roots)")
        }
        if let rawProxy = payload["vm_proxy"] {
            guard run.vm, let proxy = ShellWire.vmProxy(rawProxy) else { return refuse("invalid vm_proxy") }
            run.vmProxy = proxy
        }
        return .success(ShellRunPayload(sessionId: sessionId, allowedRoots: roots, home: home, basePath: basePath,
                                        hardDeniedWrites: hardDenied, writeRoots: writeRoots,
                                        cwd: payload["cwd"] as? String, run: run))
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// M-3: the only `env_overrides` keys the backend sends: its git hardening
    /// set (`classifier._GIT_HARDENING_ENV`). Anything else fails closed, so a
    /// backend bug can never override the hardened base (`BASH_ENV`, `PATH`, …).
    static let allowedEnvOverrides: Set<String> = Set([
        "GIT_NO_LAZY_FETCH", "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS",
    ]).union(ShellNetworkScope.keys)
    static let maxEnvOverrideBytes = 4096

    static func isAllowedOverride(_ entry: (key: String, value: String)) -> Bool {
        allowedEnvOverrides.contains(entry.key) && entry.value.utf8.count <= maxEnvOverrideBytes
            && !entry.value.contains(where: { $0 == "\0" || $0.isNewline })
    }

    /// Nil when `argv` is `["sudo", "-k", program, args…]` with a plain program
    /// and no element carrying shell syntax or a control character.
    static func privilegedProblem(_ argv: [String]) -> String? {
        guard argv.count >= 3, argv[0] == "sudo", argv[1] == "-k" else {
            return "a privileged run must be [\"sudo\", \"-k\", program, …]"
        }
        // Ruling 82a: the backend's `sudo_argv` rule (no shell syntax, tab or line break)
        // plus the shared command-text rule, so an approved sudo is never refused here.
        for element in argv {
            if let problem = ShellCommandText.sudoElementProblem(element) { return problem }
        }
        let program = argv[2]
        if program.isEmpty || program.hasPrefix("-") { return "a privileged run can't pass sudo options" }
        if let eq = program.firstIndex(of: "="), isEnvName(String(program[..<eq])) {
            return "a privileged run can't set variables"
        }
        return nil
    }

    static func isEnvName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic)
        else { return false }
        return name.unicodeScalars.allSatisfy {
            $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)))
        }
    }
}
#endif
