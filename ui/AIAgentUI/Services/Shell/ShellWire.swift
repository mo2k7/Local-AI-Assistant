import Foundation

/// What the app reports in `device.register` `capabilities` for the shell tool
/// (docs/shell-protocol.md §1).
enum ShellCapabilities {
    static let shell = "shell"
    static let installProtection = "shell.install_protection.v1"
    /// The sandbox keeps a run's writes to its `write_roots` (a project's own folders).
    static let writeRoots = "shell.write_roots.v1"
    static let sudoTouchID = "shell.sudo_touch_id"
    static let sudoLocalPath = "/etc/pam.d/sudo_local"

    /// `shell`, plus `shell.sudo_touch_id` when `sudo_local` enables
    /// `pam_tid.so`. Read on every registration, so setting up Touch ID for
    /// sudo takes effect on the next connect. `readFile` is a test seam.
    static func current(readFile: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) })
        -> [String] {
        var names = [shell, installProtection, writeRoots]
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
        "cwd", "git_argv", "hard_denied_writes", "log_read_job_id", "network_proxy_port", "vm",
        "vm_workspace", "vm_proxy", "vm_install", "mac_tickets", "write_roots", "visible_roots",
    ]

    /// `vm_proxy {port, user, password}`: the run's egress proxy on the host; nil if malformed.
    static func vmProxy(_ raw: Any?) -> VMProxySpec? {
        guard let object = raw as? [String: Any], let port = (object["port"] as? NSNumber)?.intValue,
              (1...65_535).contains(port), let user = object["user"] as? String,
              let password = object["password"] as? String,
              (1...16).contains(user.count), user.allSatisfy({ $0.isASCII && $0.isLowercase }),
              (16...128).contains(password.count),
              password.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return VMProxySpec(port: UInt16(port), user: user, password: password)
    }

    /// `vm_workspace {id, refresh: [{root, paths}]}` for a `vm: "edit"` run; nil if malformed.
    static func vmWorkspace(_ raw: Any?) -> VMEditRequest? {
        guard let object = raw as? [String: Any], let id = object["id"] as? String,
              ClonedWorkspace.isValidID(id) else { return nil }
        var refresh: [String: [String]] = [:]
        var fresh: Set<String> = []
        var total = 0
        for entry in (object["refresh"] as? [Any]) ?? [] {
            guard let item = entry as? [String: Any], let root = item["root"] as? String, root.hasPrefix("/"),
                  !root.contains("\0"), let paths = item["paths"] as? [String],
                  paths.allSatisfy(ClonedWorkspace.isPlainRelative) else { return nil }
            switch item["fresh"] {
            case nil: break
            case let flag as Bool: if flag { fresh.insert(root) }  // a baseline taken just now
            default: return nil
            }
            total += paths.count
            guard total <= 10_000 else { return nil }
            refresh[root, default: []] += paths
        }
        var roots: [String]? = nil
        if let raw = object["roots"] {
            guard let list = raw as? [String], !list.isEmpty, list.count <= 64,
                  list.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else { return nil }
            roots = list
        }
        let required = object["required"] as? Bool ?? false
        let held = object["held"] as? Bool ?? false
        return VMEditRequest(workspaceId: id, refresh: refresh, roots: roots, required: required,
                             held: held, fresh: fresh)
    }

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
        if result.modelOutputHasGaps { params["output_has_gaps"] = true }
        if result.modelOutputOmittedBytes > 0 { params["output_omitted_bytes"] = result.modelOutputOmittedBytes }
        // Ruling 76g: the signal that ended a timed-out or stopped run (e.g. 15 or 9).
        if let signal = result.signal, result.timedOut || result.stopped || result.backgroundExited {
            params["signal"] = Int(signal)
        }
        let hint = [result.hint, result.notice].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !hint.isEmpty { params["hint"] = hint }
        if result.gitQuarantined > 0 { params["git_quarantined"] = result.gitQuarantined }   // Ruling 77e
        // Clone-and-land: present only when the edit ran in the VM (absent: the host engine
        // ran it and wrote the folders itself, so there is nothing to land).
        if result.vmEditRan {
            params["vm_changes"] = result.vmChanges.compactMap { change -> [String: Any]? in
                guard result.vmClones.indices.contains(change.root) else { return nil }
                return change.wire(rootPath: result.vmClones[change.root].real)
            }
            params["vm_clones"] = result.vmClones.map { ["root": $0.real, "clone": $0.clone] }
            if result.vmChangesOverflow { params["vm_changes_overflow"] = true }
        }
        if background {
            if let pid = result.backgroundPid { params["background_pid"] = Int(pid) }
            if result.backgroundExited { params["background_exited"] = true }
            // Ruling 82f: always, so the model can read a failed job's log.
            if let path = logPath ?? result.logPath { params["log_path"] = path }
            if let rawDevice = result.logDevice, let rawInode = result.logInode,
               let device = Int(exactly: rawDevice), let inode = Int(exactly: rawInode) {
                params["log_device"] = device
                params["log_inode"] = inode
            }
        }
        return params
    }

    /// `shell.stop {run_id}`: the owner pressed Stop (informational).
    static func stopParams(runId: String) -> [String: Any] { ["run_id": runId] }

    /// Live jobs and bounded recent completions, including real waitpid status.
    static func jobsParams(sessionId: String, jobs: [BackgroundJobs.Job]) -> [String: Any] {
        ["session_id": sessionId, "jobs": jobs.map { job in
            ["run_id": job.runId, "running": job.running,
             "exit_code": job.exitCode.map { Int($0) as Any } ?? NSNull(),
             "signal": job.signal.map { Int($0) as Any } ?? NSNull()] as [String: Any]
        }]
    }
}
#endif
