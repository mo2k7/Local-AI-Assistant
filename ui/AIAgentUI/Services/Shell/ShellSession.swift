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
    /// Wire `env_overrides` (S4b hook): set for this one run, winning over the
    /// session environment. Not used by a privileged run.
    var envOverrides: [String: String] = [:]
    var networkProxyPort: Int? = nil
    /// Wire `git_argv` (Ruling 77f): the one kind of run that may create a `.git`,
    /// a plain `git init`/`git clone` run as argv (no shell). Empty: a normal run.
    var gitArgv: [String] = []
    /// Ruling 82a: a chat run (`shell.run`) is checked with the backend's shared
    /// character rule (`ShellCommandText`), which allows emoji joiners and variation
    /// selectors. Any other caller (computer use's latch-approved runs) keeps the
    /// latch's stricter rule (`ShellApprovalLatch.isAcceptableCommand`).
    var sharedTextRule = false
    /// Internal log read: retain this session's pinned descriptor for the entire run.
    /// This adds no filesystem/network privilege and fails if the log expired.
    var logReadJobId: String? = nil
    /// Wire `vm` (agent environment): the backend proved this run read-only and card-free,
    /// so it may run in the agent's Linux VM with the granted folders mounted read-only.
    var vm = false
    /// Wire `vm: "edit"` + `vm_workspace` (clone-and-land): the run may write the granted
    /// folders through its workspace clones in the VM; the backend lands what changed.
    var vmEdit: VMEditRequest? = nil
    /// Wire `vm_proxy` (Phase C): the run's guarded egress proxy on the host; the VM has no
    /// other way out.
    var vmProxy: VMProxySpec? = nil
    /// Wire `vm_install` (Phase D): an install into the agent's own environment (apk, pip,
    /// npm -g): run as the VM's privileged lane, with a disk snapshot first.
    var vmInstall: Bool = false
    /// Wire `mac_tickets` (Phase F): the agent's literal `mac` calls in this command, each a
    /// one-time ticket (JSON object) agentd exports to the run.
    var macTickets: [Data] = []
    /// Wire `visible_roots` (slice C): a project's own folders; the VM run sees only these
    /// of the shared folders. Nil: every shared folder.
    var visibleRoots: [String]? = nil
}

struct VMProxySpec: Sendable, Equatable {
    let port: UInt16
    let user: String
    let password: String
}

/// An edit run's workspace: its id (one set of clones per id) and the files the owner
/// changed since the backend's baseline, per real folder, to refresh into the clone first.
struct VMEditRequest: Sendable, Equatable {
    let workspaceId: String
    let refresh: [String: [String]]
    /// The folders this run may write (the workspace's folder); nil: every granted folder.
    var roots: [String]? = nil
    /// A card-free Edit Approved Files run: refused when the VM is unavailable, never run
    /// on the host engine (it would have no undo).
    var required: Bool = false
    /// Session 3: a best-of-N variant's own copy. Pinned: never evicted, never re-cloned (a
    /// changed folder set refuses the run); its changes land only if the owner picks it.
    var held: Bool = false
    /// The folders whose baseline the backend took just now (`refresh[].fresh`).
    var fresh: Set<String> = []
}

struct VMClone: Sendable, Equatable {
    let real: String
    let clone: String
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
    /// The background job's pid (a live member of its process group) for
    /// `background` runs.
    var backgroundPid: Int32? = nil
    /// A one-line note for the model about a recovered condition, e.g. the
    /// previous working directory no longer existing (F3 / Ruling 62c).
    var notice: String? = nil
    /// The model's text for this run (Ruling 62h): ONE redaction pass over the
    /// raw output (up to the cap), never derived from the drawer stream. The
    /// backend sends it as `shell.done.output`.
    var modelOutput: String = ""
    /// Bytes not in `modelOutput`: past the cap, plus a dropped incomplete last
    /// line (`shell.done.output_truncated_bytes`).
    var modelOutputTruncatedBytes: Int = 0
    /// Redacted wire selection removed non-contiguous source text. Section filters
    /// must fail closed, since an identifying header might be among the gaps.
    var modelOutputHasGaps: Bool = false
    var modelOutputOmittedBytes: Int = 0
    /// The signal that ended the shell (B-M5); nil when it exited normally.
    var signal: Int32? = nil
    /// Ruling 77e: new `.git` folders this run created that failed the post-run
    /// check and were moved aside (`.git.quarantined-<timestamp>`).
    var gitQuarantined: Int = 0
    /// Ruling 82f: a background run whose job had already exited when the app looked
    /// for it (`exitCode` is then the job's own; `modelOutput` ends with its log tail).
    var backgroundExited: Bool = false
    /// Ruling 82f: where a background run's output goes (set for every background run).
    var logPath: String? = nil
    /// Clone-and-land: the run executed in the VM against its workspace clones; these are
    /// the changes the host saw (sent as `shell.done.vm_changes` for the backend to land).
    var vmEditRan: Bool = false
    var vmChanges: [WorkspaceChange] = []
    var vmChangesOverflow: Bool = false
    /// Each workspace folder: (real folder, its clone), in clone order (`WorkspaceChange.root`).
    var vmClones: [VMClone] = []
    var logDevice: Int64? = nil
    var logInode: UInt64? = nil
}

/// One chat's shell. Rulings 56 / 62a: NOT a persistent bash — each command
/// runs in a FRESH `/bin/bash --noprofile --norc -c` on a PTY under
/// `sandbox-exec`, and the session carries only the cwd and the model's
/// filtered exported variables between commands (a "persistent cwd + env", not
/// a persistent process). So no function, alias or shell option a command
/// defines can survive to hijack the next one.
///
/// Ruling 62a: there is NO in-band end marker. The run ends when the bash
/// process EXITS (its exit status comes from `waitpid`, which a command can't
/// forge); background jobs remain owned direct children, with status observed through
/// waitpid, never from text the command printed; and the post-command cwd + exports
/// are returned over an app-private
/// pipe (fd 3) written by an EXIT trap. A command can tamper with that report,
/// but it only steers the NEXT command's cwd/env, which are re-validated: a
/// malformed, oversized or missing report, or one naming a directory that no
/// longer exists, keeps the previous cwd/env (F3 falls back if the cwd is gone).
///
/// Ruling 62b: a carried variable is kept only if its name passes a default-deny
/// FAMILY filter (code-loading, config/home/dir, tool-behaviour and shell/libc
/// families are dropped) and its value is within a per-variable / total cap; an
/// activated virtualenv / conda prefix is carried (validated) with its `bin` on
/// PATH.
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
///   Ruling 62d: only its (validated) cwd is carried back, never its exports.
/// - The environment is PATH, HOME, TMPDIR, LANG and TERM=dumb, fixed native
///   home/temp overrides (CFFIXED_USER_HOME, DIRHELPER_USER_DIR_SUFFIX), plus
///   the non-interactive / git hardening (PAGER, NO_COLOR, GIT_*), set fresh for
///   each `bash -c`; functions, aliases and shell options never carry (new
///   process each time), so nothing a prior command left can hijack the next.
/// - The drawer streams into a bounded UI window. Independent model capture keeps up
///   to `modelCaptureCap` (head and rolling tail), redacting contiguous text once and
///   overflow fragments independently (Rulings 62h/82c),
///   then selects diagnostics into the bounded wire payload. Raw capture loss
///   and selection omissions are reported separately. The drawer is a
///   best-effort, fail-closed live view (`RunCollector`).
/// - A timeout or Stop sends SIGTERM to the shell's group and to descendants
///   that left it, SIGKILL after `graceSeconds`; the next command runs in the
///   carried cwd (or a fallback if it is gone).
/// - A password or confirmation prompt left waiting stops the run.
/// - Background runs retain an owned child and its process group in
///   `backgroundJobs`; waitpid supplies the exit/signal status. Stop and
///   `terminate()` kill and reap them, retaining identity until the final signal.
/// - A privileged (`sudo -k …`) run goes through `runPrivileged`: it is an
///   argv (not a shell string) exec'd OUTSIDE the sandbox on its own pty.
///
/// Known gaps (documented): a process that double-forks (its parent exits), or
/// a background process that leaves the group (`setsid` / `setpgid`) before
/// the app has recorded it, escapes the kill — including one started by an
/// ELEVATED run, which then keeps that run's extra sandbox rights; it is still
/// sandboxed, and if it keeps fd 3 open the state report is read best-effort
/// (bounded, never blocking the run). A member recorded before it left the
/// group is still signalled by identity. The setsid-after-registration case is
/// covered; setsid-before-registration is not. Carried env (Ruling 62f) only
/// ever reaches default-profile runs, so a variable the family filter misses
/// can only run code with rights the model already has.
/// The agent's VM as a chat shell uses it: `AgentVMRunner` (a stand-in in tests).
protocol ShellVMRunner: Sendable {
    func run(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]?,
             timeout: TimeInterval, proxy: VMProxySpec?, install: Bool, tickets: [Data],
             onOutput: @escaping @Sendable (Data) -> Void) async -> AgentVMRunner.Output?
    func runEdit(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]?,
                 timeout: TimeInterval, workspace: VMEditRequest, proxy: VMProxySpec?, tickets: [Data],
                 onOutput: @escaping @Sendable (Data) -> Void) async -> AgentVMRunner.Output?
    func stop(runId: String) async
}

extension AgentVMRunner: ShellVMRunner {}

