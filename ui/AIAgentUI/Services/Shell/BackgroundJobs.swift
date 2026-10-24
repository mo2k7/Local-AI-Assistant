#if os(macOS)
import Darwin
import Foundation

/// Background jobs owned by one shell session. New jobs retain their direct
/// ShellProcess child until waitpid supplies the real exit/signal status. Stop
/// terminates and reaps that child and its descendants. Legacy/test registrations
/// without an owned leader retain Ruling 62g's start-time checks before signalling:
/// never send a group signal after pid/pgid reuse, and signal recorded descendants
/// directly only while their recorded identity is still alive.
final class BackgroundJobs: @unchecked Sendable {
    struct Job: Sendable, Equatable {
        let runId: String
        let pid: pid_t                 // a live member of the job's process group (the representative)
        let pgid: pid_t                // the process group to signal (kill -pgid)
        let command: String
        let startedAt: Date
        let logPath: String
        let identity: ProcessTree.Identity?
        /// The launching shell (pid == pgid) as observed at launch.
        let leader: ProcessTree.Identity?
        var running = true
        var exitCode: Int32?
        var signal: Int32?
        var stopped = false
        var endedAt: Date?
        var cwd = ""

        init(runId: String, pid: pid_t, pgid: pid_t? = nil, command: String, startedAt: Date,
             logPath: String, identity: ProcessTree.Identity?, leader: ProcessTree.Identity? = nil) {
            self.runId = runId
            self.pid = pid
            self.pgid = pgid ?? pid
            self.command = command
            self.startedAt = startedAt
            self.logPath = logPath
            self.identity = identity
            self.leader = leader
        }
    }

    private let lock = NSLock()
    private var jobs: [Job] = []
    /// Recorded identities per job (members and their descendants).
    private var tracked: [String: Set<ProcessTree.Identity>] = [:]
    /// Owned, unreaped leaders preserve real waitpid status and process identity.
    private var owned: [String: ShellProcess] = [:]

    init() {}

    /// Registers a job with the members discovered for it (its representative
    /// is always recorded).
    func add(_ job: Job, members: [ProcessTree.Identity] = []) {
        var ids = Set(members)
        if let identity = job.identity { ids.insert(identity) }
        lock.withLock {
            jobs.append(job)
            tracked[job.runId, default: []].formUnion(ids)
        }
        refresh(job)
    }

    /// Own a direct child until it exits or Stop terminates it. Waiting for exit
    /// does not claim ShellProcess's termination task: Stop can still signal it.
    func adopt(_ job: Job, process: ShellProcess) {
        lock.withLock { owned[job.runId] = process }
        add(job)
        Task {
            _ = await DisclaimedSpawn.waitForExitWithoutReaping(process.pid)
            let status = await process.terminate(grace: 0, keepGroups: [])
            self.ended(job.runId, status: status)
        }
    }

    private func ended(_ runId: String, status: Int32?) {
        lock.withLock {
            if let index = jobs.firstIndex(where: { $0.runId == runId }) {
                jobs[index].running = false
                jobs[index].exitCode = status.flatMap(ShellProcess.exitCode(fromWaitStatus:))
                jobs[index].signal = status.flatMap(ShellProcess.signal(fromWaitStatus:))
                if jobs[index].endedAt == nil { jobs[index].endedAt = Date() }
            }
            owned[runId] = nil
            tracked[runId] = nil
            // Retain final statuses for reliable/coalesced IPC snapshots, bounded.
            while jobs.filter({ !$0.running }).count > 50,
                  let index = jobs.firstIndex(where: { !$0.running }) {
                jobs.remove(at: index)
            }
        }
    }

