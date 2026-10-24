#if os(macOS)
import Foundation

/// One approved `run_shell` as the executor hands it over (S7).
struct LiveShellRun: Sendable, Equatable {
    /// The exact command the owner approved (the latch already matched it).
    let command: String
    /// The act's `shell` object: the chat shell's sandbox. nil: missing or invalid.
    let sandbox: ComputerUseShell.Sandbox?
    /// The rights the owner approved with the command (R75); `.none` is the
    /// default sandbox.
    var rights: ShellRunRights = .none
    /// The 60 s cap, or the time left until the act's expiry (Ruling 111).
    let timeout: TimeInterval
}

/// How a `run_shell` ended: `error` is nil on exit status 0, else a sentence for
/// the model; `output` is the run's model text (`ShellRunResult.modelOutput`),
/// nil when nothing ran.
struct LiveShellOutcome: Sendable, Equatable {
    var error: String?
    var output: String?
    /// How the run ended in the engine (`act_result.shell`); nil when it never
    /// reached it.
    var report: ShellRunReport?

    static let ok = LiveShellOutcome(error: nil, output: "")
    static func failed(_ error: String, output: String? = nil, report: ShellRunReport? = nil) -> LiveShellOutcome {
        LiveShellOutcome(error: error, output: output, report: report)
    }
}

/// `computer.act_result.shell` (protocol C19): how a run that reached the shell
/// engine ended. Numbers only (and the shell's folder afterwards, which the
/// backend classifies the next command from); never output or the command.
struct ShellRunReport: Sendable, Equatable {
    let cwd: String
    let exitCode: Int32?
    let signal: Int32?
    let durationMs: Int
    let truncatedBytes: Int
    let timedOut: Bool
    let stopped: Bool
    /// False when the engine refused the run before spawning anything (M7).
    let ran: Bool
    /// Ruling 77e: new `.git` folders moved aside after the run.
    let gitQuarantined: Int

    init(_ result: ShellRunResult) {
        cwd = result.cwd
        exitCode = result.exitCode
        signal = result.signal
        durationMs = max(result.durationMs, 0)
        truncatedBytes = max(result.truncatedBytes, 0) + max(result.modelOutputTruncatedBytes, 0)
        timedOut = result.timedOut
        stopped = result.stopped
        ran = result.refused == nil || result.refused == ShellSession.promptRefusal
        gitQuarantined = result.gitQuarantined
    }

    var wirePayload: [String: Any] {
        ["cwd": cwd, "exit_code": exitCode.map { Int($0) as Any } ?? NSNull(),
         "signal": signal.map { Int($0) as Any } ?? NSNull(), "duration_ms": durationMs,
         "truncated_bytes": truncatedBytes, "timed_out": timedOut, "stopped": stopped, "ran": ran,
         "git_quarantined": gitQuarantined]
    }
}

/// Computer use's shell (S7): every approved `run_shell` runs in the chat
/// shell's engine (`ShellSession`), one session per computer-use session, so a
/// command gets the same sandbox profile and checks as a chat command: a fresh
/// `bash` under `sandbox-exec`, writes only inside the backend's
/// `allowed_roots`, no network, TCC disclaimed, process group killed on
/// timeout or stop. Its `cd` and exports carry over to the next `run_shell` of
/// the same task.
///
/// The session is created on the first run of a computer-use session, from the
/// act's `shell` object (the values a chat `shell.run` carries), and ended by
/// `endSession()` (the agent calls it on every stop: done, error, Stop, the
/// kill switch, a disconnect, a new task), which kills its process groups and
/// any job and refuses later runs on it. Nothing here logs a command or its
/// output. The owner's approval (guard card, Touch ID, the exact-bytes latch)
/// is checked by the executor BEFORE anything reaches this type.
final class ComputerUseShell: @unchecked Sendable {
    static let shared = ComputerUseShell()

    /// The chat shell's sandbox configuration (`act.shell`, protocol C19).
    struct Sandbox: Sendable, Equatable {
        let allowedRoots: [String]
        let home: String
        let basePath: String
        let hardDeniedWrites: [String]

        /// nil unless `raw` is `{allowed_roots: [absolute path], home: absolute
        /// path, base_path: non-empty string}` with no NUL anywhere (the same
        /// checks as a chat `shell.run`).
        static func parse(_ raw: Any?) -> Sandbox? {
            guard let object = raw as? [String: Any] else { return nil }
            func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") && !path.contains("\0") }
            guard let roots = object["allowed_roots"] as? [String], roots.allSatisfy(isAbsolute),
                  let hardDenied = ShellWire.hardDeniedWrites(object["hard_denied_writes"]),
                  let home = object["home"] as? String, isAbsolute(home),
                  let basePath = object["base_path"] as? String, !basePath.isEmpty, !basePath.contains("\0")
            else { return nil }
            return Sandbox(allowedRoots: roots, home: home, basePath: basePath, hardDeniedWrites: hardDenied)
        }
    }

    typealias Factory = @Sendable (_ sessionId: String, Sandbox) -> any ShellEngineSession

    /// The production engine: the chat shell's sandboxed `ShellSession`.
    static let production: Factory = { sessionId, sandbox in
        ShellSession(sessionId: sessionId,
                     allowedRoots: sandbox.allowedRoots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                     home: URL(fileURLWithPath: sandbox.home, isDirectory: true), path: sandbox.basePath,
                     hardDeniedWrites: sandbox.hardDeniedWrites.map { URL(fileURLWithPath: $0) })
    }