actor ShellSession {
    nonisolated let sessionId: String
    nonisolated let backgroundJobs = BackgroundJobs()

    static let promptRefusal = "Interactive prompt detected"
    static let tccHintText = "macOS privacy protection may be blocking the shell from Desktop, Documents, "
        + "Downloads or iCloud Drive. The shell runs without this app's permissions; allow access for bash "
        + "in System Settings > Privacy & Security, or work in another folder."
    static let maxTimeout: TimeInterval = 30 * 60
    /// Ruling 82c: the model text keeps 64 KiB of head plus a 192 KiB rolling tail.
    static let modelOutputBudget = 65_536 + 196_608

    private let allowedRoots: [URL]
    /// A project's own editable folders (`write_roots`, slice B), canonical as the app
    /// accepted them; nil: the sandbox writes in `allowedRoots`, as before.
    private let writeRoots: [URL]?
    private let hardDeniedWrites: [URL]
    private let home: URL
    private let basePath: String
    private let graceSeconds: TimeInterval
    private let outputCap: Int
    private let modelCaptureCap: Int
    static let defaultModelCaptureCap = 32 * 1_048_576
    static let modelWireCap = 4_000_000
    private let disclaim: DisclaimedSpawn.Disclaim
    /// Test seam (Ruling 47): the program the privileged argv is exec'd as.
    /// Production is `/usr/bin/sudo`; a test substitutes a harmless stand-in
    /// (e.g. `/bin/echo`) to prove the argv reaches it with no shell.
    private let privilegedProgram: String
    private let sessionDir: URL
    private let controlDir: URL
    private let tempDir: URL
    private let nativeTempSuffix: String?
    private let sdkRoot: String?
    private let externalDiffScript: URL
    /// Ruling 77b: an EMPTY template folder (in the never-writable control
    /// folder) for `git init` / `clone`, so they copy no hooks or info files —
    /// those stay denied in a new repository.
    private let gitTemplateDir: URL

    private var lastCwd: String
    /// The session's starting directory — the fallback when the carried cwd no
    /// longer exists (F3 / Ruling 62c).
    private let startDir: String
    /// A notice to surface on the NEXT run's result (e.g. a cwd fallback).
    private var pendingNotice: String?
    /// Ruling 56: the only state carried between commands besides cwd — the
    /// exported variables the model set, already filtered (dangerous names and
    /// the hardened base names dropped). PATH extras are carried separately.
    private var carriedEnv: [String: String] = [:]
    private var carriedPathExtras: [String] = []
    private var activeRunId: String?
    /// The run currently in the agent's VM (Stop interrupts its lane).
    /// Phase I2: VM runs in flight (each on its own lane; they never use this shell).
    private var vmRuns: Set<String> = []
    /// The agent's VM (a stand-in in tests: `useVMRunner`).
    private var vm: any ShellVMRunner = AgentVMRunner.shared
    private var active: (runId: String, process: ShellProcess, collector: RunCollector)?
    private var stopRequested = false
    /// S4b hook (M-1): stops for runs that haven't started yet, oldest first
    /// (bounded). Such a run never starts.
    private var pendingStops: [String] = []
    static let maxPendingStops = 256
    /// S4b test seam: runs after a background child has spawned and before
    /// its job is registered (the window a late stop can land in). Nil in
    /// production.
    private var backgroundExitHook: (@Sendable (String) async -> Void)?

    func setBackgroundExitHookForTesting(_ hook: (@Sendable (String) async -> Void)?) { backgroundExitHook = hook }
    /// Ruling 78g test seam: runs after a git argv run's checks and before git starts (the
    /// window a racing change to .gitmodules lands in). Nil in production.
    private var gitArgvPreLaunchHook: (@Sendable (String) async -> Void)?
    func setGitArgvPreLaunchHookForTesting(_ hook: (@Sendable (String) async -> Void)?) { gitArgvPreLaunchHook = hook }
    private var terminated = false

    init(sessionId: String, allowedRoots: [URL], home: URL, path: String,
         hardDeniedWrites: [URL] = [], writeRoots: [URL]? = nil,
         tempRoot: URL = FileManager.default.temporaryDirectory, graceSeconds: TimeInterval = 2,
         outputCap: Int = 1_048_576, modelCaptureCap: Int? = nil,
         disclaim: @escaping DisclaimedSpawn.Disclaim = DisclaimedSpawn.systemDisclaim,
         privilegedProgram: String = "/usr/bin/sudo",
         backgroundSettleSteps: Int = ShellSession.backgroundSettleSteps) {
        self.privilegedProgram = privilegedProgram
        self.backgroundSettleWindow = max(0, backgroundSettleSteps)
        self.sessionId = sessionId
        self.allowedRoots = allowedRoots
        self.writeRoots = writeRoots
        self.hardDeniedWrites = hardDeniedWrites
        self.home = home
        self.basePath = path
        self.sdkRoot = Self.xcodeSDKRoot(path: path)
        self.graceSeconds = graceSeconds
        self.outputCap = outputCap
        self.modelCaptureCap = modelCaptureCap ?? Self.defaultModelCaptureCap
        self.disclaim = disclaim
        let safeId = String(sessionId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
            .prefix(40))
        sessionDir = tempRoot.appendingPathComponent("aia-shell-\(safeId)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        controlDir = sessionDir.appendingPathComponent("ctrl", isDirectory: true)
        tempDir = sessionDir.appendingPathComponent("tmp", isDirectory: true)
        externalDiffScript = controlDir.appendingPathComponent("git-external-diff.sh")
        gitTemplateDir = controlDir.appendingPathComponent("git-template", isDirectory: true)
        let fm = FileManager.default
        for dir in [sessionDir, controlDir, tempDir, gitTemplateDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        fm.createFile(atPath: externalDiffScript.path, contents: Data(Self.externalDiffSource.utf8),
                      attributes: [.posixPermissions: 0o500])
        nativeTempSuffix = Self.nativeTemporarySuffix(for: tempDir)
        lastCwd = fm.fileExists(atPath: home.path) ? home.path : (allowedRoots.first?.path ?? "/")
        startDir = lastCwd
    }

    // MARK: Public API

    func useVMRunner(_ runner: any ShellVMRunner) {
        vm = runner
    }

    /// Runs the agent's VM may take (it can still decline, and then the host shell runs it).
    static func vmEligible(_ r: ShellRunRequest) -> Bool {
        r.vm && !r.background && !r.privileged && r.extraWritePaths.isEmpty
            && (!r.allowNetwork || r.vmProxy != nil) && !r.allowOpen
            && r.networkProxyPort == nil && r.envOverrides.isEmpty && r.logReadJobId == nil && r.gitArgv.isEmpty
    }

    /// Waits for the host command in this shell to finish (M2: a run that was just stopped
    /// may still be in its SIGTERM→SIGKILL grace). Non-nil: what to answer instead of
    /// running. The wait is a suspension point: a stop for this run lands in `pendingStops`
    /// and a terminate sets `terminated`, so both are checked again afterwards (M2 addendum).
    private func waitForHostShell(_ r: ShellRunRequest, started: Date) async -> ShellRunResult? {
        if activeRunId != nil {
            let deadline = Date().addingTimeInterval(graceSeconds + 0.5)
            while activeRunId != nil, !terminated, !pendingStops.contains(r.runId), Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if terminated {
                return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd,
                                      timedOut: false, stopped: false, refused: "The shell session has ended.",
                                      truncatedBytes: 0)
            }
            if let index = pendingStops.firstIndex(of: r.runId) {
                pendingStops.remove(at: index)
                return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                                      stopped: true, refused: nil, truncatedBytes: 0)
            }
        }
        guard activeRunId == nil else {
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                                  stopped: false,
                                  refused: "Another command is still running in this shell; try again in a few seconds.",
                                  truncatedBytes: 0)
        }
        return nil
    }

    func run(_ r: ShellRunRequest, onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        let started = Date()
        func refuse(_ message: String) -> ShellRunResult {
            ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                           stopped: false, refused: message, truncatedBytes: 0)
        }
        if terminated { return refuse("The shell session has ended.") }
        guard nativeTempSuffix != nil else {
            return refuse("The shell cannot map its private temporary directory to the native macOS temporary root; nothing was run.")
        }
        if let index = pendingStops.firstIndex(of: r.runId) {
            pendingStops.remove(at: index)
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: lastCwd, timedOut: false,
                                  stopped: true, refused: nil, truncatedBytes: 0)
        }
        // Phase I2: a VM run uses its own lane, never this shell, so it neither waits for
        // nor blocks the host command, and several VM runs may overlap.
        let vmEligible = Self.vmEligible(r)
        if !vmEligible, let busy = await waitForHostShell(r, started: started) { return busy }
        guard ShellNetworkScope.valid(port: r.networkProxyPort, environment: r.envOverrides,
                                      network: r.allowNetwork, privileged: r.privileged, allowOpen: r.allowOpen) else {
            return refuse(ShellNetworkScope.refusal)
        }
        do { try ShellToolCaches.prepare(home: home) }
        catch {
            return refuse("The shell tool cache is unsafe or unavailable. Its home/Library/Caches path must contain only owned directories without group/other writes, and com.aiagent.shell must have mode 0700; nothing was run.")
        }
        // Ruling 77f: a grant must not outlive its run (no background job holds one).
        if r.background, !r.extraWritePaths.isEmpty || !r.gitArgv.isEmpty {
            return refuse(Self.backgroundGrantRefusal)
        }
        var logReadPin: JobLog?
        if let jobId = r.logReadJobId {
            guard !r.background, !r.privileged, r.gitArgv.isEmpty, r.extraWritePaths.isEmpty,
                  !r.allowNetwork, !r.allowOpen, r.envOverrides.isEmpty else {
                return refuse("A job log read must be an ordinary sandboxed read-only run.")
            }
            guard let log = jobLogs[jobId], log.isIntact else {
                return refuse("The job log has expired or was replaced; nothing was read.")
            }
            logReadPin = log
        }
        defer { withExtendedLifetime(logReadPin) {} }

        if !r.gitArgv.isEmpty {
            activeRunId = r.runId
            stopRequested = false
            defer { activeRunId = nil; active = nil }
            return await runGitArgv(r, started: started, onOutput: onOutput)
        }

        // A privileged run is an argv, not a command string, and bypasses the
        // persistent shell entirely — route it before the command-string guards.
        if r.privileged {
            activeRunId = r.runId
            stopRequested = false
            defer { activeRunId = nil; active = nil }
            return await runPrivileged(r, started: started, onOutput: onOutput)
        }

        // Ruling 82a: a chat run gets the backend's own character rule (emoji joiners and
        // variation selectors are fine), so an approved command is never refused here.
        if r.sharedTextRule {
            if let problem = ShellCommandText.problem(r.command) { return refuse(problem) }
        } else if !ShellApprovalLatch.isAcceptableCommand(r.command) {
            return refuse("The command contains control characters; nothing was run.")
        }
        guard !r.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return refuse("The command is empty; nothing was run.")
        }
        // Agent environment ("safe now"): a card-free read-only run goes to the agent's Linux
        // VM, the granted folders mounted read-only at the same paths. Its output takes the
        // same capture and redaction as a host run. Not eligible, or no VM: the host engine.
        // A networked run is VM-eligible only with its own egress proxy (the VM's only way out);
        // `allowNetwork` then stays as the approved host fallback when the VM can't run it.
        // A card-free Edit Approved Files run exists only in the VM (with undo): never let it
        // reach the host engine, whatever made it ineligible.
        if r.vmEdit?.required == true, !vmEligible {
            return refuse("This edit needs the agent's environment, which can't run it, so it was not run.")
        }
        if vmEligible {
            let (cwd, cwdNotice) = resolveWorkingDirectory()
            vmRuns.insert(r.runId)
            defer { vmRuns.remove(r.runId) }
            let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
            let sink = VMRunOutput(cap: outputCap, forward: onOutput)
            let output: AgentVMRunner.Output?
            if let edit = r.vmEdit {
                output = await vm.runEdit(runId: r.runId, command: r.command, cwd: cwd,
                                                            allowedRoots: allowedRoots,
                                                            visibleRoots: r.visibleRoots, timeout: timeout,
                                                            workspace: edit, proxy: r.vmProxy,
                                                            tickets: r.macTickets,
                                                            onOutput: { sink.ingest($0) })
            } else {
                output = await vm.run(runId: r.runId, command: r.command, cwd: cwd,
                                                        allowedRoots: allowedRoots,
                                                        visibleRoots: r.visibleRoots, timeout: timeout,
                                                        proxy: r.vmProxy, install: r.vmInstall,
                                                        tickets: r.macTickets,
                                                        onOutput: { sink.ingest($0) })
            }
            if let output {
                let notice = [pendingNotice, cwdNotice, output.notice].compactMap { $0 }.first
                pendingNotice = nil
                var result = vmResult(output, sink: sink, cwd: cwd, notice: notice, started: started)
                if r.vmEdit != nil {
                    result.vmEditRan = true
                    result.vmChanges = output.changes
                    result.vmChangesOverflow = output.changesOverflow
                    result.vmClones = output.clones
                }
                return result
            }
            if r.vmEdit?.required == true {
                return refuse("The agent's environment is unavailable, so this edit (which needs no approval only "
                              + "because it runs there, with undo) was not run.")
            }
            // The VM declined (no VM, or the cwd isn't in a granted folder): the host run below
            // must still say the old working directory is gone (resolving it moved lastCwd).
            if pendingNotice == nil { pendingNotice = cwdNotice }
            // The host shell after all: take its turn like any host command.
            if let busy = await waitForHostShell(r, started: started) { return busy }
            if terminated { return refuse("The shell session has ended.") }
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
        // F3 / Ruling 62c: resolve the cwd before spawning; if the carried one
        // no longer exists, fall back to the session start dir then home and
        // tell the model.
        let (cwd, cwdNotice) = resolveWorkingDirectory()
        let env = commandEnvironment(elevated: elevated).merging(r.envOverrides) { _, override in override }
        let script = framedScript(r)
        let notice = [pendingNotice, cwdNotice].compactMap { $0 }.first
        pendingNotice = nil

        if stopRequested || terminated {
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: true, refused: nil, truncatedBytes: 0, notice: notice)
        }

        // Ruling 62a: an app-private pipe carries the post-command cwd + exports
        // on fd 3. The command can tamper with it — that only steers the NEXT
        // command's cwd/env, which are re-validated — but it can't forge the end
        // of the run or a job pid (no in-band marker).
        // Ruling 82f addendum: a background job's log is created and opened by the app
        // (never followed, never pre-existing) and handed to the job as fd 4; the app reads
        // it only through the fd it keeps, after checking the path is still that file.
        var jobLog: JobLog?
        if r.background {
            guard backgroundJobs.list().count < 50 else {
                return refuse("This chat already has 50 live background jobs; stop one before starting another.")
            }
            guard let log = JobLog.create(at: logURL(for: r.runId).path) else {
                return refuse("The background job's log file could not be created; nothing was run.")
            }
            jobLog = log
        }
        guard let report = StateReportPipe() else { jobLog?.close(); return refuse("The shell could not start (pipe).") }
        let profile = profileMaker(extraWritePaths: resolvedExtra, allowNetwork: r.allowNetwork,
                                   allowOpen: r.allowOpen, networkProxyPort: r.networkProxyPort)
        let launched = ShellProcess.launch(script: script, environment: env, workingDirectory: cwd,
                                           childFd3: report.childFd, childFd4: jobLog?.fd, disclaim: disclaim,
                                           profile: profile)
        report.closeChildEnd()
        if let jobLog {
            if case .success = launched { keepJobLog(jobLog, runId: r.runId) } else { jobLog.close() }
        }
        let process: ShellProcess
        switch launched {
        case .success(let p): process = p
        case .failure(.disclaim): report.cancel(); return refuse(ShellRunner.disclaimUnavailableError)
        case .failure(.pty): report.cancel(); return refuse("The shell could not start: no terminal is available.")
        case .failure(.spawn(let e)): report.cancel(); return refuse("The shell could not start (error \(e)).")
        }

        if r.background {
            // Keep the actual command shell as an owned child. Its exit status is
            // waitpid metadata, never an in-band marker or an orphan's guessed status.
            report.cancel()
            if let hook = backgroundExitHook { await hook(r.runId) }
            var job = BackgroundJobs.Job(
                runId: r.runId, pid: process.pid, command: r.command, startedAt: started,
                logPath: logURL(for: r.runId).path, identity: process.leaderIdentity,
                leader: process.leaderIdentity)
            job.cwd = cwd
            backgroundJobs.adopt(job, process: process)
            // Preserve early-failure reporting, using the owned child's real status.
            for _ in 0..<backgroundSettleWindow {
                if backgroundJobs.job(runId: r.runId)?.running == false || stopRequested || terminated { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if stopRequested || terminated {
                await backgroundJobs.stop(runId: r.runId, grace: graceSeconds)
                return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd,
                                      timedOut: false, stopped: true, refused: nil, truncatedBytes: 0)
            }
            let ended = backgroundJobs.job(runId: r.runId)
            let exited = ended?.running == false
            return ShellRunResult(exitCode: exited ? ended?.exitCode : nil,
                                  durationMs: Self.ms(since: started), cwd: cwd,
                                  timedOut: false, stopped: false, refused: nil, truncatedBytes: 0,
                                  backgroundPid: exited ? nil : process.pid, notice: notice,
                                  modelOutput: exited ? jobLog?.tail(limit: Self.logTailBytes) ?? JobLog.replacedText : "",
                                  signal: exited ? ended?.signal : nil, backgroundExited: exited,
                                  logPath: jobLog?.path, logDevice: jobLog.map { Int64($0.device) },
                                  logInode: jobLog.map { UInt64($0.inode) })
        }

        let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
        let (end, collector) = await perform(in: process, timeout: timeout, runId: r.runId,
                                             cap: outputCap, forward: onOutput, capture: false, detectPrompts: true)
        var exitCode: Int32?
        var signal: Int32?
        var newCwd = cwd
        if end != .exited { newCwd = ProcessTree.workingDirectory(of: process.pid) ?? cwd }
        let status = await process.terminate(grace: end == .exited ? 0 : graceSeconds,
                                             keepGroups: backgroundJobs.groupIds)
        if end == .exited {
            exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
        }
        signal = status.flatMap(ShellProcess.signal(fromWaitStatus:))

        // Adopt the post-command cwd + exports only from a well-formed report
        // whose cwd still exists; otherwise keep the previous cwd/env (a forged,
        // truncated, oversized or missing report changes nothing). Elevated runs
        // (Ruling 62d) adopt only the cwd, never the env.
        if let state = report.read(), let adopted = adoptableCwd(state.cwd) {
            newCwd = adopted
            if !elevated { updateCarried(from: withoutOverrides(state.env, r.envOverrides)) }
        }
        lastCwd = newCwd

        let modelOutput = collector.modelOutput
        // Ruling 78h: pending rebase/cherry-pick exec lines: a fixed warning for the model,
        // the lines themselves in the drawer only.
        var execWarning: String?
        if let pending = Self.pendingExecLines(cwd: newCwd) {
            execWarning = Self.rebaseExecWarning
            onOutput("\n[" + Self.rebaseExecWarning + "]\n" + pending)
        }
        let hint = [Self.commandHint(output: modelOutput, command: r.command, cwd: newCwd, home: home,
                                     exitCode: exitCode), execWarning,
                    r.networkProxyPort != nil && exitCode != 0 ? ShellNetworkScope.hint : nil].compactMap { $0 }.joined(separator: "\n")
        return ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: newCwd,
                                    timedOut: end == .timeout, stopped: end == .stopped,
                                    refused: end == .prompt ? Self.promptRefusal : nil,
                                    truncatedBytes: collector.truncated, hint: hint.isEmpty ? nil : hint,
                                    resolvedExtraWritePaths: resolvedExtra.map(\.path),
                                    notice: notice, modelOutput: modelOutput,
                                    modelOutputTruncatedBytes: collector.modelOutputTruncatedBytes,
                                    modelOutputHasGaps: collector.modelOutputHasGaps,
                                    modelOutputOmittedBytes: collector.modelOutputOmittedBytes, signal: signal)
    }

    /// Ruling 78h: the fixed, model-visible warning.
    static let rebaseExecWarning = "A rebase or cherry-pick is in progress with commands that will run when you continue."

    /// A VM run's result: the raw output streamed through one RunCollector exactly like a
    /// host run's (Ruling 62h: one redaction pass over the raw capture, the cap applied).
    private func vmResult(_ output: AgentVMRunner.Output, sink: VMRunOutput, cwd: String, notice: String?,
                          started: Date) -> ShellRunResult {
        let end: RunCollector.End = output.timedOut ? .timeout : output.stopped ? .stopped : .exited
        sink.finish(end)
        let collector = sink.collector
        return ShellRunResult(exitCode: end == .exited ? output.exitCode : nil,
                              durationMs: Self.ms(since: started), cwd: cwd, timedOut: output.timedOut,
                              stopped: output.stopped, refused: nil, truncatedBytes: collector.truncated,
                              notice: notice, modelOutput: collector.modelOutput,
                              modelOutputTruncatedBytes: collector.modelOutputTruncatedBytes,
                              modelOutputHasGaps: collector.modelOutputHasGaps,
                              modelOutputOmittedBytes: collector.modelOutputOmittedBytes, signal: output.signal)
    }

    /// Ruling 78h: the exec lines (redacted, at most 20) of a rebase or cherry-pick in
    /// progress in the repository `cwd` is in, for the drawer; nil when there are none. A
    /// todo or opts file that can't be read safely (a symlink, a hard link) counts as one.
    static func pendingExecLines(cwd: String) -> String? {
        guard let gitDir = repositoryGitDir(from: cwd) else { return nil }
        var lines: [String] = []
        var unreadable = false
        for name in ["rebase-merge/git-rebase-todo", "sequencer/todo", "rebase-merge/opts", "sequencer/opts"] {
            let path = gitDir + "/" + name
            guard lexists(path) else { continue }
            guard let bytes = readUntouchedFile(path, limit: 262_144) else { unreadable = true; continue }
            for raw in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                let isExec = line == "exec" || line == "x" || line.hasPrefix("exec ") || line.hasPrefix("x ")
                    || line.hasPrefix("exec\t") || line.hasPrefix("x\t")
                    || (name.hasSuffix("opts") && line.lowercased().contains("exec"))
                if isExec { lines.append(line) }
            }
        }
        guard !lines.isEmpty || unreadable else { return nil }
        var shown = lines.prefix(20).joined(separator: "\n")
        if lines.count > 20 { shown += "\n… \(lines.count - 20) more" }
        if unreadable { shown += (shown.isEmpty ? "" : "\n") + "(a todo file couldn't be read safely; check it in Terminal)" }
        return ShellRedactor.shared.modelText(raw: Array((shown + "\n").utf8), truncatedBytes: 0).text
    }

    /// The git folder of the repository `cwd` is in: the nearest `.git` folder, or the one
    /// a gitfile names (read as an untouched file); nil when there is none.
    static func repositoryGitDir(from cwd: String) -> String? {
        var dir = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        for _ in 0..<64 {
            let dotGit = dir.appendingPathComponent(".git").path
            var st = stat()
            if lstat(dotGit, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFDIR { return dotGit }
                guard (st.st_mode & S_IFMT) == S_IFREG, let bytes = readUntouchedFile(dotGit, limit: 4096) else { return nil }
                let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.hasPrefix("gitdir: ") else { return nil }
                let target = String(text.dropFirst("gitdir: ".count))
                return target.hasPrefix("/") ? target : dir.appendingPathComponent(target).standardizedFileURL.path
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
        return nil
    }

    /// Ruling 82f: 50 ms steps a just-started background job gets to show it failed at once.
    static let backgroundSettleSteps = 4
    /// This session's early-exit window, in 50 ms steps (the app: 4, 200 ms). A test that must see
    /// an immediate failure as exited on a loaded machine passes a longer one; it ends at the exit.
    private let backgroundSettleWindow: Int
    /// Ruling 82f: how much of a job's log end is shown when it exited at once.
    static let logTailBytes = 16_384

    /// The owned background child's actual waitpid exit status, or nil.
    nonisolated func jobExitCode(runId: String) -> Int32? {
        backgroundJobs.job(runId: runId)?.exitCode
    }

    /// Ruling 82f: the app-held logs of this session's background jobs (bounded).
    private var jobLogs: [String: JobLog] = [:]
    private var jobLogOrder: [String] = []
    static let maxHeldJobLogs = 64

    private func keepJobLog(_ log: JobLog, runId: String) {
        jobLogs[runId] = log
        jobLogOrder.append(runId)
        while jobLogOrder.count > Self.maxHeldJobLogs,
              let ended = jobLogOrder.first(where: { $0 != runId && backgroundJobs.job(runId: $0)?.running != true }) {
            dropJobLog(ended)
        }
    }

    /// M4: job logs are capped at `jobLogCap` with two-file rotation (`<log>.1` holds the
    /// previous part), keeping the tail. Called on every jobs poll (about once a second),
    /// so a log can briefly exceed the cap by what a job writes between polls.
    static let jobLogCap = 8 * 1_048_576

    func rotateJobLogs() async {
        for (runId, log) in jobLogs {
            if backgroundJobs.job(runId: runId) == nil, log.isEnded { continue }
            log.rotateIfNeeded(cap: Self.jobLogCap)
        }
    }

    private func dropJobLog(_ runId: String) {
        // A current read may still hold this descriptor. Last-owner deinit closes it.
        jobLogs.removeValue(forKey: runId)
        jobLogOrder.removeAll { $0 == runId }
    }

    /// Ruling 82f addendum: a file a sandboxed run could have touched is read only when it
    /// is, without following a symlink, a regular file of this user with one link (never a
    /// hard link to someone else's file); nil otherwise.
    static func readUntouchedFile(_ path: String, limit: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == getuid()
        else { return nil }
        var buffer = [UInt8](repeating: 0, count: max(0, min(limit, Int(st.st_size))))
        let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        return n >= 0 ? Array(buffer.prefix(n)) : nil
    }

    /// S4b hook: `env_overrides` are for their one run. A variable the report
    /// still shows with its override value goes back to what the session
    /// carried before (nothing, if it carried none), so it never sticks.
    private func withoutOverrides(_ exported: [String: String], _ overrides: [String: String]) -> [String: String] {
        var env = exported
        for (key, value) in overrides where env[key] == value {
            env[key] = key == "PATH" ? nextCommandPath() : carriedEnv[key]
        }
        return env
    }

    /// S4b hook (I-1): every PATH entry the next default-profile command's
    /// PATH is built from (`shell.done.path`): the carried extras, unfiltered
    /// and in order, then the base PATH. The launch drops extras that don't
    /// exist yet, but the backend must see them all: one may appear later
    /// (Ruling 58 cards programs from writable folders).
    /// Ruling 82e: the names (never values) of the variables the next default run carries.
    func carriedVariableNames() async -> [String] {
        Array(carriedEnv.keys.sorted().prefix(128))
    }

    func nextCommandPath() -> String {
        carriedPathExtras.isEmpty ? basePath : (carriedPathExtras + [basePath]).joined(separator: ":")
    }

    /// S4b hook (M-5): start this (fresh) session in `directory` instead of
    /// home. Only an absolute, usable directory with no `.`/`..` components is
    /// taken; false otherwise (the cwd is unchanged).
    func adoptWorkingDirectory(_ directory: String) -> Bool {
        guard let usable = adoptableCwd(directory) else { return false }
        lastCwd = usable
        return true
    }

    // MARK: cwd resolution (F3 / Ruling 62c)

    /// The directory the next command runs in: the carried cwd if it still
    /// exists and is a readable directory, else the session start dir, else
    /// home, else `/`. Returns a notice when it had to fall back.
    private func resolveWorkingDirectory() -> (String, String?) {
        if Self.isUsableDirectory(lastCwd) { return (lastCwd, nil) }
        for fallback in [startDir, home.path] where Self.isUsableDirectory(fallback) {
            lastCwd = fallback
            return (fallback, "The previous working directory no longer exists; now in \(fallback).")
        }
        lastCwd = "/"
        return ("/", "The previous working directory no longer exists; now in /.")
    }

    /// The report's cwd, if it is an ABSOLUTE usable directory with no `.` /
    /// `..` components (B-M2: a relative one would resolve against the app's
    /// own cwd); else nil → keep the previous cwd.
    private func adoptableCwd(_ cwd: String) -> String? {
        guard cwd.hasPrefix("/"),
              !cwd.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        return Self.isUsableDirectory(cwd) ? cwd : nil
    }

    private static func isUsableDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
        return access(path, R_OK | X_OK) == 0
    }

    // MARK: Fresh-process execution (Ruling 56)

    /// The sandbox profile builder for a run.
    private func profileMaker(extraWritePaths: [URL], allowNetwork: Bool,
                              allowOpen: Bool, gitCreation: URL? = nil,
                              gitConfigWrites: [URL] = [], networkProxyPort: Int? = nil) -> (String) -> String {
        let (roots, home, temp, control) = (writeRoots == nil ? allowedRoots : [], self.home, tempDir, controlDir)
        let fixed = writeRoots?.map(\.path) ?? []
        let denied = hardDeniedWrites + [control]
        return { tty in
            SandboxProfile.make(writeRoots: roots, deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extraWritePaths, allowNetwork: allowNetwork, allowOpen: allowOpen,
                                tempDirectory: temp, ttyPath: tty, hardDeniedWrites: denied,
                                gitCreation: gitCreation, gitConfigWrites: gitConfigWrites,
                                toolCacheRoot: ShellToolCaches.root(home: home), networkProxyPort: networkProxyPort,
                                resolvedWriteRoots: fixed)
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

    /// The `-c` script (Ruling 62a: no in-band marker). Hardening runs, then an
    /// EXIT trap writes the post-command cwd + exports to the app-private fd 3,
    /// then the command runs. The run ends when this bash process EXITS; its
    /// exit status comes from `waitpid`, so the command can't forge it. A
    /// background command runs in this owned child with stdout/stderr redirected
    /// to its log and fd 3 closed; it never updates the chat's cwd or exports.
    private func framedScript(_ r: ShellRunRequest) -> String {
        // The report: a magic header, then `NAME=VALUE\0` for every exported
        // variable (the cwd is `PWD`) — all on fd 3. Written by the EXIT trap so
        // it reflects the final cwd/env and can't be ended early. B-M3: the env
        // comes from `/usr/bin/env -0` by absolute path (no function can shadow
        // it, and there is no word splitting, so `IFS` or a function named
        // `printf`/`compgen` can't corrupt it).
        let report = "{ builtin printf '\(Self.reportMagic)\\0'; /usr/bin/env -0; } >&3 2>/dev/null"
        let trap = "trap \(Self.quoted(report)) EXIT\n"
        if r.background {
            return "exec </dev/null >&4 2>&1 3>&- 4>&-\n"
                + Self.startupScript + "\n" + r.command + "\n"
        }
        return Self.startupScript + "\n" + trap + r.command + "\n"
    }

    /// Magic header that begins a well-formed state report; a report without it
    /// (garbage a command wrote to fd 3) is ignored.
    static let reportMagic = "AIA1"

    /// Updates the carried env from a command's exported vars (Ruling 62b):
    /// default-deny by family — a variable is kept only if its name is carriable
    /// and its value is within the per-variable cap, with a total budget. PATH
    /// is reduced to directories the command added that still exist, and an
    /// activated virtualenv / conda prefix is carried (validated) so
    /// `source .venv/bin/activate` keeps working.
    private func updateCarried(from exported: [String: String]) {
        var carried: [String: String] = [:]
        var total = 0
        // VIRTUAL_ENV / CONDA_PREFIX are handled (validated) below, never here.
        for (key, value) in exported where Self.isCarriableEnvName(key) && !Self.venvNames.contains(key) {
            guard value.utf8.count <= Self.maxEnvValueBytes else { continue }
            if total + value.utf8.count > Self.maxEnvTotalBytes { continue }
            total += value.utf8.count
            carried[key] = value
        }
        var pathExtras: [String] = []
        // Venv / conda: carry the prefix only when it is a real environment, and
        // put its bin on PATH. These names are otherwise dropped by the family
        // filter (they end in `_ENV` / `_PREFIX` → fine) so handle them here.
        for key in Self.venvNames {
            guard let prefix = exported[key], Self.isVirtualEnv(prefix) else { continue }
            carried[key] = prefix
            pathExtras.append(prefix + "/bin")
        }
        carriedEnv = carried
        let baseDirs = Set(basePath.split(separator: ":").map(String.init))
        if let path = exported["PATH"] {
            pathExtras += path.split(separator: ":").map(String.init)
                .filter { !$0.isEmpty && !baseDirs.contains($0) }
        }
        var seen = Set<String>()
        carriedPathExtras = pathExtras.filter { seen.insert($0).inserted }
    }

    static let maxEnvValueBytes = 32 * 1024
    static let maxEnvTotalBytes = 256 * 1024
    static let venvNames = ["VIRTUAL_ENV", "CONDA_PREFIX"]

    /// A directory that looks like a Python virtualenv / conda prefix: it exists
    /// and contains `bin/python*` (Ruling 62b).
    static func isVirtualEnv(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
        let bin = path + "/bin"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: bin) else { return false }
        return entries.contains { $0 == "python" || $0.hasPrefix("python") }
    }

    /// Ruling 62b: default-deny by FAMILY. A carried variable is kept only if its
    /// name is a plain identifier (≤128 chars) AND does not match any risky
    /// family — names that load code, point at config/home/dirs, change tool
    /// behaviour, or are shell/libc internals. Everything unknown is dropped.
    static func isCarriableEnvName(_ name: String) -> Bool {
        guard Self.envNamePattern.firstMatch(
            in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil else { return false }
        if neverCarried.contains(name) { return false }
        if archiveToolVariables.contains(name.uppercased()) { return false }
        let u = name.uppercased()
        if programVariables.contains(u) || u.hasPrefix("PKG_CONFIG") { return false }
        for suffix in ["LIB", "LIBS", "PATH", "PATHS", "_HOME", "HOME", "RC", "RCFILE", "OPTS", "OPTIONS",
                       "FLAGS", "ARGS", "_SHELL", "SHELL", "PRELOAD", "CONFIG", "DIR", "DIRS",
                       // Ruling 62f: names that select a program or load code.
                       "_LIBRARY", "LIBRARY", "INIT", "RUNTIME", "_WRAPPER", "WRAPPER", "_EXEC", "EXEC", "_EXE",
                       "_PROGRAM", "PROGRAM", "_COMMAND", "COMMAND", "_CMD", "CMD", "_BIN", "_BINARY",
                       "_INTERPRETER", "_TOOL", "LAUNCHER", "EDITOR", "EDIT", "INPUTS", "HOOKS", "HOOK",
                       "PROFILE", "PROFILE_USER", "PROFILE_SITE",
                       // Final verification: names that pick a pager, browser, interpreter,
                       // password helper, diff program or interpreter version.
                       "PAGER", "BROWSER", "PYTHON", "ASKPASS", "DIFF", "_VERSION", "_ENVIRONMENT", "_PROCESS_START",
                       // Ruling 77e: names an archive / sync tool reads as options or a program.
                       "RSH", "OPT"]
        where u.hasSuffix(suffix) { return false }
        if u.contains("_CONFIG") || u.contains("CONFIG_") || u.contains("CACHE") { return false }
        for prefix in ["LD_", "DYLD_", "BASH", "ENV", "GIT_", "PYTHON", "PERL", "RUBY", "GEM_", "BUNDLE_",
                       "NODE_", "NPM_", "YARN_", "PNPM_", "PIP_", "POETRY_", "HOMEBREW_", "CARGO_", "RUSTUP_", "GO", "JAVA_", "JDK_",
                       "MAVEN", "GRADLE", "CLASSPATH", "LESS", "PAGER", "MANPAGER", "EDITOR", "VISUAL", "XDG_",
                       "ZDOTDIR", "INPUTRC", "TERMINFO", "TERMCAP", "MAN", "MAKE", "CC", "CXX", "CPP", "CFLAGS",
                       "LDFLAGS", "SSL_", "CURL", "REQUESTS_", "HTTP", "HTTPS", "FTP", "ALL_PROXY", "NO_PROXY",
                       "SSH_", "GPG", "GNUPG", "TZ", "LC_", "LANG", "HOME", "TMPDIR", "PS1", "PS2", "PS3", "PS4",
                       "PROMPT", "IFS", "CDPATH", "GLOBIGNORE", "HIST", "SHELLOPTS", "BASHOPTS", "POSIXLY",
                       "MALLOC", "OBJC_", "__CF", "CFFIXED", "DIRHELPER_", "DISPLAY", "LUA", "OPENSSL", "AUTH", "KUBE",
                       "AWS_SHARED", "AWS_CONFIG", "DOCKER_", "TERM",
                       // Ruling 62f (+ verifier B's list): tool / interpreter families.
                       "UV_", "TK_", "TCL_", "RUSTC", "RUST", "SWIFT", "VIM", "EXINIT", "GVIM", "EMACS", "CMAKE",
                       "SDKROOT", "TOOLCHAINS", "BROWSER", "R_PROFILE", "R_ENVIRON", "TEX", "DOTNET", "CONDA_",
                       "TMOUT", "SVN_", "FZF_", "MAKE", "PKG_CONFIG"]
        where u.hasPrefix(prefix) { return false }
        if u == "ENV" || u == "TERM" { return false }
        return true
    }

    private static let envNamePattern = try! NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z0-9_]{0,127}$")

    /// Ruling 62f: make's implicit program variables and other bare tool names
    /// (`make clean` runs `$(RM)`, a build runs `$(CC)`, …).
    static let programVariables: Set<String> = [
        "AR", "AS", "LD", "NM", "RM", "CC", "CXX", "CPP", "FC", "F77", "STRIP", "RANLIB", "OBJCOPY", "OBJDUMP",
        "LEX", "YACC", "M4", "MAKE", "INSTALL", "PC", "CO", "GET", "MAKEINFO", "TEX", "WEAVE", "TANGLE", "CWEAVE",
        "CTANGLE", "TEXI2DVI", "LINT", "GPERF", "BISON", "FLEX", "SED", "AWK", "SHELL", "PERL", "PYTHON", "RUBY",
        "NODE", "JAVA", "GO", "CARGO", "SUDO", "SSH", "SCP", "RSYNC", "GIT", "CURL", "WGET", "TAR", "ZIP", "UNZIP"]

    // MARK: Extra write path validation (I7)

    /// Validates an approved extra-write path and returns the VALIDATED resolved
    /// URL (passed straight to the sandbox — no re-resolution, closing the
    /// TOCTOU window). Refused when:
    /// - any component of the as-written path that lies inside a writable root
    ///   is a symlink (one the sandbox could have planted since approval) —
    ///   checked on the normalised path so a case variant or `/private` spelling
    ///   can't skip the walk (APFS is case-insensitive);
    /// - the resolved path lands under a denied subtree (home dotfiles, `~/.ssh`,
    ///   `~/Library`, `.git/…`, …) without naming exactly that denied path
    ///   (inside `~/Library/Mobile Documents` or `~/Library/CloudStorage` is not a denied
    ///   subtree: Ruling 84c).
    private func validateExtraWritePath(_ url: URL, gitArgvRun: Bool = false) -> Outcome<URL> {
        guard url.isFileURL else { return .failure("approved path is not a file path") }
        let lexical = url.standardizedFileURL.path
        guard lexical.hasPrefix("/") else { return .failure("approved path is not absolute") }

        // Walk every component of the as-written path; the first one inside a
        // WRITABLE location (an allowed root OR the session tempDir — F4) that
        // is a symlink is a refusal. Comparison is normalised (realpath of the
        // resolvable prefix, case-folded, /private stripped).
        let walkRoots = allowedRoots + [tempDir]
        var prefix = ""
        var sawSymlink = false
        for component in lexical.split(separator: "/") {
            prefix += "/" + component
            if Self.pathIsInsideAnyRoot(prefix, roots: walkRoots), isSymlink(prefix) { sawSymlink = true; break }
        }
        let resolved = SandboxProfile.canonicalPath(lexical).map { URL(fileURLWithPath: $0) } ?? url.standardizedFileURL
        let resolvedPath = resolved.path
        // A symlink in any writable component, OR any divergence between the
        // resolved and as-written paths (after normalising the known system
        // symlinks /tmp,/var,/etc → /private/…), means the approved spelling is
        // not where the write would land (F4 / I7).
        if sawSymlink || Self.normalise(resolvedPath) != Self.normalise(lexical) {
            return .failure("approved path resolves elsewhere")
        }
        // A home dotfile/dotfolder: allow naming EXACTLY one top-level dot entry
        // (`~/.zshrc`), but refuse anything BELOW a home dot-directory
        // (`~/.gnupg/gpg.conf`) — the owner named the file, not the directory
        // the sandbox protects (F4).
        let r = Self.normalise(resolvedPath)
        if let h = SandboxProfile.canonicalPath(home.path).map(Self.normalise), r.hasPrefix(h + "/.") {
            let rest = r.dropFirst(h.count + 1)                      // ".zshrc" or ".gnupg/gpg.conf"
            if rest.contains("/") { return .failure("approved path resolves into a protected folder") }
        }
        // Never re-open a concrete denied subtree (~/.ssh, ~/.config, ~/Library)
        // from inside it. Ruling 84c (83e): inside `~/Library/Mobile Documents` and
        // `~/Library/CloudStorage` (iCloud Drive, file providers) a grant is an ordinary one,
        // after the same resolved-path and symlink checks above; the profile still denies the
        // `.git`, auto-run and `HEAD` paths there.
        for denied in deniedResolvedPaths() {
            let d = Self.normalise(denied)
            if SandboxProfile.isInsideLibraryCarveOut(r, deniedRoot: d) { continue }
            if SandboxProfile.isInsideToolCache(r, deniedRoot: d) { continue }
            if r.hasPrefix(d + "/") { return .failure("approved path resolves into a protected folder") }
        }
        // Ruling 77: a folder grant is a subtree grant: never one that is or
        // contains home, `/`, `/Users`, `/Volumes`, `/private`, `/Library`,
        // `/System`, `/Applications` or a denied subtree root.
        if SandboxProfile.isGrantFolder(resolved), let broad = Self.broadGrantRoot(resolvedPath, home: home.path) {
            return .failure(Self.broadGrantRefusal + " (\(broad))")
        }
        // Ruling 77j (M2): nothing in a system or program folder or a base-PATH folder,
        // not even one file (a program the owner runs could be replaced).
        if let root = Self.refusedGrantRoot(resolvedPath, home: home.path, pathDirs: basePathDirs, userTemp: Self.userTemp)
            ?? Self.refusedGrantRoot(lexical, home: home.path, pathDirs: basePathDirs, userTemp: Self.userTemp) {
            return .failure(Self.programFolderRefusal + " (\(root))")
        }
        // Ruling 77j (M3): an existing protected folder is never granted whole.
        var isDir: ObjCBool = false
        if SandboxProfile.isProtected(resolved, deniedWrites: SandboxProfile.defaultDeniedWrites(home: home)),
           FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDir), isDir.boolValue {
            return .failure("approved path is a protected folder; name the specific files instead")
        }
        // Ruling 77j: inside a `.git` only git itself writes (the argv runs, Rulings 77f/77g).
        if !gitArgvRun, SandboxProfile.isGitDirectory(resolved) || SandboxProfile.isInsideGitDir(resolvedPath) {
            return .failure("approved path is inside a repository's .git folder, which only git itself writes")
        }
        return .success(resolved)
    }

    static let programFolderRefusal = "approved path is in a system or program folder, or a folder on the shell's "
        + "PATH, so it can't be granted"

    static let broadGrantRefusal = "approved folder is or contains your home folder, a system folder or a "
        + "protected folder; name the specific files instead"

    /// Ruling 77/77g: the folders a grant may never be or contain (shared with the
    /// backend through tests/fixtures/shell/grant_rules.json).
    static let refusedGrantRoots = [
        "/", "/Users", "/Volumes", "/private", "/Library", "/System", "/Applications", "/System/Volumes",
        SandboxProfile.dataVolume, "/opt/homebrew", "/usr/local", "/usr", "/opt", "/var", "/etc", "/bin", "/sbin",
        "/cores", "/private/var", "/private/etc", "/private/tmp",
    ]

    /// The refused root a folder grant at `path` would cover (equal to or containing
    /// it, in any spelling), or nil. Pure path logic.
    static func broadGrantRoot(_ path: String, home: String) -> String? {
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        let roots = refusedGrantRoots + [home] + SandboxProfile.defaultDeniedWrites(home: homeURL)
            .filter { $0.lastPathComponent != SandboxProfile.dotEntriesComponent }.map(\.path)
        let forms = Set([normalise(path), path.lowercased()].map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        for r in forms {
            for root in roots {
                for spelling in Set([root, SandboxProfile.canonicalPath(root) ?? root]) {
                    for n in Set([normalise(spelling), spelling.lowercased()]) {
                        if r == "/" || r == n || n.hasPrefix(r + "/") { return root }
                    }
                }
            }
        }
        return nil
    }

    static func isBroadGrant(_ path: String, home: String, pathDirs: [String] = [],
                             userTemp: String = ShellSession.userTemp) -> Bool {
        broadGrantRoot(path, home: home) != nil
            || refusedGrantRoot(path, home: home, pathDirs: pathDirs, userTemp: userTemp) != nil
    }

    /// Ruling 77j (M2): no grant at all (an exact file included) at or under these, in
    /// any spelling; the per-user temporary folder (`userTemp`, which holds the session's
    /// own temp folder) is the one exception under /private/var.
    static let refusedGrantSubtrees = ["/usr", "/bin", "/sbin", "/opt", "/Applications", "/Library", "/System",
                                       "/private/etc", "/private/var", "/etc", "/var"]

    /// The per-user temporary folder (`_CS_DARWIN_USER_TEMP_DIR`, resolved; the backend's
    /// `classifier.user_temp_dir` reads the same value).
    static let userTemp: String = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let folder = length > 0 && length <= buffer.count ? String(cString: buffer) : FileManager.default.temporaryDirectory.path
        return SandboxProfile.canonicalPath(folder) ?? folder
    }()

    /// Ruling 77j (M2): the refused folder `path` (a file or a folder) lies in: a system or
    /// program folder, or a folder on the base PATH (`pathDirs`); nil if a grant may name
    /// it. Pure path logic, shared with the backend (`classifier.refused_grant_root`)
    /// through tests/fixtures/shell/grant_rules.json.
    static func refusedGrantRoot(_ path: String, home: String, pathDirs: [String], userTemp: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let p = trimmedForm(path)
        func under(_ base: String) -> Bool {
            Set([base, SandboxProfile.canonicalPath(base) ?? base]).contains { spelling in
                let b = trimmedForm(spelling)
                return b == "/" || p == b || p.hasPrefix(b + "/")
            }
        }
        for dir in pathDirs where dir.hasPrefix("/") && dir != "/" && under(dir) { return dir }
        if userTemp.hasPrefix("/"), userTemp != "/", under(userTemp) { return nil }
        return refusedGrantSubtrees.first(where: under)
    }

    private static func trimmedForm(_ path: String) -> String {
        let n = normalise(path)
        return n.count > 1 && n.hasSuffix("/") ? String(n.dropLast()) : n
    }

    /// The base PATH's folders (absolute entries only).
    private var basePathDirs: [String] { basePath.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") } }

    /// Resolved concrete denied subtrees (the named directories; the home
    /// dotfile family is handled separately in the caller).
    private func deniedResolvedPaths() -> [String] {
        SandboxProfile.defaultDeniedWrites(home: home)
            .filter { $0.lastPathComponent != SandboxProfile.dotEntriesComponent }
            .compactMap { SandboxProfile.canonicalPath($0.path) }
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
        // Ruling 77b: case-fold first (APFS), then the `/System/Volumes/Data`
        // firmlink and the `/private` forms of /tmp, /var and /etc.
        var p = path.lowercased()
        let data = SandboxProfile.dataVolume.lowercased()
        if p == data { p = "/" } else if p.hasPrefix(data + "/") { p = String(p.dropFirst(data.count)) }
        for sys in ["/private/tmp", "/private/var", "/private/etc"] where p == sys || p.hasPrefix(sys + "/") {
            p = String(p.dropFirst("/private".count))
        }
        return p
    }

    /// Stops the foreground run with this id, or the background job it started.
    /// S4b hook (M-1): a stop for a run that hasn't started yet is remembered,
    /// and that run never starts; one that lands after a background run's shell
    /// exited kills the job as soon as it is registered.
    func stop(runId: String) async {
        if vmRuns.contains(runId) {
            await vm.stop(runId: runId)
            return
        }
        if activeRunId == runId {
            stopRequested = true
            if let active, active.runId == runId { active.process.queue.async { active.collector.finish(.stopped) } }
            return
        }
        if backgroundJobs.job(runId: runId) != nil {
            await backgroundJobs.stop(runId: runId, grace: graceSeconds)
            return
        }
        pendingStops.append(runId)
        if pendingStops.count > Self.maxPendingStops { pendingStops.removeFirst() }
    }

    /// Ends the session: kills the foreground run and every background job;
    /// later runs are refused.
    func terminate() async {
        guard !terminated else { return }
        terminated = true
        stopRequested = true
        for runId in vmRuns { await vm.stop(runId: runId) }
        let running = active
        if let running { running.process.queue.async { running.collector.finish(.stopped) } }
        await backgroundJobs.stopAll(grace: graceSeconds)
        if let running { await running.process.terminate(grace: graceSeconds, keepGroups: []) }
        for runId in Array(jobLogs.keys) { dropJobLog(runId) }
        try? FileManager.default.removeItem(at: sessionDir)
    }

    // MARK: Repository creation (Ruling 77f)

    static let backgroundGrantRefusal = "A command that writes outside the allowed folders or creates a "
        + "repository can't run in the background; nothing was run."
    static let gitCreationRefusal = "This repository-creating run was refused: only a plain `git init <dir>` or "
        + "`git clone <https-url, or a working copy's .git inside your folders> <dir>` into a new folder can run."

    /// The options a repository-creating run may carry (flags, and those taking a value).
    static let gitCreationOptions: [String: (flags: Set<String>, valued: Set<String>)] = [
        "init": (["-q", "--quiet"], ["-b", "--initial-branch"]),
        "clone": (["-q", "--quiet", "--single-branch"], ["-b", "--branch", "--depth", "-o", "--origin"]),
    ]

    private static func lexists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    struct GitCreationPlan: Equatable {
        let arguments: [String]
        let destination: URL
        let gitDir: URL
    }

    /// Ruling 77g (J1): `git config` keys a grant may write (none can run a program).
    static let gitConfigSafeKeys: Set<String> = [
        "user.name", "user.email", "init.defaultbranch", "pull.rebase", "pull.ff", "push.default",
        "push.autosetupremote", "fetch.prune", "core.autocrlf", "core.eol", "merge.conflictstyle",
        "rerere.enabled", "rebase.autostash", "diff.renames", "log.date",
    ]
    static let gitConfigSafeSubsectionKeys: [String: Set<String>] = [
        "branch": ["remote", "merge", "rebase", "description"],
        "remote": ["url", "pushurl", "fetch", "prune", "tagopt"],
    ]
    /// Ruling 77h: the exact argv a config-writing git subcommand may take (identical to the
    /// backend's `command_parts.GIT_CONFIG_TABLES`; pinned by tests/fixtures/shell/grant_rules.json).
    struct GitArgvTable {
        let flags: Set<String>
        var valued: Set<String> = []
        var eqOnly: Set<String> = []
        var verbs: Set<String>? = nil
        var verbOptional = false
        var maxPositionals = 4
    }

    static let gitConfigTables: [String: GitArgvTable] = [
        "config": GitArgvTable(
            flags: ["--local", "--add", "--replace-all", "--unset", "--unset-all", "--bool", "--int", "--bool-or-int",
                    "--all", "--append"],
            valued: ["--type", "--comment", "--value"], verbs: ["set", "unset"], verbOptional: true, maxPositionals: 4),
        "remote": GitArgvTable(
            flags: ["--tags", "--no-tags", "--push", "--add", "--delete", "-a", "--auto", "-d"],
            valued: ["-t", "--track", "-m", "--master"],
            verbs: ["add", "set-url", "rename", "remove", "rm", "set-branches", "set-head"], maxPositionals: 5),
        "branch": GitArgvTable(
            flags: ["-m", "-M", "-c", "-C", "-d", "-D", "--delete", "--move", "--copy", "--force", "-f",
                    "--unset-upstream", "--edit-description", "-t", "--track", "--no-track", "-q", "--quiet"],
            valued: ["-u", "--set-upstream-to"], eqOnly: ["--track"], maxPositionals: 2),
        "checkout": GitArgvTable(flags: ["-t", "--track", "--no-track", "-q", "--quiet"], valued: ["-b", "-B"],
                                 eqOnly: ["--track"], maxPositionals: 1),
        "switch": GitArgvTable(flags: ["-t", "--track", "--no-track", "-q", "--quiet", "--guess", "--no-guess"],
                               valued: ["-c", "-C", "--create", "--force-create"], eqOnly: ["--track"],
                               maxPositionals: 1),
        "submodule": GitArgvTable(flags: ["-q", "--quiet", "-f", "--force", "--all"],
                                  verbs: ["init", "sync", "deinit", "set-url"], maxPositionals: 8),
        "fetch": GitArgvTable(flags: ["-q", "--quiet", "--prune", "-p", "--tags", "--no-tags", "--set-upstream"],
                              valued: ["--filter", "--depth"], maxPositionals: 4),
        "push": GitArgvTable(flags: ["-u", "--set-upstream", "-q", "--quiet", "--tags", "--dry-run", "-n"],
                             maxPositionals: 4),
        "pull": GitArgvTable(flags: ["--set-upstream", "-q", "--quiet", "--rebase", "--no-rebase", "--ff-only", "--ff",
                                     "--no-ff"], maxPositionals: 3),
    ]

    /// Ruling 77h: nil when `argv` is exactly a table-allowed config-writing git
    /// command (with a safe key for `git config`), else why not.
    static func gitConfigArgvProblem(_ argv: [String]) -> String? {
        guard case .success(var positionals) = gitConfigPositionals(argv), let table = gitConfigTables[argv[1]]
        else { return gitConfigRefusal }
        if let verbs = table.verbs {
            if let first = positionals.first, verbs.contains(first) {
                positionals.removeFirst()
            } else if !table.verbOptional {
                return gitConfigRefusal
            }
        }
        if argv[1] == "config" {
            guard let key = positionals.first, gitConfigKeySafe(key) else { return gitConfigRefusal }
        }
        return nil
    }

    /// The positional words (verb included) of a table-allowed config-writing argv.
    private static func gitConfigPositionals(_ argv: [String]) -> Outcome<[String]> {
        guard argv.count >= 2, argv[0] == "git", let table = gitConfigTables[argv[1]] else {
            return .failure(gitConfigRefusal)
        }
        guard argv.allSatisfy({ !$0.isEmpty && !$0.contains("::") && !$0.contains("\n") && !$0.contains("\t")
            && $0.utf8.count <= 4096 && ShellApprovalLatch.isAcceptableCommand($0) })
        else { return .failure(gitConfigRefusal) }
        var positionals: [String] = []
        var i = 2
        while i < argv.count {
            let word = argv[i]
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if table.flags.contains(word) {
            } else if parts.count == 2, name.hasPrefix("--"), table.valued.contains(name) || table.eqOnly.contains(name) {
            } else if table.valued.contains(word) {
                guard i + 1 < argv.count, !argv[i + 1].hasPrefix("-") else { return .failure(gitConfigRefusal) }
                i += 1
            } else if word.hasPrefix("-") {
                return .failure(gitConfigRefusal)
            } else {
                positionals.append(word)
            }
            i += 1
        }
        guard positionals.count <= table.maxPositionals else { return .failure(gitConfigRefusal) }
        return .success(positionals)
    }

    static let gitRemoteRefusal = "This git command was refused: it would record a remote that isn't a network "
        + "URL (https://, ssh:// or user@host:path), or name a remote this repository doesn't configure; "
        + "nothing was run."

    private static let remoteUser = "[A-Za-z0-9._~%+][A-Za-z0-9._~%+-]*"
    private static let remoteHost = "[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?"
    private static let remotePatterns: [NSRegularExpression] = [
        "^https://(?:\(remoteUser)@)?\(remoteHost)(?::[0-9]{1,5})?(?:/[!-~]*)?\\z",
        "^ssh://(?:\(remoteUser)@)?\(remoteHost)(?::[0-9]{1,5})?/[!-~]*\\z",
        "^\(remoteUser)@\(remoteHost):[!-~]+\\z",
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let remoteNamePattern = try? NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*\\z")

    /// Rulings 77j (M1) and 78f: `word` is a remote a config run may record: a network URL
    /// (https://, ssh://, user@host:path), or (`nameOK`, a slot where git takes a
    /// repository) a remote already configured in the repository (`remotes`). Local paths,
    /// file://, other schemes and unknown names never are (git reads an unknown name as a
    /// path, and a local repository's hooks run on the owner's push). Identical to the
    /// backend's `command_parts.git_remote_safe` (pinned by grant_rules.json "git_remote_argv").
    static func gitRemoteSafe(_ word: String, nameOK: Bool = false, remotes: Set<String> = []) -> Bool {
        guard !word.isEmpty, !word.contains("::"), word.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) })
        else { return false }
        let range = NSRange(word.startIndex..., in: word)
        if nameOK, remotes.contains(word), remoteNamePattern?.firstMatch(in: word, range: range) != nil { return true }
        return remotePatterns.contains(where: { $0.firstMatch(in: word, range: range) != nil })
    }

    /// Rulings 77j (M1) and 78f: why a config run's `argv` would record (or name) a remote
    /// outside the rule, or isn't a table-allowed argv at all; nil when it is fine.
    static func gitRemoteProblem(_ argv: [String], remotes: Set<String> = []) -> String? {
        if let problem = gitConfigArgvProblem(argv) { return problem }
        guard case .success(let pos) = gitConfigPositionals(argv) else { return gitConfigRefusal }
        var slots: [(String, Bool)] = []                         // (word, a configured remote name is fine there)
        switch argv[1] {
        case "remote" where pos.first == "add":
            slots = pos.dropFirst(2).prefix(1).map { ($0, false) }
        case "remote" where pos.first == "set-url":
            slots = pos.dropFirst(2).map { ($0, false) }
        case "config":
            let rest = ["set", "unset"].contains(pos.first ?? "") ? Array(pos.dropFirst()) : pos
            if rest.count >= 2 {
                let parts = rest[0].lowercased().split(separator: ".", omittingEmptySubsequences: false)
                if parts.count >= 3, parts[0] == "remote", ["url", "pushurl"].contains(parts[parts.count - 1]) {
                    slots = [(rest[1], false)]
                } else if parts.count >= 3, parts[0] == "branch", parts[parts.count - 1] == "remote" {
                    slots = [(rest[1], true)]
                }
            }
        case "submodule" where pos.first == "set-url":
            slots = pos.dropFirst(2).prefix(1).map { ($0, false) }
        case "fetch", "push", "pull":
            slots = pos.prefix(1).map { ($0, true) }
        default:
            break
        }
        for (word, nameOK) in slots where !gitRemoteSafe(word, nameOK: nameOK, remotes: remotes) {
            return gitRemoteRefusal
        }
        return nil
    }

    /// Ruling 78g: the most of a .gitmodules either side reads.
    static let gitmodulesLimit = 65_536
    static let gitmodulesRefusal = "This git submodule command was refused: .gitmodules has a URL that isn't a "
        + "network URL (https://, ssh:// or user@host:path) or can't be read safely; nothing was run."
    private static let gitmodulesKeyPattern = try? NSRegularExpression(pattern: "^[A-Za-z][A-Za-z0-9-]*\\z")

    /// Ruling 78g: why a .gitmodules can't be copied into config; nil when every URL is a
    /// network URL. Identical to the backend's `command_parts.gitmodules_problem` (pinned by
    /// grant_rules.json "gitmodules").
    static func gitmodulesProblem(_ text: String) -> String? {
        guard text.utf8.count <= gitmodulesLimit, !text.utf8.contains(0) else { return gitmodulesRefusal }
        let blank: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = String(raw.drop(while: blank).reversed().drop(while: blank).reversed())
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if raw.hasSuffix("\\") { return gitmodulesRefusal }
            if line.hasPrefix("[") {
                let inner = line.dropFirst().drop(while: blank).lowercased()
                if !line.hasSuffix("]") || line.filter({ $0 == "]" }).count != 1 || inner.hasPrefix("include") {
                    return gitmodulesRefusal
                }
                continue
            }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0].drop(while: blank).reversed().drop(while: blank).reversed())
            guard gitmodulesKeyPattern?.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
            else { return gitmodulesRefusal }
            guard key.lowercased() == "url" else { continue }
            guard parts.count == 2 else { return gitmodulesRefusal }
            var value = String(parts[1].drop(while: blank).reversed().drop(while: blank).reversed())
            guard !value.isEmpty else { return gitmodulesRefusal }
            if value.contains("\"") {
                guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\""),
                      !value.dropFirst().dropLast().contains("\""), !value.contains("\\")
                else { return gitmodulesRefusal }
                value = String(value.dropFirst().dropLast())
            } else if value.contains("#") || value.contains(";") {
                return gitmodulesRefusal
            }
            if !gitRemoteSafe(value) { return gitmodulesRefusal }
        }
        return nil
    }

    /// Ruling 78g: for `git submodule init`/`sync`, every .gitmodules URL must be safe (read
    /// only as an untouched regular file: no symlink, one link, the owner's).
    static func gitmodulesCheck(_ argv: [String], configs: [URL]) -> String? {
        guard argv.count >= 2, argv[1] == "submodule", case .success(let pos) = gitConfigPositionals(argv),
              let verb = pos.first, verb == "init" || verb == "sync" else { return nil }
        for config in configs {
            let gitDir = config.deletingLastPathComponent()
            guard gitDir.lastPathComponent == ".git" else { return gitmodulesRefusal }
            let path = gitDir.deletingLastPathComponent().appendingPathComponent(".gitmodules").path
            guard lexists(path) else { continue }
            guard let bytes = readUntouchedFile(path, limit: gitmodulesLimit + 1), bytes.count <= gitmodulesLimit,
                  gitmodulesProblem(String(decoding: bytes, as: UTF8.self)) == nil
            else { return gitmodulesRefusal }
        }
        return nil
    }

    static let submoduleURLRefusal = "the submodule URLs aren't allowed; the git config was restored."
    /// Ruling 78g addendum 2: a new config entry that isn't an allowed key with a safe value.
    static let configResultRefusal = "the run left a git setting or remote URL that isn't allowed; "
        + "the git config was restored."

    /// Ruling 78f extension: the most of a .git/config the remote-name check reads.
    static let configParseLimit = 262_144
    /// Ruling 78f addendum 4: git's own config parser, run as argv on a private copy.
    static let gitProgram = "/usr/bin/git"

    /// Ruling 78f addendum 4: the `(key, value)` pairs git itself reads from `data` (a config
    /// file's bytes), or nil when git can't parse them. The bytes go to a private temp copy
    /// read with `git config --file <copy> --no-includes --null --list` (argv, no shell;
    /// env: GIT_CONFIG_NOSYSTEM=1, GIT_CONFIG_GLOBAL=/dev/null, a private HOME, a fixed
    /// PATH), which reads that one file and runs no hook or fsmonitor. A bare boolean key has
    /// the value nil. Identical to the backend's `command_parts.git_config_pairs`.
    static func gitConfigPairs(_ data: [UInt8]) -> [(key: String, value: String?)]? {
        guard data.count <= configParseLimit, !data.contains(0) else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aia-gitconfig-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                       attributes: [.posixPermissions: 0o700])) != nil
        else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("config").path
        let fd = open(copy, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitProgram)
        process.arguments = ["config", "--file", copy, "--no-includes", "--null", "--list"]
        process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": folder.path,
                               "PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = folder
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let raw = [UInt8](out.fileHandleForReading.readDataToEndOfFile())
        process.waitUntilExit()
        guard process.terminationStatus == 0, raw.isEmpty || raw.last == 0 else { return nil }
        var pairs: [(key: String, value: String?)] = []
        for item in raw.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
            guard let text = String(validatingUTF8: item.map { CChar(bitPattern: $0) } + [0]) else { return nil }
            if let newline = text.firstIndex(of: "\n") {
                pairs.append((String(text[..<newline]), String(text[text.index(after: newline)...])))
            } else {
                pairs.append((text, nil))
            }
            if pairs.last?.key.isEmpty == true { return nil }
        }
        return pairs
    }

    /// Rulings 78f addenda 2-4: the valid remotes of a parsed config (a url; every url and
    /// pushurl a network URL). Any include, includeIf or url (insteadOf) key, or a config
    /// git can't parse, counts none (the backend's `command_parts.remotes_from_pairs`).
    static func remotes(fromPairs pairs: [(key: String, value: String?)]?) -> Set<String> {
        guard let pairs, !pairs.contains(where: { pair in
            let k = pair.key.lowercased()
            return k.hasPrefix("include.") || k.hasPrefix("includeif.") || k.hasPrefix("url.")
        }) else { return [] }
        var urls: [String: [(key: String, value: String?)]] = [:]
        for (key, value) in pairs {
            guard let firstDot = key.firstIndex(of: "."), let lastDot = key.lastIndex(of: "."), firstDot < lastDot,
                  key[..<firstDot].lowercased() == "remote" else { continue }
            let leaf = key[key.index(after: lastDot)...].lowercased()
            guard leaf == "url" || leaf == "pushurl" else { continue }
            urls[String(key[key.index(after: firstDot)..<lastDot]), default: []].append((leaf, value))
        }
        return Set(urls.filter { name, entries in
            remoteNamePattern?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
                && entries.contains { $0.key == "url" }
                && entries.allSatisfy { $0.value.map { gitRemoteSafe($0) } ?? false }
        }.keys)
    }

    /// The valid remotes a config text defines, judged by git's own parser (pinned by
    /// grant_rules.json "git_config_remotes").
    static func configuredRemotes(_ text: String) -> Set<String> {
        remotes(fromPairs: gitConfigPairs(Array(text.utf8)))
    }

    /// `configuredRemotes` of the file at `path`, read as an untouched file (no symlink, one
    /// link, the owner's, bounded); empty when it can't be read so.
    static func configuredRemotes(ofConfig path: String) -> Set<String> {
        guard let bytes = readUntouchedFile(path, limit: configParseLimit + 1), bytes.count <= configParseLimit
        else { return [] }
        return remotes(fromPairs: gitConfigPairs(bytes))
    }

    static let gitConfigRefusal = "This git configuration change was refused: only one plain git command with a "
        + "safe setting can write a repository's config here; nothing was run."

    static func gitConfigKeySafe(_ key: String) -> Bool {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return false }
        let section = parts[0].lowercased(), name = parts[parts.count - 1].lowercased()
        if section == "color" { return true }
        if parts.count == 2 { return gitConfigSafeKeys.contains("\(section).\(name)") }
        return gitConfigSafeSubsectionKeys[section]?.contains(name) ?? false
    }

    struct GitConfigPlan: Equatable {
        let arguments: [String]
        let configs: [URL]
    }

    /// Ruling 77g (J1): validates a config-writing `gitArgv` and builds the argv the
    /// app execs (git from the base PATH, forced hardening first).
    private func gitConfigPlan(_ r: ShellRunRequest) -> Outcome<GitConfigPlan> {
        let argv = r.gitArgv
        guard argv.count <= 32 else { return .failure(Self.gitConfigRefusal) }
        if let problem = Self.gitConfigArgvProblem(argv) { return .failure(problem) }
        // Only exact `<gitdir>/config` paths of a real repository.
        var configs: [URL] = []
        for path in r.extraWritePaths {
            let url = path.standardizedFileURL
            let gitDir = url.deletingLastPathComponent()
            var st = stat()
            guard url.lastPathComponent == "config", url.path.lowercased().contains("/.git"),
                  lstat(gitDir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR
            else { return .failure(Self.gitConfigRefusal) }
            configs.append(url)
        }
        guard !configs.isEmpty else { return .failure(Self.gitConfigRefusal) }
        // Ruling 78f extension: a remote name counts only when the repository configures it.
        let sets = configs.map { Self.configuredRemotes(ofConfig: $0.path) }
        let remotes = sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }
        if let problem = Self.gitRemoteProblem(argv, remotes: remotes) { return .failure(problem) }
        if let problem = Self.gitmodulesCheck(argv, configs: configs) { return .failure(problem) }
        guard let git = basePath.split(separator: ":").map({ String($0) + "/git" })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return .failure("git was not found on the shell's PATH; nothing was run.") }
        let arguments = [git, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                         "-c", "protocol.ext.allow=never", "-c", "protocol.fd.allow=never"] + argv.dropFirst(1)
        return .success(GitConfigPlan(arguments: arguments, configs: configs))
    }

    /// Validates `gitArgv` (the app's own check; the backend made the same one) and
    /// builds the argv the app execs: git from the base PATH, forced hardening first.
    private func gitCreationPlan(_ r: ShellRunRequest) -> Outcome<GitCreationPlan> {
        let argv = r.gitArgv
        guard (3...16).contains(argv.count), argv[0] == "git", let options = Self.gitCreationOptions[argv[1]],
              argv.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 && ShellApprovalLatch.isAcceptableCommand($0)
                  && !$0.contains("\n") && !$0.contains("\t") })
        else { return .failure(Self.gitCreationRefusal) }
        let clone = argv[1] == "clone"
        var positionals: [String] = []
        var i = 2
        while i < argv.count {
            let word = argv[i]
            let name = word.split(separator: "=", maxSplits: 1).first.map(String.init) ?? word
            if options.flags.contains(word) {
            } else if word.hasPrefix("--"), word.contains("="), options.valued.contains(name) {
            } else if options.valued.contains(word) {
                guard i + 1 < argv.count, !argv[i + 1].hasPrefix("-") else { return .failure(Self.gitCreationRefusal) }
                i += 1
            } else if word.hasPrefix("-") {
                return .failure(Self.gitCreationRefusal)
            } else {
                positionals.append(word)
            }
            i += 1
        }
        guard positionals.count == (clone ? 2 : 1), positionals.allSatisfy({ $0.hasPrefix("/") || $0.hasPrefix("https://") }),
              let destPath = positionals.last, destPath.hasPrefix("/"),
              // Ruling 77g (M4): never home, a refused root or a folder containing them.
              !Self.isBroadGrant(destPath, home: home.path)
        else { return .failure(Self.gitCreationRefusal) }
        let destination = URL(fileURLWithPath: destPath).standardizedFileURL
        let gitDir = destination.appendingPathComponent(".git")
        var localSource = false
        if clone {
            let source = positionals[0]
            if source.hasPrefix("https://") {
                guard !source.contains("::"), r.allowNetwork else { return .failure(Self.gitCreationRefusal) }
            } else {
                guard let real = SandboxProfile.canonicalPath(source),
                      allowedRoots.contains(where: { root in
                          let rr = Self.normalise(SandboxProfile.canonicalPath(root.path) ?? root.path)
                          let p = Self.normalise(real)
                          return p == rr || p.hasPrefix(rr + "/")
                      })
                else { return .failure(Self.gitCreationRefusal) }
                // Ruling 78f extension: clone records its source as origin and the owner's
                // push runs that repository's hooks, so only a working copy's real `.git`
                // folder (whose hooks no run can write), named as `<dir>/.git`, is cloned.
                var st = stat()
                guard (source as NSString).lastPathComponent.lowercased() == ".git",
                      lstat(source, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR
                else { return .failure(Self.gitCreationRefusal) }
                localSource = true
            }
            guard !Self.lexists(destination.path) else { return .failure(Self.gitCreationRefusal) }
        } else {
            guard !Self.lexists(gitDir.path) else { return .failure(Self.gitCreationRefusal) }
        }
        // The grant names exactly the destination's .git (and the destination itself).
        let named = Set(r.extraWritePaths.map { Self.normalise($0.standardizedFileURL.path) })
        let allowed = Set([destination.path, gitDir.path].map(Self.normalise))
        guard named.contains(Self.normalise(gitDir.path)), named.isSubset(of: allowed) else {
            return .failure(Self.gitCreationRefusal)
        }
        guard let git = basePath.split(separator: ":").map({ String($0) + "/git" })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return .failure("git was not found on the shell's PATH; nothing was run.") }
        var arguments = [git, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                         "-c", "protocol.allow=never", "-c", "protocol.https.allow=always"]
        if localSource { arguments += ["-c", "protocol.file.allow=user"] }
        arguments += [argv[1], "--template="]
        if clone { arguments.append("--no-recurse-submodules") }
        arguments += argv.dropFirst(2)
        return .success(GitCreationPlan(arguments: arguments, destination: destination, gitDir: gitDir))
    }

    /// Rulings 77f/77g: the git runs that may write protected repository files
    /// (creating a `.git`, or an existing repository's config), as argv under sandbox-exec.
    private func runGitArgv(_ r: ShellRunRequest, started: Date,
                            onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        let cwd = lastCwd
        func refuse(_ message: String) -> ShellRunResult {
            ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                           stopped: false, refused: message, truncatedBytes: 0)
        }
        let creating = r.gitArgv.count > 1 && Self.gitCreationOptions[r.gitArgv[1]] != nil
        var creation: GitCreationPlan?
        var configWrites: [URL] = []
        let arguments: [String]
        if creating {
            switch gitCreationPlan(r) {
            case .success(let p): creation = p; arguments = p.arguments
            case .failure(let message): return refuse(message)
            }
        } else {
            switch gitConfigPlan(r) {
            case .success(let p): configWrites = p.configs; arguments = p.arguments
            case .failure(let message): return refuse(message)
            }
        }
        var resolvedExtra: [URL] = []
        for extra in r.extraWritePaths {
            switch validateExtraWritePath(extra, gitArgvRun: true) {
            case .success(let resolved): resolvedExtra.append(resolved)
            case .failure(let message): return refuse(message)
            }
        }
        // Ruling 78g addenda: every granted config run is judged by its RESULT. Snapshot each
        // config before; after the run parse it ourselves; restore the snapshot when a new
        // entry isn't an allowed key with a safe value.
        var snapshots: [ConfigSnapshot] = []
        if !creating {
            for config in configWrites {
                guard let snapshot = ConfigSnapshot.take(config.path) else {
                    return refuse("The repository's git config can't be read safely; nothing was run.")
                }
                snapshots.append(snapshot)
            }
        }
        if let hook = gitArgvPreLaunchHook { await hook(r.runId) }
        let (runCwd, _) = resolveWorkingDirectory()
        let gitDir = creation.map { URL(fileURLWithPath: SandboxProfile.canonicalPath($0.gitDir.path) ?? $0.gitDir.path) }
        let profile = profileMaker(extraWritePaths: resolvedExtra, allowNetwork: r.allowNetwork, allowOpen: false,
                                   gitCreation: gitDir,
                                   gitConfigWrites: configWrites.map {
                                       URL(fileURLWithPath: SandboxProfile.canonicalPath($0.path) ?? $0.path) },
                                   networkProxyPort: r.networkProxyPort)
        let launched = ShellProcess.launchSandboxedArgv(arguments: arguments,
                                                         environment: commandEnvironment(elevated: true).merging(r.envOverrides) { _, override in override },
                                                         workingDirectory: runCwd, disclaim: disclaim, profile: profile)
        let process: ShellProcess
        switch launched {
        case .success(let p): process = p
        case .failure(.disclaim): return refuse(ShellRunner.disclaimUnavailableError)
        case .failure: return refuse("git could not start; nothing was run.")
        }
        if stopRequested || terminated {
            await process.terminate(grace: 0, keepGroups: [])
            return ShellRunResult(exitCode: nil, durationMs: Self.ms(since: started), cwd: cwd, timedOut: false,
                                  stopped: true, refused: nil, truncatedBytes: 0)
        }
        let timeout = r.timeout.isFinite ? min(max(r.timeout, 0.1), Self.maxTimeout) : Self.maxTimeout
        let (end, collector) = await perform(in: process, timeout: timeout, runId: r.runId, cap: outputCap,
                                             forward: onOutput, capture: false, detectPrompts: true)
        var exitCode: Int32?
        var signal: Int32?
        let status = await process.terminate(grace: end == .exited ? 0 : graceSeconds, keepGroups: [])
        if end == .exited {
            exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
        }
        signal = status.flatMap(ShellProcess.signal(fromWaitStatus:))           // Ruling 76g
        var refusedAfter: String?
        for snapshot in snapshots {
            guard let problem = snapshot.resultProblem() else { continue }
            refusedAfter = problem
            if !snapshot.restore(hardDeniedWrites: hardDeniedWrites) {
                refusedAfter = "the submodule URLs aren't allowed, and the git config could not be restored; "
                    + "check .git/config before using this repository."
            }
        }
        // A cheap post-run assertion (no config parsing): the entry is a real
        // directory at <destination>/.git; otherwise it is moved aside.
        var notice: String?
        var quarantined = 0
        if let plan = creation, let problem = Self.gitEntryProblem(plan.gitDir, destination: plan.destination) {
            quarantined = 1
            notice = Self.moveAside(plan.gitDir, because: problem, hardDeniedWrites: hardDeniedWrites)
        }
        return ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: cwd,
                              timedOut: end == .timeout, stopped: end == .stopped,
                              refused: refusedAfter ?? (end == .prompt ? Self.promptRefusal : nil),
                              truncatedBytes: collector.truncated,
                              hint: r.networkProxyPort != nil && exitCode != 0 ? ShellNetworkScope.hint : nil,
                              resolvedExtraWritePaths: resolvedExtra.map(\.path), notice: notice,
                              modelOutput: collector.modelOutput,
                              modelOutputTruncatedBytes: collector.modelOutputTruncatedBytes,
                              modelOutputHasGaps: collector.modelOutputHasGaps,
                              modelOutputOmittedBytes: collector.modelOutputOmittedBytes, signal: signal,
                              gitQuarantined: quarantined)
    }

    /// Why a just-created `.git` is not a real directory at `<destination>/.git`, or nil.
    static func gitEntryProblem(_ git: URL, destination: URL) -> String? {
        var st = stat()
        guard lstat(git.path, &st) == 0 else { return nil }                  // not created: fine
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return "it is not a real folder" }
        guard let real = SandboxProfile.canonicalPath(git.path),
              let dest = SandboxProfile.canonicalPath(destination.path),
              normalise(real) == normalise(dest + "/.git") else { return "it resolves outside its repository" }
        return nil
    }

    /// Moves an unsafe `.git` aside, app-side, inside its repository; the notice.
    static func moveAside(_ git: URL, because problem: String, now: Date = Date(),
                          hardDeniedWrites: [URL] = []) -> String {
        let target = git.deletingLastPathComponent()
            .appendingPathComponent(".git.quarantined-\(Int(now.timeIntervalSince1970))")
        // App-side cleanup has no sandbox. Pin every parent and apply the same
        // mandatory install policy before its exclusive, fd-relative rename.
        if let parent = ShellNativeDirectory(git.deletingLastPathComponent().path),
           parent.permitsMutation(git.lastPathComponent, hardDeniedWrites: hardDeniedWrites),
           parent.permitsMutation(target.lastPathComponent, hardDeniedWrites: hardDeniedWrites),
           renameatx_np(parent.fd, git.lastPathComponent, parent.fd, target.lastPathComponent,
                        UInt32(RENAME_EXCL)) == 0 {
            DebugLogger.log("shell_git_quarantined", fields: ["moved": "true"])
            return "The new repository's .git was moved to \(target.lastPathComponent) because \(problem); "
                + "nothing will run from it."
        } else {
            DebugLogger.log("shell_git_quarantined", fields: ["moved": "false"])
            return "The new repository's .git is unsafe (\(problem)) and could not be moved aside; do not use it."
        }
    }

    // MARK: Hints

    static let psHintText = "ps/top can't run in the sandbox (they are setuid). "
        + "Use `pgrep -lf <name>` or other ps-free alternatives."

    /// A hint for a failed run: the setuid ps/top hint (I8) takes priority over
    /// the TCC hint, since those two tools can never run in the sandbox.
    static func commandHint(output: String, command: String, cwd: String, home: URL, exitCode: Int32?) -> String? {
        if let ps = psHint(output: output, command: command, exitCode: exitCode) { return ps }
        return tccHint(output: output, command: command, cwd: cwd, home: home, exitCode: exitCode)
            ?? gitHint(output: output, command: command, exitCode: exitCode)
            ?? swiftPMHint(output: output, command: command, exitCode: exitCode)
    }

    /// SwiftPM's manifest sandbox cannot be nested inside the terminal sandbox.
    /// This is guidance only: no command is rewritten or automatically retried.
    static func swiftPMHint(output: String, command: String, exitCode: Int32?) -> String? {
        guard let exitCode, exitCode != 0 else { return nil }
        let nestedSandbox = output.contains("sandbox_apply: Operation not permitted")
        let linkerEnvironment = output.contains("error: permissionDenied") && output.contains("error: Ld ")
            && output.contains("swiftc") && output.contains(" -emit-executable ")
        guard nestedSandbox || linkerEnvironment else { return nil }
        for segment in command.split(whereSeparator: { "|;&\n".contains($0) }) {
            let words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard words.count >= 2, words[0].split(separator: "/").last == "swift",
                  ["build", "test", "package", "run"].contains(String(words[1])) else { continue }
            if linkerEnvironment {
                return "Swift Build's linker can fail here when its subprocess environment drops the shell's "
                    + "temporary-directory mapping. Keep the terminal sandbox enabled and select a compatible "
                    + "build configuration explicitly (SwiftPM --build-system native, when supported, with "
                    + "project-local caches and --disable-sandbox for the inner manifest sandbox). The command "
                    + "was not retried and its failure is unchanged."
            }
            return "SwiftPM cannot apply its nested manifest sandbox here. Use explicit project-local "
                + "--scratch-path, --cache-path, --config-path and --security-path, project-local "
                + "SWIFTPM_MODULECACHE_OVERRIDE and CLANG_MODULE_CACHE_PATH, and --disable-sandbox "
                + "for SwiftPM's inner sandbox. The terminal sandbox remains enabled; this does not grant "
                + "network or access to other folders."
        }
        return nil
    }

    static let gitHintText = "The sandbox lets commands write only a repository's ordinary git data inside .git "
        + "(objects, refs, logs, index, HEAD and merge/rebase state). Its config, hooks, info (sparse-checkout, "
        + "attributes, exclude), worktrees, modules and other files can't be changed here; the owner can make that "
        + "change in their own terminal."

    /// Ruling 77j: a denied write inside a `.git` (the output or the command names one).
    static func gitHint(output: String, command: String, exitCode: Int32?) -> String? {
        guard let exitCode, exitCode != 0, output.contains("Operation not permitted") else { return nil }
        let text = (output + "\n" + command).lowercased()
        return text.contains(".git/") || text.contains(".git ") || text.contains("sparse-checkout") ? gitHintText : nil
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

    /// Direct Xcode compiler binaries need the matching SDK which an xcrun shim
    /// normally supplies. Resolve it from the fixed, validated base PATH once; do
    /// not run xcrun, read owner configuration, or carry a model-supplied SDKROOT.
    private static func xcodeSDKRoot(path: String) -> String? {
        let suffix = "/Toolchains/XcodeDefault.xctoolchain/usr/bin"
        for entry in path.split(separator: ":") where entry.hasSuffix(suffix) {
            let developer = URL(fileURLWithPath: String(entry.dropLast(suffix.count)))
            let sdk = developer.appendingPathComponent("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk")
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: sdk.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return SandboxProfile.canonicalPath(sdk.path)
        }
        return nil
    }

    /// Foundation uses the Darwin temp root plus a native suffix, not TMPDIR.
    /// Direct that native lookup into the SAME private directory the sandbox already
    /// allows. Never grant the login user's shared temp root. The suffix is trusted
    /// session state; a carried export cannot replace it.
    private static func nativeTemporarySuffix(for directory: URL) -> String? {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard length > 1, length <= 4096 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) == length else { return nil }
        let root = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let base = SandboxProfile.canonicalPath(root),
              let target = SandboxProfile.canonicalPath(directory.path),
              target.hasPrefix(base + "/") else { return nil }
        let relative = String(target.dropFirst(base.count + 1))
        // confstr returns the unsuffixed Darwin root even when the app itself
        // has a DIRHELPER_USER_DIR_SUFFIX. The canonical relative path already
        // includes any such parent prefix; never append it twice.
        return relative + "/"
    }

    /// The shell's whole environment (nothing is inherited from the app).
    private nonisolated var environment: [String: String] {
        var env = ["PATH": basePath,
                   "HOME": home.path,
                   // Foundation otherwise resolves the login user's real home even
                   // when HOME points at this isolated session's home.
                   "CFFIXED_USER_HOME": home.path,
                   "__CFPREFERENCES_AVOID_DAEMON": "1",
                   "TMPDIR": tempDir.path + "/",
                   "LANG": ProcessInfo.processInfo.environment["LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "en_US.UTF-8",
                   "TERM": "dumb"]
        env["DIRHELPER_USER_DIR_SUFFIX"] = nativeTempSuffix
        env["SDKROOT"] = sdkRoot
        env.merge(ShellToolCaches.environment(home: home)) { _, fixed in fixed }
        env.merge(Self.nonInteractiveEnvironment(externalDiff: externalDiffScript.path)) { _, new in new }
        env["GIT_TEMPLATE_DIR"] = gitTemplateDir.path          // wins over init.templateDir config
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
    /// wait for the process to exit (Ruling 62a: the end of the run is the bash
    /// process exiting, not any text it printed).
    private func perform(in process: ShellProcess, timeout: TimeInterval,
                         runId: String?, cap: Int, forward: (@Sendable (String) -> Void)?, capture: Bool,
                         detectPrompts: Bool) async -> (RunCollector.End, RunCollector) {
        let box = CollectorBox()
        let end: RunCollector.End = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<RunCollector.End, Never>) in
                let collector = RunCollector(cap: cap,
                                             modelCaptureCap: runId == nil ? cap : modelCaptureCap,
                                             wireCap: runId == nil ? nil : Self.modelWireCap,
                                             forward: forward, capture: capture,
                                             detectPrompts: detectPrompts, queue: process.queue) { end in
                    cont.resume(returning: end)
                }
                box.collector = collector
                if let runId { active = (runId, process, collector) }
                process.attach(collector)
                // Active runs are owned by the process, box and session. A finished
                // run must not retain its raw/model output until this deadline.
                process.queue.asyncAfter(deadline: .now() + timeout) { [weak collector] in
                    collector?.finish(.timeout)
                }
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

    /// Ruling 77e: variables archive and sync tools read as options or programs.
    static let archiveToolVariables: Set<String> = [
        "ZIP", "UNZIP", "ZIPOPT", "UNZIPOPT", "RSYNC_RSH", "RSYNC_CONNECT_PROG", "TAR_OPTIONS", "GZIP",
        "BZIP2", "XZ_OPT", "ZSTD_CLEVEL"]

    // MARK: Privileged (sudo) — Rulings 26, 47

    static let privilegedRefusal = "privileged run requires sudo -k"
    /// M5: a sudo that fell back to a password prompt (Touch ID for sudo unavailable).
    static let sudoPasswordRefusal = "sudo asked for a password: Touch ID for sudo wasn't available (set up "
        + "Touch ID for sudo, or it can't be used right now, e.g. with the lid closed). The shell can't type "
        + "passwords; try again with Touch ID available, or run this in Terminal."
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
        func result(exitCode: Int32?, end: RunCollector.End, cwd: String, truncated: Int,
                    collector: RunCollector? = nil, signal: Int32? = nil) -> ShellRunResult {
            ShellRunResult(exitCode: exitCode, durationMs: Self.ms(since: started), cwd: cwd,
                           timedOut: end == .timeout, stopped: end == .stopped,
                           refused: end == .prompt ? Self.sudoPasswordRefusal : nil, truncatedBytes: truncated,
                           modelOutput: collector?.modelOutput ?? "",
                           modelOutputTruncatedBytes: collector?.modelOutputTruncatedBytes ?? 0,
                           modelOutputHasGaps: collector?.modelOutputHasGaps ?? false,
                           modelOutputOmittedBytes: collector?.modelOutputOmittedBytes ?? 0, signal: signal)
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
        guard argv.allSatisfy({ !$0.utf8.contains(0) && !$0.unicodeScalars.contains("\n")
                                && !$0.unicodeScalars.contains("\r") }) else {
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
        let (end, collector) = await perform(in: process, timeout: timeout,
                                             runId: r.runId, cap: outputCap, forward: onOutput, capture: false,
                                             detectPrompts: true)
        var exitCode: Int32?
        var signal: Int32?
        if end == .exited {
            let status = await process.terminate(grace: 0, keepGroups: [])
            exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
            signal = status.flatMap(ShellProcess.signal(fromWaitStatus:))
        } else {
            let status = await process.terminate(grace: graceSeconds, keepGroups: [])
            signal = status.flatMap(ShellProcess.signal(fromWaitStatus:))      // Ruling 76g
        }
        return result(exitCode: exitCode, end: end, cwd: cwd, truncated: collector.truncated,
                      collector: collector, signal: signal)
    }

    // MARK: Helpers

    private nonisolated func logURL(for runId: String) -> URL {
        tempDir.appendingPathComponent("job-\(Self.safeJobName(runId)).log")
    }

    private static func safeJobName(_ runId: String) -> String {
        String(runId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }.prefix(64))
    }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func ms(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }
}

/// The app-private pipe that carries one command's post-run state report on
/// the child's fd 3 (Ruling 62a). The child (bash) inherits the write end as
/// fd 3; the app holds the read end and drains it on a background queue so a
/// large report never blocks the shell's EXIT-trap write. A command CAN write
/// junk to fd 3, but the report is re-validated (magic header + a usable cwd)
/// and only ever steers the NEXT command's cwd/env — it can't end the run.
final class StateReportPipe: @unchecked Sendable {
    struct State { let cwd: String; let env: [String: String] }

    static let readCap = 256 * 1024

    private let readEnd: Int32
    private var writeEnd: Int32
    private let readerQueue: DispatchQueue
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var buffer = [UInt8]()
    private var overflowed = false
    private let done = DispatchSemaphore(value: 0)
    private var finished = false

    init?(readerQueue: DispatchQueue = DispatchQueue(label: "aiagent.shell.state-report")) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        readEnd = fds[0]
        writeEnd = fds[1]
        self.readerQueue = readerQueue
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(readEnd, F_SETFL, fcntl(readEnd, F_GETFL) | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: readEnd, queue: readerQueue)
        let (fd, complete) = (readEnd, done)
        // Only this cancellation handler closes the read fd, AFTER every queued
        // reader has stopped. No cancelled reader can touch a reused descriptor.
        source.setCancelHandler { close(fd); complete.signal() }
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
    }

    private func drain() {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        // Bounded work per dispatch turn even if a descendant keeps fd 3 open.
        for _ in 0..<17 where !source.isCancelled {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(readEnd, $0.baseAddress, $0.count) }
            if n > 0 { append(chunk[0..<n], cap: Self.readCap) }
            else if n == 0 { source.cancel(); return }
            else if errno == EINTR { continue }
            else if errno == EAGAIN || errno == EWOULDBLOCK { return }
            else { source.cancel(); return }
        }
    }

    deinit { cancel() }

    /// The fd to hand the child as fd 3.
    var childFd: Int32 { writeEnd }

    private func append(_ bytes: ArraySlice<UInt8>, cap: Int) {
        lock.withLock {
            if buffer.count + bytes.count > cap { overflowed = true }
            if buffer.count < cap { buffer.append(contentsOf: bytes.prefix(cap - buffer.count)) }
        }
    }

    /// Closes the parent's copy of the write end after the spawn, so the pipe
    /// reaches EOF once the child (and anything holding fd 3) closes it.
    func closeChildEnd() {
        lock.withLock { if writeEnd >= 0 { close(writeEnd); writeEnd = -1 } }
    }

    /// Reads the drained report, waiting briefly for the reader to finish. nil
    /// when the report is absent, oversized (B-M1: never a truncated one),
    /// lacks the magic header, or is otherwise unusable; the caller then keeps
    /// the previous cwd/env.
    func read() -> State? {
        closeChildEnd()
        // Wait for EOF (the usual case); a lingering fd-3 holder (a double-forked
        // daemon) never closes it, so cap the wait and take what was buffered.
        _ = done.wait(timeout: .now() + 0.3)
        // Drain already-written bytes even if a busy queue delayed its event.
        readerQueue.sync { drain() }
        let (data, over) = lock.withLock { (buffer, overflowed) }
        cancel()
        return over ? nil : Self.parse(data)
    }

    func cancel() {
        lock.withLock {
            if finished { return }
            finished = true
            if writeEnd >= 0 { close(writeEnd); writeEnd = -1 }
        }
        source.cancel()
    }

    /// Parses `AIA1\0(<NAME>=<value>\0)*` (`/usr/bin/env -0` after the
    /// header). Requires the magic header and a `PWD` entry (the cwd); keeps
    /// only identifier-named variables.
    static func parse(_ data: [UInt8]) -> State? {
        guard data.count <= readCap else { return nil }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        guard let first = fields.first, String(decoding: first, as: UTF8.self) == ShellSession.reportMagic else { return nil }
        var env: [String: String] = [:]
        var cwd: String?
        for field in fields.dropFirst() where !field.isEmpty {
            guard let eq = field.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let name = String(decoding: field[field.startIndex..<eq], as: UTF8.self)
            let value = String(decoding: field[(eq + 1)...], as: UTF8.self)
            if name == "PWD" { cwd = value; continue }
            if isIdentifier(name) { env[name] = value }
        }
        guard let cwd, !cwd.isEmpty else { return nil }
        return State(cwd: cwd, env: env)
    }

    private static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic)
        else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) }
    }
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
/// Ruling 82f addendum: a background job's log, created by the app (O_CREAT|O_EXCL|
/// O_NOFOLLOW, mode 0600, appended to) and handed to the job as fd 4. The app keeps the
/// fd and the file's (dev, inode); it reads the log only through that fd, and only while
/// the path is still that same file with one link, owned by this user and regular. A
/// sandboxed run that replaced it (e.g. with a hard link to a secret) gets nothing read.
final class JobLog: @unchecked Sendable {
    static let replacedText = "[the job's log was replaced; not shown]\n"

