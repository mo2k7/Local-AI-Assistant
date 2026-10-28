#if os(macOS)
import AgentVM
import Darwin
import Foundation

/// Runs card-free, read-only shell commands in the agent's Linux VM (agent environment,
/// "safe now"). The granted folders are shared read-only at their own absolute paths, so
/// commands and the working directory need no translation. Each lane is an authenticated
/// agentd connection: output streams as it arrives and Stop sends INT (then KILL) to the
/// command's process group. Commands that write the owner's folders, use the network, run
/// in the background or need macOS stay on the sandboxed host engine; so does everything
/// when the VM or its image is unavailable (`run` returns nil before anything ran).
actor AgentVMRunner {
    static let shared = AgentVMRunner()
    /// Stop: INT first, KILL if the command is still running after this long.
    static let stopGraceSeconds: Double = 2

    struct Output: Sendable, Equatable {
        let exitCode: Int32?
        let output: String
        let timedOut: Bool
        let stopped: Bool
        var signal: Int32? = nil
        /// Set when the run ended abnormally (the agent's environment stopped mid-run).
        var notice: String? = nil
        /// An edit run's changes in its workspace clones, as the host saw them.
        var changes: [WorkspaceChange] = []
        var changesOverflow: Bool = false
        var clones: [VMClone] = []
    }

    /// Workspaces kept at once; the least recently used is discarded past this.
    static let maxWorkspaces = 8

    /// The guest image (`Image`, `agent-rootfs.cpio.gz`), built by
    /// runtime/AgentVM/scripts/build-guest-image.sh.
    static var assetDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIAgent/agentvm", isDirectory: true)
    }

    private var machine: LinuxMachine?
    private var mountedRoots: [String] = []
    /// The backend governor's latest limit (`shell.governor`), applied to every VM started.
    private(set) var governorLimit: Double?
    private var lanesByRun: [String: Int] = [:]
    /// Each running edit run's workspace clones (the hidden Mac's `mac` calls write there).
    private var editClonesByRun: [String: [VMClone]] = [:]
    private var stoppedRuns: Set<String> = []
    private var startFailure: String?
    private var workspaces: [String: (roots: [String], workspace: ClonedWorkspace, used: Date, held: Bool)] = [:]
    /// The persistent environment (Phase D): what the agent installs survives restarts.
    private let snapshots = EnvironmentSnapshots(disk: AgentVMRunner.assetDirectory.appendingPathComponent("env.img"))

    /// The resolved roots to mount when `cwd` lies inside one of them, else nil.
    nonisolated static func eligibleRoots(cwd: String, allowedRoots: [URL]) -> [String]? {
        let roots = Set(allowedRoots.map { LaneProtocol.realPath($0.standardizedFileURL.path) })
            .filter { LaneProtocol.isValidMountPoint($0) }
            .sorted()
        guard roots.contains(where: { cwd == $0 || cwd.hasPrefix($0 + "/") }) else { return nil }
        return roots
    }

    /// What one run sees of the shared folders (workspaces with several folders, slice C).
    enum Visibility: Equatable {
        case all                 // every shared folder (general, a workspace never set up)
        case only([String])      // agentd mounts just these in the run's namespace
        case outside             // the cwd isn't one of them: the host engine runs it
    }

    /// `wanted` (a project's folders) among the mounted `roots`, plus the separately shared
    /// skills folder, which every run may read; `.outside` when the cwd isn't in one.
    nonisolated static func visibility(roots: [String], wanted: [String]?, cwd: String,
                                       skills: String? = AgentVMRunner.skillsFolder()) -> Visibility {
        guard let wanted else { return .all }
        let real = Set(wanted.map { LaneProtocol.realPath($0) })
        let shown = roots.filter { real.contains($0) }
        guard shown.contains(where: { cwd == $0 || cwd.hasPrefix($0 + "/") }) else { return .outside }
        let separateSkills = skills.map { s in !roots.contains { s == $0 || s.hasPrefix($0 + "/") } } ?? false
        return .only(shown + (separateSkills ? [skills!] : []))
    }

    /// Each root shared read-only at its own path (tags root0, root1, … in sorted order).
    nonisolated static func shares(for roots: [String],
                                   skills: String? = AgentVMRunner.skillsFolder()) -> [LinuxMachine.Share] {
        var shares = roots.enumerated().map {
            LinuxMachine.Share(tag: "root\($0.offset)", hostURL: URL(fileURLWithPath: $0.element),
                               guestPath: $0.element, readOnly: true)
        }
        // Session 2's global skills, read-only at their own path, so `bash '<skill>/scripts/x'`
        // can run in the VM. Mounting grants nothing: those runs keep the shell's usual rules.
        if let skills, !roots.contains(where: { skills == $0 || skills.hasPrefix($0 + "/") }) {
            shares.append(LinuxMachine.Share(tag: "skills", hostURL: URL(fileURLWithPath: skills),
                                             guestPath: skills, readOnly: true))
        }
        return shares
    }

    /// `~/.aiagent/skills` as a real path, when it is a real folder (never through a link).
    nonisolated static func skillsFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = home.appendingPathComponent(".aiagent/skills").path
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let real = LaneProtocol.realPath(path)
        guard real == LaneProtocol.realPath(home.path) + "/.aiagent/skills", LaneProtocol.isValidMountPoint(real)
        else { return nil }
        return real
    }

    nonisolated static func laneProxy(_ spec: VMProxySpec?) -> LaneProxy? {
        spec.map { LaneProxy(hostPort: $0.port, user: $0.user, password: $0.password) }
    }

    /// The runner's view of a lane result: a signal death has no exit code; a Stop that
    /// landed before the end reports stopped (never together with a timeout).
    nonisolated static func output(from result: CommandResult, stopped: Bool) -> Output {
        Output(exitCode: result.signal == nil ? result.exitCode : nil, output: result.output,
               timedOut: result.timedOut, stopped: stopped && !result.timedOut, signal: result.signal)
    }

    func run(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]? = nil,
             timeout: TimeInterval, proxy: VMProxySpec? = nil, install: Bool = false, tickets: [Data] = [],
             onOutput: @escaping @Sendable (Data) -> Void) async -> Output? {
        guard startFailure == nil,
              let roots = Self.eligibleRoots(cwd: cwd, allowedRoots: allowedRoots) else { return nil }
        // An install (root, writing the shared environment) sees no owner folder at all, so
        // nothing of a project's can reach what every later run shares; its cwd is then an
        // empty mount point.
        let visibility = install ? Visibility.only([])
            : Self.visibility(roots: roots, wanted: visibleRoots, cwd: cwd)
        guard visibility != .outside, let machine = await machine(for: roots) else { return nil }
        let visible: [String]? = if case .only(let shown) = visibility { shown } else { nil }
        let lane = await machine.acquireLane()
        lanesByRun[runId] = lane
        if install {  // a snapshot to roll back to if the VM dies mid-install
            do {
                try await machine.sync(lane: lane)
                try snapshots.beginInstall(snapshot: try snapshots.snapshot())
            } catch {
                lanesByRun[runId] = nil
                await machine.releaseLane(lane)
                return Output(exitCode: nil, output: "", timedOut: false, stopped: false,
                              notice: "The agent's environment couldn't take a snapshot before installing, so nothing was installed.")
            }
        }
        defer { if install { snapshots.finishInstall() } }
        let streamed = StreamFlag()
        let output: Output?
        do {
            let result = try await machine.run(command, lane: lane, cwd: cwd,
                                               user: install ? .privileged : .lane, timeout: timeout,
                                               tickets: tickets, proxy: Self.laneProxy(proxy), visible: visible,
                                               runId: runId,
                                               onOutput: { _, data in
                                                   streamed.set()
                                                   onOutput(data)
                                               })
            output = Self.output(from: result, stopped: stoppedRuns.contains(runId))
        } catch {
            // Nothing reached the drawer: the host engine runs this read-only command instead.
            // Output already streamed: report what ran, never run it twice.
            output = streamed.isSet
                ? Output(exitCode: nil, output: "", timedOut: false, stopped: stoppedRuns.contains(runId),
                         notice: "The agent's environment stopped during this command.")
                : nil
        }
        lanesByRun[runId] = nil
        stoppedRuns.remove(runId)
        await machine.releaseLane(lane)
        await MacBridgeService.shared.runEnded(runId)  // its Mac commands end with it
        return output
    }

    /// An edit run (clone-and-land): the granted folders are this workspace's APFS clones,
    /// read-write at the real paths; the backend lands what changed. Returns nil before
    /// anything ran when the VM or a clone isn't available (another volume, a clone that
    /// can't be made): the host engine runs it instead, as before clone-and-land.
    func runEdit(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]? = nil,
                 timeout: TimeInterval, workspace edit: VMEditRequest, proxy: VMProxySpec? = nil,
                 tickets: [Data] = [], onOutput: @escaping @Sendable (Data) -> Void) async -> Output? {
        guard startFailure == nil,
              let roots = Self.eligibleRoots(cwd: cwd, allowedRoots: allowedRoots) else { return nil }
        let visibility = Self.visibility(roots: roots, wanted: visibleRoots, cwd: cwd)
        guard visibility != .outside else { return nil }
        let visible: [String]? = if case .only(let shown) = visibility { shown } else { nil }
        // Only the workspace's folders get a writable clone (never one the run can't see);
        // the rest stay read-only.
        let writable = (edit.roots.map { wanted in roots.filter { wanted.contains($0) } } ?? roots)
            .filter { root in visible.map { $0.contains(root) } ?? true }
        guard !writable.isEmpty,
              let workspace = prepareWorkspace(edit.workspaceId, roots: writable, held: edit.held,
                                               fresh: writable.contains(where: edit.fresh.contains)),
              let machine = await machine(for: roots) else { return nil }
        do {
            for (index, clone) in workspace.clones.enumerated() {
                if let paths = edit.refresh[clone.real], !paths.isEmpty {
                    try workspace.refresh(relativePaths: paths, root: index)
                }
            }
        } catch {
            return nil  // a clone we can't bring up to date must not run the command
        }
        let binds = workspace.clones.indices.map {
            LaneBind(source: "\(edit.workspaceId)/\($0)", path: workspace.clones[$0].real)
        }
        let collector = WorkspaceChangeCollector(roots: workspace.clones.enumerated().map {
            .init(index: $0.offset, clone: $0.element.clone, real: $0.element.real)
        })
        collector.start()
        let lane = await machine.acquireLane()
        lanesByRun[runId] = lane
        editClonesByRun[runId] = workspace.clones.map { VMClone(real: $0.real, clone: $0.clone) }
        let streamed = StreamFlag()
        var output: Output
        do {
            let result = try await machine.run(command, lane: lane, cwd: cwd, timeout: timeout,
                                               tickets: tickets, binds: binds,
                                               proxy: Self.laneProxy(proxy), visible: visible, runId: runId,
                                               onOutput: { _, data in
                                                   streamed.set()
                                                   onOutput(data)
                                               })
            output = Self.output(from: result, stopped: stoppedRuns.contains(runId))
        } catch {
            // Never rerun an edit on the host: it may have written its clone already.
            output = Output(exitCode: nil, output: "", timedOut: false, stopped: stoppedRuns.contains(runId),
                            notice: "The agent's environment stopped during this command.")
        }
        lanesByRun[runId] = nil
        editClonesByRun[runId] = nil
        stoppedRuns.remove(runId)
        await machine.releaseLane(lane)
        await MacBridgeService.shared.runEnded(runId)  // its Mac commands end with it
        let (changes, overflow) = collector.finish()
        output.changes = changes
        output.changesOverflow = overflow
        output.clones = workspace.clones.map { VMClone(real: $0.real, clone: $0.clone) }
        return output
    }

    /// A running edit run's workspace clones; none for any other run.
    func editClones(forRun runId: String) -> [VMClone] { editClonesByRun[runId] ?? [] }

    enum WorkspacePlan: Equatable {
        case reuse, refuse
        case make(discardExisting: Bool)
    }

    /// Session 3: a held (best-of-N) copy is reused, never re-cloned: re-cloning would lose the
    /// variant's edits, so a changed folder set refuses the run instead.
    nonisolated static func workspacePlan(existing: (roots: [String], held: Bool)?, roots: [String],
                                          held: Bool, fresh: Bool = false) -> WorkspacePlan {
        guard let existing else { return .make(discardExisting: false) }
        if existing.roots == roots && !fresh { return .reuse }
        // A held copy holds a version's unlanded edits: never re-cloned. Changed folders or a
        // fresh baseline (the backend lost the old one, so those edits can't land) refuse the run.
        return existing.held || held ? .refuse : .make(discardExisting: true)
    }

    /// The least recently used workspace past `max`, never a held one (nil: none may go).
    nonisolated static func evictionVictim(_ entries: [(id: String, used: Date, held: Bool)],
                                           max: Int) -> String? {
        guard entries.count > max else { return nil }
        return entries.filter { !$0.held }.min(by: { $0.used < $1.used })?.id
    }

    /// The workspace for `id` over exactly these roots (made on first use; recreated when the
    /// roots changed or the backend took a fresh baseline, unless it is held), or nil when a
    /// folder can't be cloned or a held copy would have to be re-cloned.
    /// Clone folders untouched this long belong to tasks long gone (pruned once per app run).
    static let staleWorkspaceAge: TimeInterval = 3 * 86_400
    private var prunedWorkspaces = false

    private func prepareWorkspace(_ id: String, roots: [String], held: Bool = false,
                                  fresh: Bool = false) -> ClonedWorkspace? {
        if !prunedWorkspaces {
            prunedWorkspaces = true
            ClonedWorkspace.prune(olderThan: Self.staleWorkspaceAge, keeping: Set(workspaces.keys))
        }
        let existing = workspaces[id].map { (roots: $0.roots, held: $0.held) }
        switch Self.workspacePlan(existing: existing, roots: roots, held: held, fresh: fresh) {
        case .reuse:
            workspaces[id]?.used = Date()
            workspaces[id]?.held = (workspaces[id]?.held ?? false) || held
            return workspaces[id]?.workspace
        case .refuse:
            return nil
        case .make:
            // A fresh baseline: never a clone made against an older state of the folder.
            workspaces[id]?.workspace.discard()
            workspaces[id] = nil
        }
        guard let workspace = try? ClonedWorkspace.prepared(id: id, roots: roots.map { URL(fileURLWithPath: $0) },
                                                            fresh: fresh) else {
            return nil
        }
        workspaces[id] = (roots, workspace, Date(), held)
        while let victim = Self.evictionVictim(
            workspaces.map { (id: $0.key, used: $0.value.used, held: $0.value.held) },
            max: Self.maxWorkspaces) {
            workspaces[victim]?.workspace.discard()
            workspaces[victim] = nil
        }
        return workspace
    }

    /// Session 3: the copies the backend discarded (`mission.bestof_discarded`): removed now,
    /// whether or not this run of the app made them.
    func discardWorkspaces(_ ids: [String]) {
        for id in ids where ClonedWorkspace.isValidID(id) {
            workspaces[id]?.workspace.discard()
            workspaces[id] = nil
            ClonedWorkspace.discardFolder(id: id)
        }
    }

    /// Owner Stop: INT to the run's process group, then KILL after the grace period.
    func stop(runId: String) {
        guard let lane = lanesByRun[runId], let machine else { return }
        stoppedRuns.insert(runId)
        machine.signal(lane: lane, .int)
        Task {
            try? await Task.sleep(nanoseconds: UInt64(Self.stopGraceSeconds * 1_000_000_000))
            await self.killIfStillRunning(runId: runId, lane: lane)
        }
    }

    private func killIfStillRunning(runId: String, lane: Int) {
        guard lanesByRun[runId] == lane, let machine else { return }
        machine.signal(lane: lane, .kill)
    }

    /// The running machine for exactly these roots, booting (or rebooting when idle or
    /// broken) as needed.
    private func machine(for roots: [String]) async -> LinuxMachine? {
        let mounts = roots + (Self.skillsFolder().map { ["skills:" + $0] } ?? [])
        if let machine, mountedRoots == mounts, machine.isHealthy { return machine }
        if let current = machine {
            guard lanesByRun.isEmpty else { return nil }  // busy with other folders: host engine
            await current.shutdown()
            machine = nil
        }
        let kernel = Self.assetDirectory.appendingPathComponent("Image")
        let rootfs = Self.assetDirectory.appendingPathComponent("agent-rootfs.cpio.gz")
        guard FileManager.default.isReadableFile(atPath: kernel.path),
              FileManager.default.isReadableFile(atPath: rootfs.path) else { return nil }
        var config = LinuxMachine.Configuration(kernel: kernel, initialRamdisk: rootfs)
        config.cpuCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount - 2, 6))
        config.memoryBytes = 2 << 30
        config.laneCount = 4
        config.laneUID = Int(getuid())
        config.shares = Self.shares(for: roots)
        if (try? ClonedWorkspace.preparedBase()) != nil { config.workspacesFolder = ClonedWorkspace.defaultBase }
        do {  // an install the app or VM died in is rolled back before the VM boots
            try snapshots.ensureDisk()
            try snapshots.recoverIfInterrupted()
            config.environmentDisk = snapshots.disk
        } catch {
            config.environmentDisk = nil  // nothing persists this time; the VM still runs
        }
        let next = LinuxMachine(config)
        let services = next.services
        next.bridge.setHandler { request in await MacBridgeService.shared.handle(request, services: services) }
        do {
            try await next.start()
        } catch {
            startFailure = String(describing: error)  // sticky: don't retry a broken setup per command
            return nil
        }
        machine = next
        mountedRoots = mounts
        if let governorLimit { await next.applyGovernor(limit: governorLimit) }
        return next
    }

    /// What Settings › Agent Environment shows (D3).
    struct EnvironmentReport: Equatable, Sendable {
        struct Snapshot: Equatable, Sendable, Identifiable {
            let url: URL
            let date: Date?
            let bytes: UInt64
            var id: String { url.lastPathComponent }
        }

        var imageInstalled: Bool
        var running: Bool
        var diskBytes: UInt64
        var snapshots: [Snapshot]
        var governorLimit: Double?
        var lanes: Int?
    }

    func environmentReport() -> EnvironmentReport {
        let fm = FileManager.default
        let image = fm.isReadableFile(atPath: Self.assetDirectory.appendingPathComponent("Image").path)
            && fm.isReadableFile(atPath: Self.assetDirectory.appendingPathComponent("agent-rootfs.cpio.gz").path)
        let snapshots = snapshots.list().map { url in
            EnvironmentReport.Snapshot(url: url, date: Self.snapshotDate(url.lastPathComponent),
                                       bytes: Self.allocatedBytes(url))
        }
        return EnvironmentReport(imageInstalled: image, running: machine != nil,
                                 diskBytes: Self.allocatedBytes(snapshotsDisk),
                                 snapshots: snapshots, governorLimit: governorLimit,
                                 lanes: machine.map { $0.laneCount })
    }

    private var snapshotsDisk: URL { Self.assetDirectory.appendingPathComponent("env.img") }

    /// Puts the environment back as it was at `snapshot` (stops the VM first; it starts again
    /// on the next command). Refused while commands are running in it.
    func rollback(to snapshot: URL) async throws {
        guard snapshots.list().contains(snapshot) else { throw AgentVMError.startFailed("no such restore point") }
        guard lanesByRun.isEmpty else { throw AgentVMError.startFailed("commands are running in the agent's environment") }
        if let current = machine {
            await current.shutdown()
            machine = nil
        }
        try snapshots.rollback(to: snapshot)
    }

    /// Space a file really takes (the disks are sparse).
    nonisolated static func allocatedBytes(_ url: URL) -> UInt64 {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return 0 }
        return UInt64(info.st_blocks) * 512
    }

    /// `env-2026-10-27T01-02-03Z[-n].img` (ISO 8601, ':' as '-') → its date.
    nonisolated static func snapshotDate(_ name: String) -> Date? {
        guard name.hasPrefix("env-") else { return nil }
        let stamp = String(name.dropFirst(4).prefix(20))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        return formatter.date(from: stamp)
    }

    /// `shell.governor`: the backend's concurrency limit sets how many VM commands run at
    /// once and how much memory the VM keeps (agent environment, I3).
    func applyGovernor(limit: Double) async {
        guard limit.isFinite, limit > 0, limit <= 64 else { return }
        governorLimit = limit
        await machine?.applyGovernor(limit: limit)
    }
}

/// Set from the lane's reader thread when the first chunk arrives.
private final class StreamFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
#endif