    static let noSandboxError = "shell commands are unavailable: the backend sent no sandbox for this command; "
        + "nothing was run."
    static let stoppedBeforeStartError = "The command was stopped before it started."
    static let promptError = "The command stopped at an interactive prompt (a password or confirmation) and was "
        + "stopped. Commands must not wait for input."

    private let lock = NSLock()
    private let makeSession: Factory
    private let haltPollNanoseconds: UInt64
    private var sessionId = ComputerUseShell.newSessionId()
    private var current: (sandbox: Sandbox, engine: any ShellEngineSession)?

    init(makeSession: @escaping Factory = ComputerUseShell.production, haltPollMs: UInt64 = 50) {
        self.makeSession = makeSession
        haltPollNanoseconds = max(haltPollMs, 1) * 1_000_000
    }

    private static func newSessionId() -> String { "computer-use-\(UUID().uuidString)" }

    /// The computer-use session the next run belongs to (tests).
    var currentSessionId: String { lock.withLock { sessionId } }

    /// Whether a shell session is open (tests).
    var hasSession: Bool { lock.withLock { current != nil } }

    /// Runs `run` in this computer-use session's shell. Never logs the command
    /// or its output.
    func run(_ run: LiveShellRun, isHalted: @escaping @Sendable () -> Bool) async -> LiveShellOutcome {
        guard let sandbox = run.sandbox else { return .failed(Self.noSandboxError) }
        if Task.isCancelled || isHalted() { return .failed(Self.stoppedBeforeStartError) }
        let engine = session(for: sandbox)
        let runId = "cu-shell-\(UUID().uuidString)"
        // The owner's halt (Stop / pause / the kill switch / the act's expiry)
        // stops the run even if this task is not cancelled.
        let pollNs = haltPollNanoseconds
        let watcher = Task.detached {
            while !Task.isCancelled {
                if isHalted() { await engine.stop(runId: runId); return }
                try? await Task.sleep(nanoseconds: pollNs)
            }
        }
        defer { watcher.cancel() }
        // R75: the approved rights, for this one run. Any of them makes it an
        // elevated run (R28: the fixed base env + the validated cwd, never the
        // carried exports); the engine validates each path (I7) or refuses.
        var request = ShellRunRequest(runId: runId, command: run.command, timeout: run.timeout,
                                      extraWritePaths: run.rights.extraWritePaths.map { URL(fileURLWithPath: $0) },
                                      allowNetwork: run.rights.network, background: false)
        request.allowOpen = run.rights.allowOpen
        request.gitArgv = run.rights.gitArgv          // Ruling 77f
        let result = await engine.run(request) { _ in }   // no drawer stream: the model text is the result
        return Self.outcome(result, timeout: run.timeout)
    }

    /// The session's engine for `sandbox`: created on first use; replaced (the
    /// old one terminated) when the backend's sandbox changed mid-task.
    private func session(for sandbox: Sandbox) -> any ShellEngineSession {
        let (engine, replaced): (any ShellEngineSession, (any ShellEngineSession)?) = lock.withLock {
            if let current, current.sandbox == sandbox { return (current.engine, nil) }
            let old = current?.engine
            let fresh = makeSession(sessionId, sandbox)
            current = (sandbox, fresh)
            return (fresh, old)
        }
        if let replaced { Task.detached { await replaced.terminate() } }
        return engine
    }

    /// Ends this computer-use session's shell: its run and every process group
    /// are killed and later runs on it are refused. The next run starts a new
    /// session (a new id). Returns once the engine is terminated.
    @discardableResult
    func endSession() -> Task<Void, Never> {
        let ended: (any ShellEngineSession)? = lock.withLock {
            let engine = current?.engine
            current = nil
            sessionId = Self.newSessionId()
            return engine
        }
        return Task.detached { await ended?.terminate() }
    }

    /// The executor's view of a finished run.
    static func outcome(_ result: ShellRunResult, timeout: TimeInterval) -> LiveShellOutcome {
        let output = result.modelOutput
        let report = ShellRunReport(result)
        if let refused = result.refused {
            // A prompt is detected while the command runs; anything else was
            // refused before it ran (nothing to show).
            return refused == ShellSession.promptRefusal
                ? .failed(promptError, output: output, report: report)
                : .failed(refused, report: report)
        }
        if result.timedOut {
            return .failed("The command did not finish within \(Int(timeout.rounded())) seconds and was stopped.",
                           output: output, report: report)
        }
        if result.stopped { return .failed("The command was stopped.", output: output, report: report) }
        if result.gitQuarantined > 0 {   // Ruling 77e: never "done" with an unsafe repository
            return .failed("The command ran, but " + (result.notice ?? "a new repository was unsafe and was moved aside."),
                           output: output, report: report)
        }
        if let code = result.exitCode {
            if code == 0 { return LiveShellOutcome(error: nil, output: output, report: report) }
            let hint = result.hint.map { " " + $0 } ?? ""
            return .failed("The command exited with status \(code).\(hint)", output: output, report: report)
        }
        return .failed("The command was terminated by a signal.", output: output, report: report)
    }
}
#endif