    let path: String
    let fd: Int32
    let device: dev_t
    let inode: ino_t
    private let lock = NSLock()
    private var closed = false

    private init(path: String, fd: Int32, device: dev_t, inode: ino_t) {
        self.path = path
        self.fd = fd
        self.device = device
        self.inode = inode
    }

    deinit { close() }

    static func create(at path: String) -> JobLog? {
        let opened = open(path, O_RDWR | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard opened >= 0 else { return nil }
        // Kept above the child's fixed descriptors (0-4), so the spawn's dup of the
        // state-report pipe onto fd 3 can never overwrite it before it is dup'd onto fd 4.
        let fd = fcntl(opened, F_DUPFD_CLOEXEC, 10)
        Darwin.close(opened)
        guard fd >= 0 else { unlink(path); return nil }
        var st = stat()
        guard fstat(fd, &st) == 0 else { Darwin.close(fd); return nil }
        return JobLog(path: path, fd: fd, device: st.st_dev, inode: st.st_ino)
    }

    /// The path still names the file this log was created as (and nothing else links it).
    var isIntact: Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return st.st_dev == device && st.st_ino == inode && st.st_nlink == 1 && st.st_uid == getuid()
            && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// The redacted end of the log (its last `limit` bytes, a cut first line dropped), or
    /// the fixed "replaced" text when the path no longer names this file.
    func tail(limit: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        guard !closed, isIntact else { return Self.replacedText }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return Self.replacedText }
        let size = Int(st.st_size)
        let start = max(0, size - limit)
        var buffer = [UInt8](repeating: 0, count: size - start)
        let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(start)) }
        guard n > 0 else { return "" }
        var bytes = Array(buffer.prefix(n))
        if start > 0, let newline = bytes.firstIndex(of: 0x0A) { bytes.removeSubrange(...newline) }
        let (text, _) = ShellRedactor.shared.modelText(raw: bytes, truncatedBytes: 0)
        return (start > 0 ? "…\n" : "") + text
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        Darwin.close(fd)
    }

    var isEnded: Bool { lock.withLock { closed } }

    /// M4: past `cap`, the log's last `cap` bytes move to `<path>.1` (a new file the app
    /// creates: never followed, never pre-existing) and the log is truncated through the
    /// app's own descriptor (the job appends, so it goes on writing at the start). Nothing
    /// is read through the path. Returns whether it rotated.
    @discardableResult
    func rotateIfNeeded(cap: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var st = stat()
        guard !closed, fstat(fd, &st) == 0, Int(st.st_size) > cap else { return false }
        let size = Int(st.st_size)
        let start = max(0, size - cap)
        var buffer = [UInt8](repeating: 0, count: size - start)
        let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(start)) }
        let previous = path + ".1"
        unlink(previous)
        let out = open(previous, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if out >= 0 {
            if n > 0 { _ = buffer.withUnsafeBytes { Darwin.write(out, $0.baseAddress, n) } }
            Darwin.close(out)
        }
        return ftruncate(fd, 0) == 0
    }
}
/// Held parents for app-side git helpers, which do not inherit the command's sandbox.
private final class ShellNativeDirectory {
    let fd: Int32

