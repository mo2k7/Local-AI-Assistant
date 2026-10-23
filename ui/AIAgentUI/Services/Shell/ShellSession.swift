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
    /// Wire `privileged_argv`: a one-shot `sudo -k …` run OUTSIDE the sandbox,
    /// passed as an ARGV (not a shell string) so no `;`/`|`/`$()`/newline tail
    /// can run unsandboxed. Empty means a normal run. argv[0] must be `sudo`,
    /// argv[1] `-k` (Rulings 26, 47).
    var privilegedArgv: [String] = []
    var privileged: Bool { !privilegedArgv.isEmpty }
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
    /// The resolved (realpath) form of each approved `extraWritePaths` entry
    /// that was allowed for this run (I7); empty for a refused or normal run.
    var resolvedExtraWritePaths: [String] = []
    /// The background job's pid (= its process group) for `background` runs.
    var backgroundPid: Int32? = nil
}

/// One chat's shell. Ruling 56: NOT a persistent bash — each command runs in a
/// FRESH `/bin/bash --noprofile --norc -c` on a PTY under `sandbox-exec`, and
/// the session carries only the cwd and the model's filtered exported variables
/// between commands (a "persistent cwd + env", not a persistent process). So no
/// function, alias or shell option a command defines can survive to hijack the
/// next one, and the in-band reset that could be defeated (builtin/enable -n/./
/// eval hijacks) is gone.
///
/// - The default sandbox allows every read EXCEPT other terminals (I5), writes
///   only inside `allowedRoots`, the session's `$TMPDIR` and its own pty,
///   denies the owner's sensitive home paths (top-level dotfiles, `~/.ssh`,
///   `~/.config`, `~/Library`) and the repo/dir files the owner's own tools
///   auto-execute (`.git/hooks`, `.git/config`, `.envrc`, …; C2) even inside
///   the roots, denies network, signals outside the sandbox, Apple Events and
///   every mach service except the few the tools need.
/// - A run with `extraWritePaths`, `allowNetwork` or `allowOpen` gets its own
///   shell under an extended profile, for that one run. Ruling 28: it starts
///   from the session's FIXED clean environment plus the cwd only — NO exported
///   variables are carried in, so nothing the model set earlier can steer it.
///   The run's own cwd/export changes are carried back.
/// - The environment is exactly PATH, HOME, TMPDIR, LANG and TERM=dumb, plus
///   the non-interactive / git hardening (PAGER, NO_COLOR, GIT_*). The fixed
///   env is re-exported and aliases/functions are cleared before every command
///   (I6), so nothing a prior command left can hijack or shadow the next.
/// - Output to the UI is capped at `outputCap` bytes per run (the rest is
///   counted) and redacted with `ShellRedactor`, holding a 512-byte overlap so
///   a secret never splits across a flush boundary (I3).
/// - A timeout or Stop sends SIGTERM to the shell's group and to descendants
///   that left it, SIGKILL after `graceSeconds`, then a fresh shell starts in
///   the same cwd.
/// - A password or confirmation prompt left waiting stops the run.
/// - Background runs lead their own process group and are tracked in
///   `backgroundJobs`; `terminate()` kills them all.
/// - A privileged (`sudo -k …`) run goes through `runPrivileged`: it is an
///   argv (not a shell string) exec'd OUTSIDE the sandbox on its own pty.
///
/// Known gaps (documented): a process that double-forks (its parent exits) is
/// re-parented to launchd and escapes the kill — including one started by an
/// ELEVATED run, which then keeps that run's extra sandbox rights; it is still
/// sandboxed. The marker framing can be faked by a backgrounded `DEBUG` trap or
/// a stray reader on the pty (a wrong exit code or an early end), which never
/// grants privileges because elevated/privileged runs use fresh pty sessions.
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
    /// Test seam (Ruling 47): the program the privileged argv is exec'd as.
    /// Production is `/usr/bin/sudo`; a test substitutes a harmless stand-in
    /// (e.g. `/bin/echo`) to prove the argv reaches it with no shell.
    private let privilegedProgram: String
    private let sessionDir: URL
    private let controlDir: URL
    private let tempDir: URL
    private let externalDiffScript: URL

    private var lastCwd: String
    /// Ruling 56: the only state carried between commands besides cwd — the
    /// exported variables the model set, already filtered (dangerous names and
    /// the hardened base names dropped). PATH extras are carried separately.
    private var carriedEnv: [String: String] = [:]
    private var carriedPathExtras: [String] = []
    private var activeRunId: String?
    private var active: (runId: String, process: ShellProcess, collector: RunCollector)?
    private var stopRequested = false
    private var terminated = false

    init(sessionId: String, allowedRoots: [URL], home: URL, path: String,
         tempRoot: URL = FileManager.default.temporaryDirectory, graceSeconds: TimeInterval = 2,
         outputCap: Int = 1_048_576, disclaim: @escaping DisclaimedSpawn.Disclaim = DisclaimedSpawn.systemDisclaim,
         privilegedProgram: String = "/usr/bin/sudo") {
        self.privilegedProgram = privilegedProgram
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

        // A privileged run is an argv, not a command string, and bypasses the
        // persistent shell entirely — route it before the command-string guards.
        if r.privileged {
            activeRunId = r.runId
            stopRequested = false
            defer { activeRunId = nil; active = nil }
            return await runPrivileged(r, started: started, onOutput: onOutput)
        }

        guard ShellApprovalLatch.isAcceptableCommand(r.command) else {
            return refuse("The command contains control characters; nothing was run.")
        }
        guard !r.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return refuse("The command is empty; nothing was run.")
        }
        activeRunId = r.runId
        stopRequested = false
        defer { activeRunId = nil; active = nil }

        // I7: an approved extra-write path must not have been redirected since
        // approval by a symlink the sandbox itself could have planted, and must
        // not re-open a denied path unless that exact denied path was named.
        var resolvedExtra: [URL] = []
        for extra in r.extraWritePaths {
            switch validateExtraWritePath(extra) {
            case .success(let resolved): resolvedExtra.append(resolved)
            case .failure(let message): return refuse(message)
            }
        }

        // An elevated run (network, outside-write or `open`) starts from the
        // FIXED clean env only (Ruling 28); a normal run also carries the
        // model's filtered exported vars and cwd (Ruling 56). Either way it is
        // a FRESH `bash -c` process, so functions/aliases/options never persist.
        let elevated = r.allowNetwork || !resolvedExtra.isEmpty || r.allowOpen
        let cwd = lastCwd
        let metaFile = tempDir.appendingPathComponent("meta-\(Self.nonce()).txt")
        let env = commandEnvironment(elevated: elevated)
        let nonce = Self.nonce()
        let script = framedScript(r, nonce: nonce, metaFile: metaFile)

        if stopRequested || terminated {
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: true, refused: nil, truncatedBytes: 0)
        }

        let profile = profileMaker(extraWritePaths: resolvedExtra, allowNetwork: r.allowNetwork,
                                   allowOpen: r.allowOpen)
        let launched = ShellProcess.launch(script: script, environment: env, workingDirectory: cwd,
                                           disclaim: disclaim, profile: profile)
        let process: ShellProcess
        switch launched {
        case .success(let p): process = p
        case .failure(.disclaim): return refuse(ShellRunner.disclaimUnavailableError)
        case .failure(.pty): return refuse("The shell could not start: no terminal is available.")
        case .failure(.spawn(let e)): return refuse("The shell could not start (error \(e)).")
        }

        let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
        let (end, collector) = await perform(nil, in: process, nonce: nonce, timeout: timeout, runId: r.runId,
                                             cap: outputCap, forward: onOutput, capture: false, detectPrompts: true)

        var exitCode: Int32?
        var backgroundPid: Int32?
        var newCwd = cwd
        switch end {
        case .marker(let code, let extra):
            exitCode = code
            if r.background, let pid = extra, pid > 0 {
                backgroundPid = pid
                backgroundJobs.add(BackgroundJobs.Job(
                    runId: r.runId, pid: pid, command: r.command, startedAt: started,
                    logPath: logURL(for: r.runId).path, identity: ProcessTree.identity(of: pid)))
            }
            await process.terminate(grace: 0, keepGroups: backgroundJobs.groupIds)
            if let meta = readMeta(metaFile) {
                newCwd = meta.cwd
                updateCarried(from: meta.env, elevated: elevated)    // never carries functions/aliases/options
            }
        case .eof:
            newCwd = ProcessTree.workingDirectory(of: process.pid) ?? cwd
            let status = await process.terminate(grace: 0, keepGroups: backgroundJobs.groupIds)
            exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
            if let meta = readMeta(metaFile) { newCwd = meta.cwd; updateCarried(from: meta.env, elevated: elevated) }
        case .timeout, .stopped, .prompt:
            newCwd = ProcessTree.workingDirectory(of: process.pid) ?? cwd
            await process.terminate(grace: graceSeconds, keepGroups: backgroundJobs.groupIds)
        }
        lastCwd = newCwd
        try? FileManager.default.removeItem(at: metaFile)

        let hint = Self.commandHint(output: collector.displayTail, command: r.command, cwd: newCwd, home: home,
                                    exitCode: exitCode)
        return ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: newCwd,
                              timedOut: end == .timeout, stopped: end == .stopped,
                              refused: end == .prompt ? Self.promptRefusal : nil,
                              truncatedBytes: collector.truncated, hint: hint,
                              resolvedExtraWritePaths: resolvedExtra.map(\.path), backgroundPid: backgroundPid)
    }

    // MARK: Fresh-process execution (Ruling 56)

    /// The sandbox profile builder for a run.
    private func profileMaker(extraWritePaths: [URL], allowNetwork: Bool,
                              allowOpen: Bool) -> (String) -> String {
        let (roots, home, temp, control) = (allowedRoots, self.home, tempDir, controlDir)
        return { tty in
            SandboxProfile.make(writeRoots: roots, deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extraWritePaths, allowNetwork: allowNetwork, allowOpen: allowOpen,
                                tempDirectory: temp, ttyPath: tty, hardDeniedWrites: [control])
        }
    }

    /// The hardened base env + (for a normal run) the carried filtered vars and
    /// PATH extras. The base always wins on a name conflict.
    private func commandEnvironment(elevated: Bool) -> [String: String] {
        var env = environment
        if !elevated {
            for (key, value) in carriedEnv where env[key] == nil { env[key] = value }
            if !carriedPathExtras.isEmpty {
                let existing = carriedPathExtras.filter { FileManager.default.fileExists(atPath: $0) }
                if !existing.isEmpty { env["PATH"] = (existing + [basePath]).joined(separator: ":") }
            }
        }
        return env
    }

    /// The `-c` script: hardening, the command, its exit code captured, the cwd
    /// and exported vars written to `metaFile` (read by the app afterwards), and
    /// the hidden end marker. A background command is detached into its own
    /// process group (`set -m`) first and its pid is put in the marker.
    private func framedScript(_ r: ShellRunRequest, nonce: String, metaFile: URL) -> String {
        let meta = "{ printf '%s\\0' \"$PWD\"; for __aia_k in $(compgen -e 2>/dev/null); do "
            + "printf '%s\\0%s\\0' \"$__aia_k\" \"${!__aia_k}\"; done; } > \(Self.quoted(metaFile.path)) 2>/dev/null"
        if r.background {
            return Self.startupScript + "\n"
                + "__aia_c=\(Self.quoted(r.command))\n"
                + "set -m; ( trap '' HUP; eval \"$__aia_c\" ) </dev/null "
                + "> \(Self.quoted(logURL(for: r.runId).path)) 2>&1 & __aia_p=$!; set +m\n"
                + "unset __aia_c\n" + meta + "\n"
                + "printf '\\n__AIA_END_%s_%d_%d__\\n' \(nonce) 0 \"$__aia_p\"\n"
        }
        // The command runs on its own line; `$?` is captured on the next line.
        return Self.startupScript + "\n"
            + r.command + "\n__aia_s=$?\n" + meta + "\n"
            + "printf '\\n__AIA_END_%s_%d__\\n' \(nonce) \"$__aia_s\"\n"
    }

    private struct Meta { let cwd: String; let env: [String: String] }

    /// Parses the meta file: `<cwd>\0` then `<name>\0<value>\0` pairs.
    private func readMeta(_ url: URL) -> Meta? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard let cwd = fields.first, !cwd.isEmpty else { return nil }
        var env: [String: String] = [:]
        var i = 1
        while i + 1 < fields.count {
            if Self.isIdentifier(fields[i]) { env[fields[i]] = fields[i + 1] }
            i += 2
        }
        return Meta(cwd: cwd, env: env)
    }

    /// Updates the carried env from a command's exported vars, dropping every
    /// dangerous name and the hardened base names (Ruling 56). PATH is reduced
    /// to the directories the command added that are not already in base PATH.
    private func updateCarried(from exported: [String: String], elevated: Bool) {
        let base = environment
        var carried: [String: String] = [:]
        for (key, value) in exported where base[key] == nil && !Self.isDangerousEnvName(key) {
            carried[key] = value
        }
        carriedEnv = carried
        let baseDirs = Set(basePath.split(separator: ":").map(String.init))
        if let path = exported["PATH"] {
            carriedPathExtras = path.split(separator: ":").map(String.init)
                .filter { !$0.isEmpty && !baseDirs.contains($0) }
        } else {
            carriedPathExtras = []
        }
        _ = elevated      // elevated runs also carry their own cwd/env forward
    }

    /// Names never carried between commands: shell internals, the hardened set,
    /// and anything that could change how a later command resolves code or
    /// trust (Ruling 56).
    static func isDangerousEnvName(_ name: String) -> Bool {
        if neverCarried.contains(name) { return true }
        let exact: Set<String> = [
            "PATH", "HOME", "TMPDIR", "ENV", "BASH_ENV", "SHELLOPTS", "BASHOPTS", "PS4", "PROMPT_COMMAND",
            "IFS", "CDPATH", "GLOBIGNORE", "HISTFILE", "PAGER", "GIT_PAGER", "MANPAGER", "EDITOR", "VISUAL",
            "NODE_OPTIONS", "NODE_PATH", "RUBYOPT", "PERL5OPT", "PERLLIB", "JAVA_TOOL_OPTIONS",
            "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE", "RIPGREP_CONFIG_PATH", "GREP_OPTIONS",
        ]
        if exact.contains(name) { return true }
        for prefix in ["LD_", "DYLD_", "BASH_", "GIT_", "PYTHON", "SSL_CERT_", "LESS"] where name.hasPrefix(prefix) {
            return true
        }
        let upper = name.uppercased()
        return upper.hasSuffix("_PROXY")
    }

    // MARK: Extra write path validation (I7)

    /// Validates an approved extra-write path and returns the VALIDATED resolved
    /// URL (passed straight to the sandbox — no re-resolution, closing the
    /// TOCTOU window). Refused when:
    /// - any component of the as-written path that lies inside a writable root
    ///   is a symlink (one the sandbox could have planted since approval) —
    ///   checked on the normalised path so a case variant or `/private` spelling
    ///   can't skip the walk (APFS is case-insensitive);
    /// - the resolved path lands under a denied subtree (home dotfiles, `~/.ssh`,
    ///   `~/Library`, `.git/…`, …) without naming exactly that denied path.
    private func validateExtraWritePath(_ url: URL) -> Outcome<URL> {
        guard url.isFileURL else { return .failure("approved path is not a file path") }
        let lexical = url.standardizedFileURL.path
        guard lexical.hasPrefix("/") else { return .failure("approved path is not absolute") }

        // Walk every component of the as-written path; the first one inside a
        // writable root that is a symlink is a refusal (comparison normalised:
        // realpath of the resolvable prefix, case-folded, /private stripped).
        var prefix = ""
        var sawSymlink = false
        for component in lexical.split(separator: "/") {
            prefix += "/" + component
            if Self.pathIsInsideAnyRoot(prefix, roots: allowedRoots), isSymlink(prefix) { sawSymlink = true; break }
        }
        let resolved = SandboxProfile.canonicalPath(lexical).map { URL(fileURLWithPath: $0) } ?? url.standardizedFileURL
        let resolvedPath = resolved.path
        // A symlink inside a root, OR the resolved path diverging from the
        // as-written path while the as-written path was inside a root, is an escape.
        if sawSymlink || (Self.normalise(resolvedPath) != Self.normalise(lexical)
                          && Self.pathIsInsideAnyRoot(lexical, roots: allowedRoots)) {
            return .failure("approved path resolves elsewhere")
        }
        // Never re-open a denied subtree unless the request names exactly it.
        for denied in deniedResolvedPaths() {
            let r = Self.normalise(resolvedPath), d = Self.normalise(denied)
            if r == d { continue }                                   // the exact denied path: allowed per the ruling
            if r.hasPrefix(d + "/") { return .failure("approved path resolves into a protected folder") }
        }
        return .success(resolved)
    }

    /// Resolved denied subtrees, INCLUDING the home-dotfile parent (so a path
    /// resolving to a top-level `~/.anything` is caught — the I7 `.*` fix).
    private func deniedResolvedPaths() -> [String] {
        var paths = SandboxProfile.defaultDeniedWrites(home: home)
            .filter { $0.lastPathComponent != SandboxProfile.dotEntriesComponent }
            .compactMap { SandboxProfile.canonicalPath($0.path) }
        // Top-level home dotfiles: treat `<home>/.` as a denied prefix so e.g.
        // `~/.zshrc` (not just `~/.ssh`) is protected.
        if let h = SandboxProfile.canonicalPath(home.path) { paths.append(h + "/.") }
        return paths
    }

    private func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// True if `path` is strictly inside one of `roots` (case-insensitive,
    /// `/private` normalised), using the ROOTS' realpaths.
    private static func pathIsInsideAnyRoot(_ path: String, roots: [URL]) -> Bool {
        let p = normalise(path)
        for root in roots {
            guard let r = SandboxProfile.canonicalPath(root.path) else { continue }
            let rn = normalise(r)
            if p != rn && p.hasPrefix(rn + "/") { return true }
        }
        return false
    }

    /// Case-folds and strips the `/private` prefix macOS adds to `/tmp`, `/var`,
    /// `/etc`, so two spellings of the same path compare equal (APFS).
    static func normalise(_ path: String) -> String {
        var p = path
        for sys in ["/private/tmp", "/private/var", "/private/etc"] where p == sys || p.hasPrefix(sys + "/") {
            p = String(p.dropFirst("/private".count))
        }
        return p.lowercased()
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

    /// Ends the session: kills the foreground run and every background job;
    /// later runs are refused.
    func terminate() async {
        guard !terminated else { return }
        terminated = true
        stopRequested = true
        let running = active
        if let running { running.process.queue.async { running.collector.finish(.stopped) } }
        await backgroundJobs.stopAll(grace: graceSeconds)
        if let running { await running.process.terminate(grace: graceSeconds, keepGroups: []) }
        try? FileManager.default.removeItem(at: sessionDir)
    }

    // MARK: Hints

    static let psHintText = "ps/top can't run in the sandbox (they are setuid). "
        + "Use `pgrep -lf <name>` or other ps-free alternatives."

    /// A hint for a failed run: the setuid ps/top hint (I8) takes priority over
    /// the TCC hint, since those two tools can never run in the sandbox.
    static func commandHint(output: String, command: String, cwd: String, home: URL, exitCode: Int32?) -> String? {
        if let ps = psHint(output: output, command: command, exitCode: exitCode) { return ps }
        return tccHint(output: output, command: command, cwd: cwd, home: home, exitCode: exitCode)
    }

    /// `ps`/`top` are setuid, so exec fails with the sandbox's `Operation not
    /// permitted`; point the model at `pgrep` instead.
    static func psHint(output: String, command: String, exitCode: Int32?) -> String? {
        guard let exitCode, exitCode != 0, output.contains("Operation not permitted") else { return nil }
        // Match `ps`/`top`/`/bin/ps`/`/usr/bin/top` as the first word of any
        // command or pipeline segment (`ps aux | head` still hints).
        for segment in command.split(whereSeparator: { "|;&\n".contains($0) }) {
            guard let word = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { continue }
            let name = word.split(separator: "/").last.map(String.init) ?? String(word)
            if name == "ps" || name == "top" { return psHintText }
        }
        return nil
    }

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
    private nonisolated var environment: [String: String] {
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

    /// Runs at the top of every fresh `bash -c` (cheap in a non-interactive
    /// shell): no history expansion (`!!` stays literal), no surprising glob
    /// options, no inherited aliases. Functions/aliases can't persist anyway
    /// because each command is a new process (Ruling 56).
    static let startupScript = """
        set +H; set +o history
        for __aia_o in extglob globstar dotglob nullglob failglob; do shopt -u "$__aia_o" 2>/dev/null; done
        unset __aia_o; unalias -a 2>/dev/null
        export HISTFILE=/dev/null
        """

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

    // MARK: Running

    /// Runs one process to completion: attach the collector, arm the timeout,
    /// wait for the end marker / EOF. `line` is always nil now (each command is
    /// a fresh `bash -c`; nothing is written to the terminal).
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
                _ = line
                process.attach(collector)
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

    // MARK: Privileged (sudo) — Rulings 26, 47

    static let privilegedRefusal = "privileged run requires sudo -k"
    /// PATH for a privileged (sudo) child: fixed, never the session's PATH, so
    /// neither sudo nor its target is found through a model-planted directory.
    static let privilegedPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// A one-shot `sudo -k …` run OUTSIDE the sandbox (sudo can't run under
    /// sandbox-exec, and pam_tid / sudo must reach the terminal to
    /// authenticate). The command is an ARGV, not a shell string: `/usr/bin/sudo`
    /// is exec'd DIRECTLY (no shell) with `["-k", "--"] + argv[2...]`, so no
    /// shell metacharacter or newline in any element can run anything else. It
    /// runs in its own process group on its OWN PTY, with a fixed PATH and the
    /// session's current cwd, and the same timeout, kill, cap, redaction and
    /// prompt detection. The persistent sandboxed session is untouched.
    private func runPrivileged(_ r: ShellRunRequest,
                               started: Date,
                               onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        func result(exitCode: Int32?, end: RunCollector.End, cwd: String, truncated: Int) -> ShellRunResult {
            ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: cwd,
                           timedOut: end == .timeout, stopped: end == .stopped,
                           refused: end == .prompt ? Self.promptRefusal : nil, truncatedBytes: truncated)
        }
        let cwd = lastCwd
        func refuse(_ message: String) -> ShellRunResult {
            ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                           stopped: false, refused: message, truncatedBytes: 0)
        }
        let argv = r.privilegedArgv
        // The gate: exactly `sudo -k …`, and no element may carry a NUL or
        // newline (which could smuggle a second line into sudo's own parsing).
        guard argv.count >= 3, argv[0] == "sudo", argv[1] == "-k" else {
            return refuse(Self.privilegedRefusal)
        }
        guard argv.allSatisfy({ !$0.utf8.contains(0) && !$0.contains("\n") && !$0.contains("\r") }) else {
            return refuse("privileged argv contains a control character; nothing was run.")
        }
        var env = environment
        env["PATH"] = Self.privilegedPath
        // Exec the program directly (no shell): argv[0] names it as "sudo".
        let arguments = [privilegedProgram, "-k", "--"] + argv.dropFirst(2)
        let launched = ShellProcess.launchRaw(arguments: arguments, environment: env,
                                              workingDirectory: cwd, disclaim: disclaim)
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

    // MARK: Helpers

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
