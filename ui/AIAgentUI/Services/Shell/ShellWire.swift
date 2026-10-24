import Foundation

/// What the app reports in `device.register` `capabilities` for the shell tool
/// (docs/shell-protocol.md §1).
enum ShellCapabilities {
    static let shell = "shell"
    static let sudoTouchID = "shell.sudo_touch_id"
    static let sudoLocalPath = "/etc/pam.d/sudo_local"

    /// `shell`, plus `shell.sudo_touch_id` when `sudo_local` enables
    /// `pam_tid.so`. Read on every registration, so setting up Touch ID for
    /// sudo takes effect on the next connect. `readFile` is a test seam.
    static func current(readFile: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) })
        -> [String] {
        var names = [shell]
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
        "cwd", "git_argv",
    ]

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
        var params: [String: Any] = [
            "run_id": runId,
            "exit_code": background ? NSNull() : (result.exitCode.map { Int($0) as Any } ?? NSNull()),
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
        if result.modelOutputHasGaps { params["output_has_gaps"] = true }
        if result.modelOutputOmittedBytes > 0 { params["output_omitted_bytes"] = result.modelOutputOmittedBytes }
        let hint = [result.hint, result.notice].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !hint.isEmpty { params["hint"] = hint }
        if result.gitQuarantined > 0 { params["git_quarantined"] = result.gitQuarantined }   // Ruling 77e
        if background, let pid = result.backgroundPid {
            params["background_pid"] = Int(pid)
            if let logPath { params["log_path"] = logPath }
        }
        return params
    }

    /// `shell.stop {run_id}`: the owner pressed Stop (informational).
    static func stopParams(runId: String) -> [String: Any] { ["run_id": runId] }

    /// `shell.jobs {session_id, jobs}`: the session's complete list of live
    /// background jobs. A job that ended is simply no longer listed.
    static func jobsParams(sessionId: String, runningRunIds: [String]) -> [String: Any] {
        ["session_id": sessionId, "jobs": runningRunIds.map { ["run_id": $0, "running": true] as [String: Any] }]
    }
}
#endif
