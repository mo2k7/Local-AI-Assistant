#if os(macOS)
import Darwin
import Foundation

/// The background jobs of one shell session. A job is the work a background
/// run left in the run's own process group (the launching shell's group,
/// pgid = the shell's pid) after that shell exited and was reaped.
///
/// Ruling 62g (pid reuse): the shell is reaped, so the group id is only a
/// NUMBER. The app records the shell's identity (pid == pgid, start time) at
/// launch and every member it discovers (pid, start time), and before any
/// signal checks the group is still the job's:
/// - a live process with pid == pgid whose start time differs from the
///   recorded leader → the id was reused → `kill(-pgid)` is never sent;
/// - otherwise `kill(-pgid)` is sent only while a recorded member still IN
///   the group is alive (XNU never hands out a pid that is in use as a
///   process-group id, so while one of ours is in the group no outsider can
///   own it).
/// Recorded identities are also signalled directly (start-time checked), so a
/// member that left the group (`setsid`) is still stopped, and descendants are
/// only ever walked from a recorded process that is still alive — never from
/// the reaped shell's pid.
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

    /// The jobs that still have a live process of their own.
    func list() -> [Job] {
        let all = lock.withLock { jobs }
        for job in all { refresh(job) }
        let alive = Set(all.filter { isAlive($0) }.map(\.runId))
        return lock.withLock {
            let dead = jobs.filter { !alive.contains($0.runId) }.map(\.runId)
            jobs.removeAll { !alive.contains($0.runId) }
            for key in dead { tracked[key] = nil }
            return jobs
        }
    }

    func job(runId: String) -> Job? {
        lock.withLock { jobs.first { $0.runId == runId } }
    }

    /// Process group ids of every tracked job.
    var groupIds: Set<pid_t> {
        lock.withLock { Set(jobs.map(\.pgid)) }
    }

    /// SIGTERM to the job (its verified group and every recorded identity),
    /// SIGKILL after `grace`. True when the job was tracked.
    @discardableResult
    func stop(runId: String, grace: TimeInterval) async -> Bool {
        let job: Job? = lock.withLock {
            guard let index = jobs.firstIndex(where: { $0.runId == runId }) else { return nil }
            return jobs.remove(at: index)
        }
        guard let job else { return false }
        await kill(job, grace: grace)
        lock.withLock { tracked[runId] = nil }
        return true
    }

    func stopAll(grace: TimeInterval) async {
        let all: [Job] = lock.withLock {
            defer { jobs.removeAll() }
            return jobs
        }
        await withTaskGroup(of: Void.self) { group in
            for job in all { group.addTask { await self.kill(job, grace: grace) } }
        }
        lock.withLock { for job in all { tracked[job.runId] = nil } }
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
