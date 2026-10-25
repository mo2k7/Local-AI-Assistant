import Foundation

/// What the app reports in `device.register` `capabilities` for the shell tool
/// (docs/shell-protocol.md §1).
enum ShellCapabilities {
    static let shell = "shell"
    static let installProtection = "shell.install_protection.v1"
    static let sudoTouchID = "shell.sudo_touch_id"
    static let sudoLocalPath = "/etc/pam.d/sudo_local"

    /// `shell`, plus `shell.sudo_touch_id` when `sudo_local` enables
    /// `pam_tid.so`. Read on every registration, so setting up Touch ID for
    /// sudo takes effect on the next connect. `readFile` is a test seam.
    static func current(readFile: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) })
        -> [String] {
        var names = [shell, installProtection]
        if let text = readFile(sudoLocalPath), sudoLocalEnablesTouchID(text) { names.append(sudoTouchID) }
        return names
    }

    /// True when a non-comment `auth` line loads `pam_tid.so` (any path or
    /// version suffix, e.g. `/usr/lib/pam/pam_tid.so.2`). The shipped template's
    /// `#auth … pam_tid.so` does not count.
    static func sudoLocalEnablesTouchID(_ text: String) -> Bool {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard words.first == "auth" else { continue }
            for word in words.dropFirst() {
                let module = word.split(separator: "/").last.map(String.init) ?? String(word)
                if module == "pam_tid.so" || module.hasPrefix("pam_tid.so.") { return true }
            }
        }
        return false
    }
}

#if os(macOS)
/// The JSON params of the app → backend shell RPCs (docs/shell-protocol.md §3).
/// Values are JSON-ready (`Int`, `String`, `Bool`, `NSNull`, arrays and
/// dictionaries of those) for `AnyCodable`.
enum ShellWire {
    /// The `shell.run` payload fields the app reads (§2.1).
    static let runFields: Set<String> = [
        "run_id", "session_id", "command", "timeout_s", "background", "extra_write_paths", "allow_network",
        "allow_open", "privileged", "privileged_argv", "env_overrides", "base_path", "allowed_roots", "home",
        "cwd", "git_argv", "hard_denied_writes",
    ]

    /// Host-owned A-17 policy. A missing policy must never enable an older sandbox.
    static func hardDeniedWrites(_ raw: Any?) -> [String]? {
        guard let paths = raw as? [String], !paths.isEmpty, paths.count <= 32,
              paths.allSatisfy({ path in
                  path.hasPrefix("/") && !path.contains("\0") && path.utf8.count <= 4096
                      && URL(fileURLWithPath: path).standardizedFileURL.path != "/"
              }) else { return nil }
        return paths
    }

    /// `shell.output {run_id, text, seq}`: one redacted drawer chunk.
    static func outputParams(runId: String, text: String, seq: Int) -> [String: Any] {
        ["run_id": runId, "text": text, "seq": seq]
    }

    /// `shell.done`. `output` is the engine's model text (Ruling 62h), never the
    /// drawer stream; `path` is the PATH the session's next command uses (left
    /// out, never empty, when none is known: the backend then treats it as
    /// unknown). A
    /// background run has no exit status of its own (the engine's is the
    /// launching shell's). A recovery `notice` rides on `hint`.
    static func doneParams(runId: String, result: ShellRunResult, path: String?, background: Bool,
                           logPath: String?) -> [String: Any] {
        // Ruling 82f: a background run reports an exit code only when its job had already
        // exited (the job's own code); a started job has none of its own yet.
        let exitCode = background && !result.backgroundExited ? nil : result.exitCode
        var params: [String: Any] = [
            "run_id": runId,
            "exit_code": exitCode.map { Int($0) as Any } ?? NSNull(),
            "duration_ms": max(result.durationMs, 0),
            "cwd": result.cwd,
            "timed_out": result.timedOut,
            "stopped": result.stopped,
            "refused": result.refused.map { $0 as Any } ?? NSNull(),
            "truncated_bytes": max(result.truncatedBytes, 0),
            "output": result.modelOutput,
            "output_truncated_bytes": max(result.modelOutputTruncatedBytes, 0),
        ]
        if let path, !path.isEmpty { params["path"] = path }
        // Ruling 76g: the signal that ended a timed-out or stopped run (e.g. 15 or 9).
        if let signal = result.signal, result.timedOut || result.stopped { params["signal"] = Int(signal) }
        let hint = [result.hint, result.notice].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !hint.isEmpty { params["hint"] = hint }
        if result.gitQuarantined > 0 { params["git_quarantined"] = result.gitQuarantined }   // Ruling 77e
        if background {
            if let pid = result.backgroundPid { params["background_pid"] = Int(pid) }
            if result.backgroundExited { params["background_exited"] = true }
            // Ruling 82f: always, so the model can read a failed job's log.
            if let path = logPath ?? result.logPath { params["log_path"] = path }
        }
        return params
    }

    /// `shell.stop {run_id}`: the owner pressed Stop (informational).
    static func stopParams(runId: String) -> [String: Any] { ["run_id": runId] }

    /// `shell.jobs {session_id, jobs}`: the session's complete list of live
    /// background jobs, then (Ruling 82f) each job that ended since the last list, once,
    /// with `running: false` and its exit code (`ShellJobLedger`).
    static func jobsParams(sessionId: String, runningRunIds: [String]) -> [String: Any] {
        let running = runningRunIds.map { ["run_id": $0, "running": true] as [String: Any] }
        let ended = ShellJobLedger.shared.take(sessionId: sessionId).filter { !runningRunIds.contains($0.runId) }.map {
            ["run_id": $0.runId, "running": false, "exit_code": $0.exitCode.map { Int($0) as Any } ?? NSNull()]
                as [String: Any]
        }
        return ["session_id": sessionId, "jobs": running + ended]
    }
}

/// Ruling 82f: background jobs that ended, with their exit codes, waiting for the next
/// `shell.jobs` of their session (bounded; the oldest are dropped).
final class ShellJobLedger: @unchecked Sendable {
    static let shared = ShellJobLedger()
    static let limit = 256

    struct Ended: Equatable { let runId: String; let exitCode: Int32? }

    private let lock = NSLock()
    private var ended: [(sessionId: String, job: Ended)] = []

    func record(sessionId: String, runId: String, exitCode: Int32?) {
        lock.withLock {
            ended.removeAll { $0.job.runId == runId }
            ended.append((sessionId, Ended(runId: runId, exitCode: exitCode)))
            if ended.count > Self.limit { ended.removeFirst(ended.count - Self.limit) }
        }
    }

    func take(sessionId: String) -> [Ended] {
        lock.withLock {
            let mine = ended.filter { $0.sessionId == sessionId }.map(\.job)
            ended.removeAll { $0.sessionId == sessionId }
            return mine
        }
    }
}
#endif