    init?(_ path: String) {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var current = open("/", flags)
        guard current >= 0 else { return nil }
        // Foundation standardizes existing /private/var paths to /var. Expand
        // only macOS's fixed system aliases, never a model-controlled link.
        let walkPath = ["/var", "/tmp", "/etc"].contains(where: { path == $0 || path.hasPrefix($0 + "/") })
            ? "/private" + path : path
        for component in walkPath.split(separator: "/") where component != "." {
            let next = openat(current, String(component), flags)
            close(current)
            guard next >= 0 else { return nil }
            current = next
        }
        fd = current
    }

    deinit { close(fd) }

    func permitsMutation(_ name: String, hardDeniedWrites: [URL]) -> Bool {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return false }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard buffer.withUnsafeMutableBufferPointer({ fcntl(fd, F_GETPATH, $0.baseAddress!) }) == 0
        else { return false }
        let candidate = ShellSession.normalise(String(cString: buffer) + "/" + name)
        return !hardDeniedWrites.contains { root in
            [root.standardizedFileURL.path, SandboxProfile.canonicalPath(root.path) ?? root.path].contains { spelling in
                let denied = ShellSession.normalise(spelling)
                return denied == "/" || candidate == denied || candidate.hasPrefix(denied + "/")
                    || denied.hasPrefix(candidate + "/")
            }
        }
    }
}

