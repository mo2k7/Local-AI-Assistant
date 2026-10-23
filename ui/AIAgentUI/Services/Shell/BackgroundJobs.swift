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
        let pid: pid_t                 // = its process group id
        let command: String
        let startedAt: Date
        let logPath: String
        let identity: ProcessTree.Identity?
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
        return Set(jobs.map(\.pid))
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
        return Darwin.kill(-job.pid, 0) == 0
    }

    /// The leader is the observed process, or it is gone but members of its
    /// group remain (a pid is never reused while it is a live group's id).
    private static func safeToSignalGroup(_ job: Job) -> Bool {
        if let identity = job.identity, let now = ProcessTree.identity(of: job.pid) {
            return now.startSeconds == identity.startSeconds && now.startMicroseconds == identity.startMicroseconds
        }
        return Darwin.kill(-job.pid, 0) == 0
    }

    private static func kill(_ job: Job, grace: TimeInterval) async {
        let strays = ProcessTree.StraySet()
        strays.refresh(under: job.pid, keepGroups: [])
        if safeToSignalGroup(job) { _ = Darwin.kill(-job.pid, SIGTERM) }
        strays.signalAll(SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, groupAlive(job) || strays.anyAlive() {
            strays.refresh(under: job.pid, keepGroups: [])       // catch strays spawned during the grace
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        strays.refresh(under: job.pid, keepGroups: [])
        if safeToSignalGroup(job) { _ = Darwin.kill(-job.pid, SIGKILL) }
        strays.signalAll(SIGKILL)
    }
}
#endif