    /// All live jobs and the last 50 completed statuses. UI uses list(); the
    /// backend reports each completion once on the next action=jobs call.
    func snapshot(afterRead: (() -> Void)? = nil) -> [Job] {
        // Capture legacy registrations and ownership atomically. An owned child
        // may finish after this lock is released; liveness polling must never
        // overwrite its actual waitpid status with an unknown legacy status.
        let all = lock.withLock { jobs.filter { $0.running && owned[$0.runId] == nil } }
        afterRead?()  // Deterministic test seam for a child exiting during the snapshot.
        for job in all {
            refresh(job)
            if !isAlive(job) { ended(job.runId, status: nil) }
        }
        return lock.withLock { jobs }
    }

    func list() -> [Job] { snapshot().filter(\.running) }

    func job(runId: String) -> Job? {
        lock.withLock { jobs.first { $0.runId == runId } }
    }

    /// Process group ids of every tracked job.
    var groupIds: Set<pid_t> {
        lock.withLock { Set(jobs.filter(\.running).map(\.pgid)) }
    }

    /// SIGTERM to the job (its verified group and every recorded identity),
    /// SIGKILL after `grace`. True when the job was tracked.
    @discardableResult
    func stop(runId: String, grace: TimeInterval) async -> Bool {
        guard let job = job(runId: runId), job.running else { return false }
        let process = lock.withLock {
            if let index = jobs.firstIndex(where: { $0.runId == runId }) { jobs[index].stopped = true }
            return owned[runId]
        }
        if let process {
            let status = await process.terminate(grace: grace, keepGroups: [])
            ended(runId, status: status)
        } else {
            await kill(job, grace: grace)
            ended(runId, status: nil)
        }
        return true
    }

    func stopAll(grace: TimeInterval) async {
        let all = lock.withLock { jobs.filter(\.running) }
        await withTaskGroup(of: Void.self) { group in
            for job in all {
                group.addTask { _ = await self.stop(runId: job.runId, grace: grace) }
            }
        }
    }

    // MARK: Verification (Ruling 62g)

    private func identities(_ job: Job) -> Set<ProcessTree.Identity> {
        lock.withLock { tracked[job.runId] ?? [] }
    }

    /// True while `job.pgid` is provably still the job's process group.
    func groupIsVerified(_ job: Job) -> Bool {
        // A live process owns pid == pgid: it must be the recorded leader.
        if let owner = ProcessTree.identity(of: job.pgid) {
            guard let leader = job.leader else { return false }
            return owner.startSeconds == leader.startSeconds && owner.startMicroseconds == leader.startMicroseconds
        }
        // No process owns the id: it is ours only while a recorded member is
        // still alive in it (then the id can't have been handed out again).
        for id in identities(job) where id.pid != job.pgid && ProcessTree.isAlive(id) {
            if let now = ProcessTree.identity(of: id.pid), now.pgid == job.pgid { return true }
        }
        return false
    }

    /// Records the job's current group members (only while the group is
    /// verified) and the descendants of its live recorded processes.
    private func refresh(_ job: Job) {
        var add: [ProcessTree.Identity] = []
        if groupIsVerified(job) { add += ProcessTree.liveGroupMembers(pgid: job.pgid, excluding: job.pgid) }
        for id in identities(job) where ProcessTree.isAlive(id) {
            add += ProcessTree.descendants(of: id.pid)
        }
        guard !add.isEmpty else { return }
        lock.withLock { tracked[job.runId, default: []].formUnion(add) }
    }

    /// The job still has a live process of its own.
    func isAlive(_ job: Job) -> Bool {
        if !job.running { return false }
        if identities(job).contains(where: { ProcessTree.isAlive($0) }) { return true }
        return groupIsVerified(job) && ProcessTree.groupHasLiveMembers(job.pgid)
    }

    // MARK: Signals

    private func signal(_ job: Job, _ sig: Int32) {
        refresh(job)
        if groupIsVerified(job) { _ = Darwin.kill(-job.pgid, sig) }
        for id in identities(job) { ProcessTree.signal(id, sig) }
    }

    private func kill(_ job: Job, grace: TimeInterval) async {
        signal(job, SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, isAlive(job) {
            refresh(job)                                    // catch processes started during the grace
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        signal(job, SIGKILL)
    }
}
#endif