/// Ruling 78g: exact pre-run config bytes. Judge the resulting entries and, if
/// needed, restore atomically through no-follow parents with A-17 still applied.
final class ConfigSnapshot: @unchecked Sendable {
    let path: String
    let bytes: [UInt8]
    private let device: dev_t
    private let inode: ino_t
    private let mode: mode_t

    private init(path: String, bytes: [UInt8], device: dev_t, inode: ino_t, mode: mode_t) {
        self.path = path
        self.bytes = bytes
        self.device = device
        self.inode = inode
        self.mode = mode
    }

    static let limit = 1_048_576

    /// Reads `path` without following a symlink: a regular, one-link file of this user.
    private static func read(_ path: String) -> (bytes: [UInt8], st: stat)? {
        let url = URL(fileURLWithPath: path)
        guard let parent = ShellNativeDirectory(url.deletingLastPathComponent().path) else { return nil }
        defer { withExtendedLifetime(parent) {} }
        let fd = openat(parent.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1, st.st_uid == getuid(),
              Int(st.st_size) <= limit else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(st.st_size))
        let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        return n == buffer.count ? (buffer, st) : nil
    }

    static func take(_ path: String) -> ConfigSnapshot? {
        guard let (bytes, st) = read(path) else { return nil }
        return ConfigSnapshot(path: path, bytes: bytes, device: st.st_dev, inode: st.st_ino, mode: st.st_mode & 0o777)
    }

