#if os(macOS)
import Darwin
import Foundation

struct ShellRunRequest: Sendable {
    let runId: String
    let command: String
    let timeout: TimeInterval
    let extraWritePaths: [URL]
    let allowNetwork: Bool
    let background: Bool
    /// Wire `allow_open`: re-allows LaunchServices for this one run (`open`).
    var allowOpen: Bool = false
    /// Wire `privileged`: a one-shot `sudo -k …` run OUTSIDE the sandbox, so
    /// pam_tid / sudo can authenticate (Ruling 26). Not the persistent session.
    var privileged: Bool = false
}

struct ShellRunResult: Sendable, Equatable {
    let exitCode: Int32?
    let durationMs: Int
    let cwd: String
    let timedOut: Bool
    let stopped: Bool
    let refused: String?
    let truncatedBytes: Int
    /// Set when a failure looks like macOS privacy protection (TCC) on
    /// Desktop, Documents, Downloads or iCloud Drive.
    var hint: String? = nil
    /// The background job's pid (= its process group) for `background` runs.
    var backgroundPid: Int32? = nil
}

/// One chat's persistent shell: `/bin/bash` on a PTY under `sandbox-exec`.
///
/// - The default sandbox allows every read, writes only inside
///   `allowedRoots`, the session's `$TMPDIR` and the terminal devices, denies
///   the owner's sensitive home paths (top-level dotfiles, `~/.ssh`,
///   `~/.config`, `~/Library`) even inside the roots, and denies network.
/// - A run with `extraWritePaths` or `allowNetwork` gets its own shell under
///   an extended profile, for that one run. The default shell's cwd and
///   exported variables are carried into it (minus variables that would let a
///   default-sandbox command plant code in the elevated run: PATH is reset to
///   the session's own, BASH_ENV, DYLD_* and the like are dropped), and the
///   run's changes are carried back.
/// - The environment is exactly PATH, HOME, TMPDIR, LANG and TERM=dumb.
/// - Output to the UI is capped at `outputCap` bytes per run (the rest is
///   counted) and redacted with `ShellRedactor`.
/// - A timeout or Stop sends SIGTERM to the shell's group and to descendants
///   that left it, SIGKILL after `graceSeconds`, then a fresh shell starts in
///   the same cwd.
/// - A password or confirmation prompt left waiting stops the run.
/// - Background runs lead their own process group and are tracked in
///   `backgroundJobs`; `terminate()` kills them all.
///
/// Known gap: a process that double-forks (its parent exits) is re-parented
/// to launchd and escapes the kill; it stays inside the sandbox.
actor ShellSession {
    nonisolated let sessionId: String
    nonisolated let backgroundJobs = BackgroundJobs()

    static let promptRefusal = "Interactive prompt detected"
    static let tccHintText = "macOS privacy protection may be blocking the shell from Desktop, Documents, "
        + "Downloads or iCloud Drive. The shell runs without this app's permissions; allow access for bash "
        + "in System Settings > Privacy & Security, or work in another folder."
    static let maxTimeout: TimeInterval = 30 * 60

    private let allowedRoots: [URL]
    private let home: URL
    private let basePath: String
    private let graceSeconds: TimeInterval
    private let outputCap: Int
    private let disclaim: DisclaimedSpawn.Disclaim
    /// Test seam (Ruling 26): rewrites a privileged command just before it is
    /// run, NOT before the `sudo -k ` gate. Tests strip the prefix so the child
    /// runs a harmless stand-in instead of real sudo. Identity in production.
    private let privilegedCommandTransform: @Sendable (String) -> String
    private let sessionDir: URL
    private let controlDir: URL
    private let tempDir: URL
    private let externalDiffScript: URL

    private var shell: ShellProcess?
    private var lastCwd: String
    private var activeRunId: String?
    private var active: (runId: String, process: ShellProcess, collector: RunCollector)?
    private var stopRequested = false
    private var terminated = false

    init(sessionId: String, allowedRoots: [URL], home: URL, path: String,
         tempRoot: URL = FileManager.default.temporaryDirectory, graceSeconds: TimeInterval = 2,
         outputCap: Int = 1_048_576, disclaim: @escaping DisclaimedSpawn.Disclaim = DisclaimedSpawn.systemDisclaim,
         privilegedCommandTransform: @escaping @Sendable (String) -> String = { $0 }) {
        self.privilegedCommandTransform = privilegedCommandTransform
        self.sessionId = sessionId
        self.allowedRoots = allowedRoots
        self.home = home
        self.basePath = path
        self.graceSeconds = graceSeconds
        self.outputCap = outputCap
        self.disclaim = disclaim
        let safeId = String(sessionId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
            .prefix(40))
        sessionDir = tempRoot.appendingPathComponent("aia-shell-\(safeId)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        controlDir = sessionDir.appendingPathComponent("ctrl", isDirectory: true)
        tempDir = sessionDir.appendingPathComponent("tmp", isDirectory: true)
        externalDiffScript = controlDir.appendingPathComponent("git-external-diff.sh")
        let fm = FileManager.default
        for dir in [sessionDir, controlDir, tempDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        fm.createFile(atPath: externalDiffScript.path, contents: Data(Self.externalDiffSource.utf8),
                      attributes: [.posixPermissions: 0o500])
        lastCwd = fm.fileExists(atPath: home.path) ? home.path : (allowedRoots.first?.path ?? "/")
    }

    // MARK: Public API

    func run(_ r: ShellRunRequest, onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        let started = Date()
        func refuse(_ message: String) -> ShellRunResult {
            ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                           stopped: false, refused: message, truncatedBytes: 0)
        }
        if terminated { return refuse("The shell session has ended.") }
        guard activeRunId == nil else { return refuse("Another command is still running in this shell.") }
        guard ShellApprovalLatch.isAcceptableCommand(r.command) else {
            return refuse("The command contains control characters; nothing was run.")
        }
        guard !r.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return refuse("The command is empty; nothing was run.")
        }
        activeRunId = r.runId
        stopRequested = false
        defer { activeRunId = nil; active = nil }

        if r.privileged { return await runPrivileged(r, started: started, onOutput: onOutput) }

        let base: ShellProcess
        switch await ensureShell() {
        case .success(let s): base = s
        case .failure(let message): return refuse(message)
        }

        // An elevated run (network, outside-write or `open`) gets its own shell
        // for that one run. Ruling 28: it starts from the session's FIXED clean
        // environment plus the cwd only — NO exported variables are carried in,
        // so a variable the model set in an earlier unprompted command (a
        // poisoned PATH, GIT_SSH_COMMAND, a proxy, …) can't steer it. The run's
        // own changes are carried back into the persistent shell afterwards.
        let elevated = r.allowNetwork || !r.extraWritePaths.isEmpty || r.allowOpen
        let baseEnv = environment
        var target = base
        if elevated {
            let cwd = ProcessTree.workingDirectory(of: base.pid) ?? lastCwd
            switch await spawnShell(extraWritePaths: r.extraWritePaths, allowNetwork: r.allowNetwork,
                                    allowOpen: r.allowOpen, cwd: cwd) {
            case .success(let s): target = s
            case .failure(let message): return refuse(message)
            }
        }
        if stopRequested || terminated {
            if elevated { await target.terminate(grace: 0, keepGroups: backgroundJobs.groupIds) }
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                                  stopped: true, refused: nil, truncatedBytes: 0)
        }

        let (end, collector) = await execute(r, in: target, onOutput: onOutput)

        var exitCode: Int32?
        var backgroundPid: Int32?
        var cwd = lastCwd
        switch end {
        case .marker(let code, let extra):
            exitCode = code
            if r.background, let pid = extra, pid > 0 {
                backgroundPid = pid
                backgroundJobs.add(BackgroundJobs.Job(
                    runId: r.runId, pid: pid, command: r.command, startedAt: started,
                    logPath: logURL(for: r.runId).path, identity: ProcessTree.identity(of: pid)))
            }
            cwd = ProcessTree.workingDirectory(of: target.pid) ?? lastCwd
            if elevated {
                let after = await exportedVariables(of: target) ?? [:]
                await target.terminate(grace: 0, keepGroups: backgroundJobs.groupIds)
                // Carry back only what this run changed relative to the clean
                // base environment, plus the cwd.
                let changed = after.filter { baseEnv[$0.key] != $0.value && !Self.neverCarried.contains($0.key) }
                let removed = baseEnv.keys.filter { after[$0] == nil }
                await apply(to: base, set: changed, unset: Array(removed), cwd: cwd)
            }
            lastCwd = cwd
        case .eof:
            let status = await target.terminate(grace: 0, keepGroups: backgroundJobs.groupIds)
            exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
            if !elevated { shell = nil }
        case .timeout, .stopped, .prompt:
            if !elevated { cwd = ProcessTree.workingDirectory(of: target.pid) ?? lastCwd }
            await target.terminate(grace: graceSeconds, keepGroups: backgroundJobs.groupIds)
            if !elevated {
                shell = nil
                lastCwd = cwd
                if !terminated { _ = await ensureShell() }      // a fresh shell, same cwd
            }
        }

        let hint = Self.tccHint(output: collector.displayTail, command: r.command, cwd: cwd, home: home,
                                exitCode: exitCode)
        return ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: cwd,
                              timedOut: end == .timeout, stopped: end == .stopped,
                              refused: end == .prompt ? Self.promptRefusal : nil,
                              truncatedBytes: collector.truncated, hint: hint, backgroundPid: backgroundPid)
    }

    /// Stops the foreground run with this id, or the background job it started.
    func stop(runId: String) async {
        if let active, active.runId == runId {
            active.process.queue.async { active.collector.finish(.stopped) }
            return
        }
        if activeRunId == runId { stopRequested = true; return }
        await backgroundJobs.stop(runId: runId, grace: graceSeconds)
    }

    /// Ends the session: kills the foreground run, every background job and the
    /// shell; later runs are refused.
    func terminate() async {
        guard !terminated else { return }
        terminated = true
        stopRequested = true
        let running = active
        if let running { running.process.queue.async { running.collector.finish(.stopped) } }
        await backgroundJobs.stopAll(grace: graceSeconds)
        if let running { await running.process.terminate(grace: graceSeconds, keepGroups: []) }
        if let shell { await shell.terminate(grace: graceSeconds, keepGroups: []) }
        shell = nil
        try? FileManager.default.removeItem(at: sessionDir)
    }

    // MARK: TCC hint

    static func tccHint(output: String, command: String, cwd: String, home: URL, exitCode: Int32?) -> String? {
        guard let exitCode, exitCode != 0, output.contains("Operation not permitted") else { return nil }
        let names = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"]
        let absolute = names.map { home.appendingPathComponent($0).path }
        let spelled = names.flatMap { ["~/\($0)", "$HOME/\($0)", "${HOME}/\($0)"] }
        let mentioned = absolute.contains { p in
            output.contains(p) || command.contains(p) || cwd == p || cwd.hasPrefix(p + "/")
        } || spelled.contains { command.contains($0) }
        return mentioned ? tccHintText : nil
    }

    // MARK: Shells

    private enum Outcome<T> { case success(T), failure(String) }

    /// The shell's whole environment (nothing is inherited from the app).
    private var environment: [String: String] {
        var env = ["PATH": basePath,
                   "HOME": home.path,
                   "TMPDIR": tempDir.path + "/",
                   "LANG": ProcessInfo.processInfo.environment["LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "en_US.UTF-8",
                   "TERM": "dumb"]
        env.merge(Self.nonInteractiveEnvironment(externalDiff: externalDiffScript.path)) { _, new in new }
        return env
    }

    /// Ruling 20a's `diff.external` override. An empty value makes `git diff`
    /// fail ("cannot run : No such file or directory", git 2.54), so it names
    /// this trusted script instead: it lives in the control folder (never
    /// writable from the sandbox) and prints a plain unified diff of the two
    /// files git hands an external diff.
    static let externalDiffSource = """
        #!/bin/sh
        # git external diff: path old-file old-hex old-mode new-file new-hex new-mode [...]
        [ "$#" -ge 7 ] || exit 0
        /usr/bin/diff -u --label "a/$1" --label "b/$1" "$2" "$5"
        exit 0

        """

    /// Run in every new shell before its first command (S1 attack review):
    /// no history or history expansion (`!!` stays literal), no surprising
    /// glob options, no aliases. Ends with status 0 (the readiness check).
    static let startupScript = """
        set +H; set +o history
        for __aia_o in extglob globstar dotglob nullglob failglob; do shopt -u "$__aia_o" 2>/dev/null; done
        unset __aia_o; unalias -a 2>/dev/null
        export HISTFILE=/dev/null
        """

    /// Ruling 33.2: run invisibly before EVERY command (not just at startup),
    /// so a previous command can't leave state the classifier doesn't see
    /// (CDPATH, a glob option, history expansion) to steer the next one. It
    /// writes nothing and leaves cwd and `$?` from here (the command runs
    /// after it on the same line) untouched.
    static let perCommandReset =
        "unset CDPATH GLOBIGNORE BASH_ENV ENV RIPGREP_CONFIG_PATH 2>/dev/null; "
        + "shopt -u nocaseglob dotglob extglob globstar nullglob failglob 2>/dev/null; set +H; "

    /// Ruling 17: no pager or credential prompt can take over the terminal.
    /// Ruling 20a: a repository's own config can't make a "read-only" git
    /// command run code (GIT_CONFIG_COUNT entries take command-line precedence
    /// over repository config, git >= 2.31).
    static func nonInteractiveEnvironment(externalDiff: String) -> [String: String] { [
        "PAGER": "cat",
        "GIT_PAGER": "cat",
        "GIT_TERMINAL_PROMPT": "0",
        "NO_COLOR": "1",              // no ANSI colour on the PTY (TERM=dumb too)
        "CLICOLOR": "0",
        "GREP_COLORS": "",
        // Ruling 33.1: the empty tree, so a worktree .gitattributes can't bind
        // filter.<name>.clean drivers git status/diff would run (git >= 2.40).
        "GIT_ATTR_SOURCE": "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
        // Ruling 36: ignore the system gitattributes, never lazy-fetch from a
        // promisor remote, and read no attributes file.
        "GIT_ATTR_NOSYSTEM": "1",
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_COUNT": "9",
        "GIT_CONFIG_KEY_0": "core.fsmonitor", "GIT_CONFIG_VALUE_0": "false",
        "GIT_CONFIG_KEY_1": "core.pager", "GIT_CONFIG_VALUE_1": "cat",
        "GIT_CONFIG_KEY_2": "diff.external", "GIT_CONFIG_VALUE_2": quoted(externalDiff),
        "GIT_CONFIG_KEY_3": "core.hooksPath", "GIT_CONFIG_VALUE_3": "/dev/null",
        // Ruling 31: signed-commit verification can't launch a repo-configured
        // gpg/ssh/x509 program.
        "GIT_CONFIG_KEY_4": "gpg.program", "GIT_CONFIG_VALUE_4": "false",
        "GIT_CONFIG_KEY_5": "gpg.ssh.program", "GIT_CONFIG_VALUE_5": "false",
        "GIT_CONFIG_KEY_6": "gpg.x509.program", "GIT_CONFIG_VALUE_6": "false",
        "GIT_CONFIG_KEY_7": "log.showSignature", "GIT_CONFIG_VALUE_7": "false",
        "GIT_CONFIG_KEY_8": "core.attributesFile", "GIT_CONFIG_VALUE_8": "/dev/null",
    ] }

    private func ensureShell() async -> Outcome<ShellProcess> {
        if terminated { return .failure("The shell session has ended.") }
        if let shell, !shell.isExited { return .success(shell) }
        if let shell { await shell.terminate(grace: 0, keepGroups: backgroundJobs.groupIds) }
        shell = nil
        let spawned = await spawnShell(extraWritePaths: [], allowNetwork: false, allowOpen: false, cwd: lastCwd)
        if case .success(let s) = spawned { shell = s }
        return spawned
    }

    private func spawnShell(extraWritePaths: [URL], allowNetwork: Bool, allowOpen: Bool,
                            cwd: String?) async -> Outcome<ShellProcess> {
        let (roots, home, temp, control) = (allowedRoots, self.home, tempDir, controlDir)
        let profile: (String) -> String = { tty in
            SandboxProfile.make(writeRoots: roots, deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extraWritePaths, allowNetwork: allowNetwork, allowOpen: allowOpen,
                                tempDirectory: temp, ttyPath: tty, hardDeniedWrites: [control])
        }
        var launched = ShellProcess.launch(environment: environment, workingDirectory: cwd, disclaim: disclaim,
                                           profile: profile)
        if case .failure(.spawn) = launched, cwd != nil {           // the cwd is gone: start at home
            launched = ShellProcess.launch(environment: environment, workingDirectory: nil, disclaim: disclaim,
                                           profile: profile)
        }
        let process: ShellProcess
        switch launched {
        case .success(let p): process = p
        case .failure(.disclaim): return .failure(ShellRunner.disclaimUnavailableError)
        case .failure(.pty): return .failure("The shell could not start: no terminal is available.")
        case .failure(.spawn(let error)): return .failure("The shell could not start (error \(error)).")
        }
        // The sandbox must be in force before any command: sandbox-exec exits
        // with an error instead of running bash when the profile is rejected.
        // The readiness check is the startup script, so it costs no extra trip.
        let (end, captured) = await internalCommand(Self.startupScript, in: process, timeout: 10)
        guard end == .marker(code: 0, extra: nil) else {
            await process.terminate(grace: 0, keepGroups: backgroundJobs.groupIds)
            let detail = String(decoding: captured.prefix(400), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure("The sandboxed shell could not start" + (detail.isEmpty ? "." : ": \(detail)"))
        }
        return .success(process)
    }

    // MARK: Running

    private func execute(_ r: ShellRunRequest, in process: ShellProcess,
                         onOutput: @escaping @Sendable (String) -> Void) async -> (RunCollector.End, RunCollector) {
        let file = writeControlFile(r.command + "\n")
        let nonce = Self.nonce()
        let line: String
        if r.background {
            // Read the command now (the control file is removed when this run
            // returns), then start it as its own process group (job control on
            // just for this), immune to the terminal's hangup, off the terminal.
            line = Self.perCommandReset
                + "__aia_c=\"$(cat \(Self.quoted(file.path)))\"; set -m; "
                + "( trap '' HUP; eval \"$__aia_c\" ) </dev/null >\(Self.quoted(logURL(for: r.runId).path)) 2>&1 & "
                + "__aia_p=$!; set +m; unset __aia_c; "
                + "printf '\\n__AIA_END_%s_%d_%d__\\n' \(nonce) 0 \"$__aia_p\"\n"
        } else {
            line = Self.perCommandReset
                + ". \(Self.quoted(file.path)); printf '\\n__AIA_END_%s_%d__\\n' \(nonce) \"$?\"\n"
        }
        let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
        let result = await perform(line, in: process, nonce: nonce, timeout: timeout, runId: r.runId,
                                   cap: outputCap, forward: onOutput, capture: false, detectPrompts: true)
        try? FileManager.default.removeItem(at: file)
        return result
    }

    /// Runs a session-internal script (not shown, not capped) and captures its output.
    private func internalCommand(_ script: String, in process: ShellProcess,
                                 timeout: TimeInterval) async -> (RunCollector.End, [UInt8]) {
        let file = writeControlFile(script + "\n")
        defer { try? FileManager.default.removeItem(at: file) }
        let nonce = Self.nonce()
        let line = ". \(Self.quoted(file.path)); printf '\\n__AIA_END_%s_%d__\\n' \(nonce) \"$?\"\n"
        let (end, collector) = await perform(line, in: process, nonce: nonce, timeout: timeout, runId: nil, cap: 0,
                                             forward: nil, capture: true, detectPrompts: false)
        return (end, collector.captured)
    }

    /// `line == nil` is a one-shot process that runs on its own and ends at
    /// EOF (the privileged path); otherwise the framing line is sent to the
    /// persistent bootstrap and the run ends at its marker.
    private func perform(_ line: String?, in process: ShellProcess, nonce: String, timeout: TimeInterval,
                         runId: String?, cap: Int, forward: (@Sendable (String) -> Void)?, capture: Bool,
                         detectPrompts: Bool) async -> (RunCollector.End, RunCollector) {
        let box = CollectorBox()
        let end: RunCollector.End = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<RunCollector.End, Never>) in
                let collector = RunCollector(nonce: nonce, cap: cap, forward: forward, capture: capture,
                                             detectPrompts: detectPrompts, queue: process.queue) { end in
                    cont.resume(returning: end)
                }
                box.collector = collector
                if let runId { active = (runId, process, collector) }
                process.attach(collector)
                if let line, !process.send(line) { process.queue.async { collector.finish(.eof) } }
                process.queue.asyncAfter(deadline: .now() + timeout) { collector.finish(.timeout) }
            }
        } onCancel: {
            if let collector = box.collector { process.queue.async { collector.finish(.stopped) } }
        }
        let collector = box.collector!
        process.detach(collector)
        // Make sure every byte the collector forwarded is delivered before returning.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in process.queue.async { c.resume() } }
        return (end, collector)
    }

    // MARK: Carrying state between shells

    /// Variables never copied between shells (bash's own bookkeeping).
    static let neverCarried: Set<String> = ["PWD", "OLDPWD", "SHLVL", "_", "SHELLOPTS", "BASHOPTS", "BASHPID"]

    // MARK: Privileged (sudo) — Ruling 26

    static let privilegedPrefix = "sudo -k "
    static let privilegedRefusal = "privileged run requires sudo -k"

    /// A one-shot `sudo -k …` run OUTSIDE the sandbox (sudo can't run under
    /// sandbox-exec, and pam_tid / sudo must reach the terminal to
    /// authenticate). It uses a fresh disclaimed `/bin/bash -c <command>` in
    /// its own process group on its OWN PTY, the session's clean environment
    /// and current cwd, and the same timeout, kill, output cap, redaction and
    /// prompt detection. The persistent sandboxed session is untouched.
    private func runPrivileged(_ r: ShellRunRequest,
                               started: Date,
                               onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        func result(exitCode: Int32?, end: RunCollector.End, cwd: String, truncated: Int) -> ShellRunResult {
            ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: cwd,
                           timedOut: end == .timeout, stopped: end == .stopped,
                           refused: end == .prompt ? Self.promptRefusal : nil, truncatedBytes: truncated)
        }
        let cwd = (shell.flatMap { ProcessTree.workingDirectory(of: $0.pid) }) ?? lastCwd
        guard r.command.hasPrefix(Self.privilegedPrefix) else {
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: false, refused: Self.privilegedRefusal, truncatedBytes: 0)
        }
        let effective = privilegedCommandTransform(r.command)
        let launched = ShellProcess.launchRaw(arguments: ["/bin/bash", "--noprofile", "--norc", "-c", effective],
                                              environment: environment, workingDirectory: cwd, disclaim: disclaim)
        let process: ShellProcess
        switch launched {
        case .success(let p): process = p
        case .failure(.disclaim):
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: false, refused: ShellRunner.disclaimUnavailableError, truncatedBytes: 0)
        case .failure:
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: false, refused: "The privileged command could not start.",
                                  truncatedBytes: 0)
        }
        if stopRequested || terminated {
            await process.terminate(grace: 0, keepGroups: [])
            return result(exitCode: nil, end: .stopped, cwd: cwd, truncated: 0)
        }
        let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
        let (end, collector) = await perform(nil, in: process, nonce: Self.nonce(), timeout: timeout,
                                             runId: r.runId, cap: outputCap, forward: onOutput, capture: false,
                                             detectPrompts: true)
        var exitCode: Int32?
        if end == .eof {
            exitCode = (await process.terminate(grace: 0, keepGroups: [])).flatMap(ShellProcess.exitCode(fromWaitStatus:))
        } else {
            await process.terminate(grace: graceSeconds, keepGroups: [])
        }
        return result(exitCode: exitCode, end: end, cwd: cwd, truncated: collector.truncated)
    }

    /// The shell's exported variables, read through the terminal (NUL-separated
    /// name/value pairs), or nil if the shell didn't answer.
    private func exportedVariables(of process: ShellProcess) async -> [String: String]? {
        let script = #"compgen -e | while IFS= read -r __aia_v; do printf '%s\0%s\0' "$__aia_v" "${!__aia_v}"; done"#
        let (end, bytes) = await internalCommand(script, in: process, timeout: 5)
        guard case .marker = end else { return nil }
        let parts = bytes.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        var env: [String: String] = [:]
        var i = 0
        while i + 1 < parts.count {
            if Self.isIdentifier(parts[i]) { env[parts[i]] = parts[i + 1] }
            i += 2
        }
        return env
    }

    private func apply(to process: ShellProcess, set: [String: String], unset: [String], cwd: String?) async {
        var lines: [String] = []
        if let cwd { lines.append("cd -- \(Self.quoted(cwd)) 2>/dev/null") }
        for (key, value) in set.sorted(by: { $0.key < $1.key }) where Self.isIdentifier(key) {
            lines.append("export \(key)=\(Self.quoted(value)) 2>/dev/null")
        }
        for key in unset.sorted() where Self.isIdentifier(key) && !Self.neverCarried.contains(key) {
            lines.append("unset -v \(key) 2>/dev/null")
        }
        guard !lines.isEmpty else { return }
        _ = await internalCommand(lines.joined(separator: "\n"), in: process, timeout: 5)
    }

    // MARK: Helpers

    private func writeControlFile(_ text: String) -> URL {
        let url = controlDir.appendingPathComponent("\(UUID().uuidString).sh")
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8),
                                       attributes: [.posixPermissions: 0o600])
        return url
    }

    private func logURL(for runId: String) -> URL {
        let safe = String(runId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
            .prefix(64))
        return tempDir.appendingPathComponent("job-\(safe).log")
    }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func nonce() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "") }

    static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic)
        else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) }
    }

    private static func ms(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }
}

/// Hands the collector created inside the continuation to the cancel handler.
private final class CollectorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: RunCollector?
    var collector: RunCollector? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif
