#if os(macOS)
import Darwin
import Foundation

/// The background jobs of one shell session. Each job leads its own process
/// group (started with job control on), so a foreground timeout never touches
/// it and `kill(-pgid, …)` stops the whole job. Jobs are identified by pid AND
/// start time, so a stop never signals a reused pid.
final class BackgroundJobs: @unchecked Sendable {
    struct Job: Sendable, Equatable {
        let runId: String
        let pid: pid_t                 // a live member of the job's process group
        let pgid: pid_t                // the process group to signal (kill -pgid)
        let command: String
        let startedAt: Date
        let logPath: String
        let identity: ProcessTree.Identity?

        init(runId: String, pid: pid_t, pgid: pid_t? = nil, command: String, startedAt: Date,
             logPath: String, identity: ProcessTree.Identity?) {
            self.runId = runId
            self.pid = pid
            self.pgid = pgid ?? pid
            self.command = command
            self.startedAt = startedAt
            self.logPath = logPath
            self.identity = identity
        }
    }

    private let lock = NSLock()
    private var jobs: [Job] = []

    init() {}

    func add(_ job: Job) {
        lock.lock(); jobs.append(job); lock.unlock()
    }

    /// The jobs whose process group still has a live member.
    func list() -> [Job] {
        lock.lock(); defer { lock.unlock() }
        jobs.removeAll { !Self.groupAlive($0) }
        return jobs
    }

    func job(runId: String) -> Job? {
        lock.lock(); defer { lock.unlock() }
        return jobs.first { $0.runId == runId }
    }

    /// Process group ids of every tracked job (alive or not).
    var groupIds: Set<pid_t> {
        lock.lock(); defer { lock.unlock() }
        return Set(jobs.map(\.pgid))
    }

    /// SIGTERM to the job's group (and anything it started that left the
    /// group), SIGKILL after `grace`. True when the job was tracked.
    @discardableResult
    func stop(runId: String, grace: TimeInterval) async -> Bool {
        let job: Job? = lock.withLock {
            guard let index = jobs.firstIndex(where: { $0.runId == runId }) else { return nil }
            return jobs.remove(at: index)
        }
        guard let job else { return false }
        await Self.kill(job, grace: grace)
        return true
    }

    func stopAll(grace: TimeInterval) async {
        let all: [Job] = lock.withLock {
            defer { jobs.removeAll() }
            return jobs
        }
        await withTaskGroup(of: Void.self) { group in
            for job in all { group.addTask { await Self.kill(job, grace: grace) } }
        }
    }

    // MARK: Signals

    static func groupAlive(_ job: Job) -> Bool {
        if let identity = job.identity, ProcessTree.isAlive(identity) { return true }
        return ProcessTree.groupHasLiveMembers(job.pgid)
    }

    /// Safe to signal the group while its observed member is still that process,
    /// or members of the group remain (a pgid is not reused while a live group
    /// holds it).
    private static func safeToSignalGroup(_ job: Job) -> Bool {
        if let identity = job.identity, ProcessTree.isAlive(identity) { return true }
        return ProcessTree.groupHasLiveMembers(job.pgid)
    }

    private static func kill(_ job: Job, grace: TimeInterval) async {
        let strays = ProcessTree.StraySet()
        strays.refresh(under: job.pgid, keepGroups: [])
        if safeToSignalGroup(job) { _ = Darwin.kill(-job.pgid, SIGTERM) }
        strays.signalAll(SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, groupAlive(job) || strays.anyAlive() {
            strays.refresh(under: job.pgid, keepGroups: [])       // catch strays spawned during the grace
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        strays.refresh(under: job.pgid, keepGroups: [])
        if safeToSignalGroup(job) { _ = Darwin.kill(-job.pgid, SIGKILL) }
        strays.signalAll(SIGKILL)
    }
}
#endif