    /// One `section[.subsection].key = value` of a config file.
    struct Entry: Hashable {
        let section: String            // lowercased
        let subsection: String?        // case kept (the legacy `[a.b]` form is lowercased)
        let key: String                // lowercased
        let value: String?             // nil: a bare boolean key
    }

    /// Ruling 78f addendum 4: every entry of a config, as git itself parses it (a private
    /// copy, `git config --file … --no-includes --null --list`); nil when git can't.
    static func entries(_ bytes: [UInt8]) -> [Entry]? {
        guard let pairs = ShellSession.gitConfigPairs(bytes) else { return nil }
        var out: [Entry] = []
        for (key, value) in pairs {
            guard let firstDot = key.firstIndex(of: "."), let lastDot = key.lastIndex(of: ".") else { return nil }
            let section = key[..<firstDot].lowercased()
            let leaf = key[key.index(after: lastDot)...].lowercased()
            let sub = firstDot < lastDot ? String(key[key.index(after: firstDot)..<lastDot]) : nil
            out.append(Entry(section: section, subsection: sub, key: leaf, value: value))
        }
        return out
    }

    /// A new config entry a granted config run may leave: an allowlisted key (the 77g safe
    /// keys, plus what git itself writes for submodules, partial clones and the repository
    /// format) with a safe value (remote and submodule URLs network-only; a branch's remote
    /// a configured remote, `.` or a network URL; no `!` submodule update command).
    static func entryAllowed(_ e: Entry, remotes: Set<String>) -> Bool {
        let value = e.value ?? "true"
        if (e.section == "remote" || e.section == "submodule"), e.subsection != nil, e.key == "url" || e.key == "pushurl" {
            return ShellSession.gitRemoteSafe(value)
        }
        if e.section == "branch", e.subsection != nil, e.key == "remote" {
            return value == "." || remotes.contains(value) || ShellSession.gitRemoteSafe(value)
        }
        if let sub = e.subsection {
            if ShellSession.gitConfigKeySafe(e.section + "." + sub + "." + e.key) { return true }
            switch (e.section, e.key) {
            case ("submodule", "active"), ("submodule", "branch"), ("submodule", "fetchrecursesubmodules"),
                 ("submodule", "ignore"), ("submodule", "shallow"), ("remote", "promisor"),
                 ("remote", "partialclonefilter"):
                return true
            case ("submodule", "update"):
                return !value.hasPrefix("!")
            default:
                return false
            }
        }
        if ShellSession.gitConfigKeySafe(e.section + "." + e.key) { return true }
        switch (e.section, e.key) {
        case ("core", "repositoryformatversion"), ("core", "filemode"), ("core", "bare"),
             ("core", "logallrefupdates"), ("core", "ignorecase"), ("core", "precomposeunicode"),
             ("core", "symlinks"):
            return true
        case ("extensions", "partialclone"):
            return remotes.contains(value) || ShellSession.gitRemoteSafe(value)
        default:
            return false
        }
    }

    /// Why the config after the run must be restored, or nil when it may stay: it must be a
    /// regular one-link file of this user that parses, and every entry the run added (one
    /// not present, identically, before) must be allowed (`entryAllowed`).
    func resultProblem() -> String? {
        // git itself replaces the file (config.lock + rename), so the inode may change.
        guard let (after, _) = Self.read(path), let entries = Self.entries(after)
        else { return ShellSession.configResultRefusal }
        let before = Set(Self.entries(bytes) ?? [])
        // Ruling 78f addendum 2: a remote is valid only with a url, and every url and pushurl
        // of it a network URL (git reads any other name as a path).
        var byRemote: [String: [Entry]] = [:]
        for entry in entries where entry.section == "remote" {
            if let name = entry.subsection { byRemote[name, default: []].append(entry) }
        }
        let valid = Set(byRemote.filter { _, list in
            list.contains { $0.key == "url" }
                && list.filter { $0.key == "url" || $0.key == "pushurl" }.allSatisfy { ShellSession.gitRemoteSafe($0.value ?? "") }
        }.keys)
        // Ruling 78f addendum 3: no `[url "…"]` (insteadOf / pushInsteadOf) in the result at all.
        // (addendum 4: also include / includeIf, which pull in other files)
        if entries.contains(where: { ["url", "include", "includeif"].contains($0.section) }) {
            return ShellSession.configResultRefusal
        }
        let touched = Set(entries.filter { !before.contains($0) && $0.section == "remote" }.compactMap(\.subsection))
        if !touched.subtracting(valid).isEmpty { return ShellSession.configResultRefusal }
        for entry in entries {
            let isNew = !before.contains(entry)
            if isNew, !Self.entryAllowed(entry, remotes: valid) {
                let isSubmoduleURL = entry.section == "submodule" && entry.key == "url"
                return isSubmoduleURL ? ShellSession.submoduleURLRefusal : ShellSession.configResultRefusal
            }
            // A branch's remote or the partial-clone remote must name `.`, a valid remote or a
            // network URL, also when the run changed the remote it names.
            let namesRemote = (entry.section == "branch" && entry.subsection != nil && entry.key == "remote")
                || (entry.section == "extensions" && entry.subsection == nil && entry.key == "partialclone")
            if namesRemote, isNew || touched.contains(entry.value ?? "") {
                let value = entry.value ?? ""
                if !(value == "." || valid.contains(value) || ShellSession.gitRemoteSafe(value)) {
                    return ShellSession.configResultRefusal
                }
            }
        }
        return nil
    }

    /// Writes the snapshot back atomically: a new file in the same folder, then rename over
    /// the config (the rename replaces whatever entry is there; it never writes through it).
    func restore(hardDeniedWrites: [URL] = []) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let parent = ShellNativeDirectory(url.deletingLastPathComponent().path),
              parent.permitsMutation(url.lastPathComponent, hardDeniedWrites: hardDeniedWrites) else { return false }
        let temp = ".config.aia-restore-" + UUID().uuidString
        guard parent.permitsMutation(temp, hardDeniedWrites: hardDeniedWrites) else { return false }
        let fd = openat(parent.fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                        mode == 0 ? 0o644 : mode)
        guard fd >= 0 else { return false }
        defer { _ = unlinkat(parent.fd, temp, 0) }
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        var st = stat()
        let pinned = fstat(fd, &st) == 0 ? (st.st_dev, st.st_ino) : (0, 0)
        close(fd)
        guard written == bytes.count,
              parent.permitsMutation(url.lastPathComponent, hardDeniedWrites: hardDeniedWrites),
              renameat(parent.fd, temp, parent.fd, url.lastPathComponent) == 0 else { return false }
        var now = stat()
        return fstatat(parent.fd, url.lastPathComponent, &now, AT_SYMLINK_NOFOLLOW) == 0
            && (now.st_dev, now.st_ino) == pinned
    }
}
#endif
