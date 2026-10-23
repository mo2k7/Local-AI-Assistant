#if os(macOS)
import Darwin
import Foundation

/// The safe launch of the shell engine (`ShellSession`, which also runs
/// computer use's `run_shell` since S7):
/// - the child is its OWN TCC-responsible process (Ruling 99: it never
///   inherits this app's Accessibility / Screen Recording / Input Monitoring
///   grants; no fallback when the disclaim is unavailable);
/// - `POSIX_SPAWN_CLOEXEC_DEFAULT`: only the descriptors the file actions set
///   up are inherited;
/// - default signal dispositions and an empty signal mask;
/// - a new process group (fds on /dev/null) or a new session whose
///   controlling terminal is a PTY slave (fds on the terminal), so the whole
///   tree can be killed with `kill(-pgid, …)`.
enum DisclaimedSpawn {
    // MARK: TCC disclaim

    /// Marks the spawn attributes so the child is its own TCC-responsible
    /// process. Returns 0 on success.
    typealias Disclaim = @Sendable (inout posix_spawnattr_t?) -> Int32

    private typealias DisclaimFunction = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    /// `responsibility_spawnattrs_setdisclaim`, resolved at run time from the
    /// process's loaded images (exported by libquarantine), or nil.
    static func disclaimFunction() -> UnsafeMutableRawPointer? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)      // RTLD_DEFAULT
        return dlsym(rtldDefault, "responsibility_spawnattrs_setdisclaim")
    }

    /// The real disclaim: -1 when the symbol is missing (fail closed).
    static let systemDisclaim: Disclaim = { attrs in
        guard let symbol = disclaimFunction() else { return -1 }
        let setDisclaim = unsafeBitCast(symbol, to: DisclaimFunction.self)
        return setDisclaim(&attrs, 1)
    }

    // MARK: Spawn

    enum Stdio: Sendable {
        /// fds 0–2 on /dev/null; the child leads a new process group.
        case devNull
        /// fd 0 opens this terminal (read/write) and fds 1–2 duplicate it; the
        /// child leads a new SESSION (and so a new process group), and the
        /// terminal becomes its controlling terminal.
        case terminal(path: String)
    }

    enum Failure: Error, Equatable {
        case prepare            // attributes / file actions could not be set up
        case disclaim           // the TCC disclaim failed: nothing was spawned
        case aborted            // `shouldAbort` said stop, right before the spawn
        case spawn(Int32)       // posix_spawn's error
    }

    /// Spawns `path` with `arguments` (argv[0] included). `environment` nil
    /// inherits this process's environment. `shouldAbort` is checked after the
    /// disclaim, immediately before the spawn. `childFd3` (if given) duplicates
    /// a parent fd onto the child's fd 3 — the app-private state-report pipe
    /// (Ruling 62a); with `POSIX_SPAWN_CLOEXEC_DEFAULT` it is the ONLY extra fd
    /// the child inherits.
    static func spawn(path: String, arguments: [String], environment: [String]?, stdio: Stdio,
                      workingDirectory: String? = nil, childFd3: Int32? = nil, childFd4: Int32? = nil,
                      disclaim: Disclaim, shouldAbort: () -> Bool = { false }) -> Result<pid_t, Failure> {
        var attrs: posix_spawnattr_t?
        guard posix_spawnattr_init(&attrs) == 0 else { return .failure(.prepare) }
        defer { posix_spawnattr_destroy(&attrs) }
        var all = sigset_t()
        sigfillset(&all)
        sigdelset(&all, SIGKILL)
        sigdelset(&all, SIGSTOP)
        var none = sigset_t()
        sigemptyset(&none)
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return .failure(.prepare) }
        defer { posix_spawn_file_actions_destroy(&actions) }

        var prepared: [Int32]
        switch stdio {
        case .devNull:
            prepared = [
                posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                      | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)),
                posix_spawnattr_setpgroup(&attrs, 0),          // new group, id = child pid
                posix_spawnattr_setsigdefault(&attrs, &all),
                posix_spawnattr_setsigmask(&attrs, &none),
                posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0),
                posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0),
                posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0),
            ]
        case .terminal(let tty):
            prepared = [
                // A new session: pgid = sid = child pid, and the first terminal
                // it opens (fd 0 below) becomes its controlling terminal.
                posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                      | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)),
                posix_spawnattr_setsigdefault(&attrs, &all),
                posix_spawnattr_setsigmask(&attrs, &none),
                posix_spawn_file_actions_addopen(&actions, 0, tty, O_RDWR, 0),
                posix_spawn_file_actions_adddup2(&actions, 0, 1),
                posix_spawn_file_actions_adddup2(&actions, 0, 2),
            ]
        }
        if let childFd3 {
            // Dup the state-report pipe onto fd 3. If it is already fd 3 we must
            // clear the close-on-exec bit (CLOEXEC_DEFAULT would otherwise shut
            // it); a dup2 to a different number re-opens it without CLOEXEC.
            if childFd3 == 3 {
                prepared.append(posix_spawn_file_actions_addinherit_np(&actions, 3))
            } else {
                prepared.append(posix_spawn_file_actions_adddup2(&actions, childFd3, 3))
            }
        }
        // Ruling 82f addendum: a background job's log, created and opened by the app.
        if let childFd4 {
            prepared.append(childFd4 == 4 ? posix_spawn_file_actions_addinherit_np(&actions, 4)
                                          : posix_spawn_file_actions_adddup2(&actions, childFd4, 4))
        }
        if let workingDirectory {
            // A post-fork, pre-exec chdir (the shared app must never chdir).
            // The portable call exists from macOS 26; the `_np` one before.
            if #available(macOS 26, *) {
                prepared.append(posix_spawn_file_actions_addchdir(&actions, workingDirectory))
            } else {
                prepared.append(posix_spawn_file_actions_addchdir_np(&actions, workingDirectory))
            }
        }
        guard prepared.allSatisfy({ $0 == 0 }) else { return .failure(.prepare) }
        // Ruling 99: never spawn with this app's TCC grants; no fallback.
        guard disclaim(&attrs) == 0 else { return .failure(.disclaim) }

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?]? = environment.map { $0.map { strdup($0) } + [nil] }
        defer { envp?.forEach { free($0) } }
        if shouldAbort() { return .failure(.aborted) }
        var pid: pid_t = 0
        let spawned: Int32
        if let envp {
            spawned = envp.withUnsafeBufferPointer { env in
                posix_spawn(&pid, path, &actions, &attrs, argv, env.baseAddress)
            }
        } else {
            spawned = posix_spawn(&pid, path, &actions, &attrs, argv, environ)
        }
        return spawned == 0 ? .success(pid) : .failure(.spawn(spawned))
    }

    /// Observes `pid`'s exit WITHOUT reaping it (the pid, and so the group id,
    /// stay reserved while the leader is a zombie).
    static func waitForExitWithoutReaping(_ pid: pid_t) async -> siginfo_t {
        await withCheckedContinuation { (cont: CheckedContinuation<siginfo_t, Never>) in
            DispatchQueue.global().async {
                var si = siginfo_t()
                while waitid(P_PID, id_t(pid), &si, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
                cont.resume(returning: si)
            }
        }
    }

    // MARK: Group kill

    /// SIGTERM to the whole group on timeout/cancel. `finish()` runs after the
    /// leader exited and before it is reaped: it waits out the rest of the
    /// grace period (if a SIGTERM was sent) and sends the final SIGKILL, so no
    /// signal is ever sent after the reap.
    ///
    /// `onSignal` (optional) is called with every signal the group gets, under
    /// the same lock, so a caller can deliver it to processes that left the
    /// group too (ShellSession's descendant sweep).
    final class GroupKiller: @unchecked Sendable {
        enum Reason { case timeout, cancelled }
        private let lock = NSLock()
        private let pgid: pid_t
        private let grace: TimeInterval
        private let onSignal: (@Sendable (Int32) -> Void)?
        private var termSentAt: Date?
        private var storedReason: Reason?
        private var reaped = false

        init(pgid: pid_t, grace: TimeInterval, onSignal: (@Sendable (Int32) -> Void)? = nil) {
            self.pgid = pgid
            self.grace = grace
            self.onSignal = onSignal
        }

        var reason: Reason? { lock.lock(); defer { lock.unlock() }; return storedReason }

        func terminate(reason: Reason) {
            lock.lock()
            // After the reap the pgid may be reused: never signal it, and a
            // timeout racing the leader's exit is not recorded as the reason.
            guard !reaped else { lock.unlock(); return }
            if storedReason == nil { storedReason = reason }
            let first = termSentAt == nil
            if first {
                termSentAt = Date()
                _ = Darwin.kill(-pgid, SIGTERM)       // under the lock: can't interleave with markReaped
                onSignal?(SIGTERM)
            }
            lock.unlock()
            guard first else { return }
            // Z1: a group that ignores SIGTERM still dies after the grace period
            // (its leader may never exit on its own, so `finish` would never run).
            let (pgid, grace) = (self.pgid, self.grace)
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if !self.reaped {
                    _ = Darwin.kill(-pgid, SIGKILL)
                    self.onSignal?(SIGKILL)
                }
                self.lock.unlock()
            }
        }

        /// Like `finish()`, but stops waiting as soon as `settled()` is true
        /// (nothing left to kill), then sends the final SIGKILL.
        func finish(pollingUntil settled: @Sendable () -> Bool) async {
            if let sentAt {
                while grace - Date().timeIntervalSince(sentAt) > 0, !settled() {
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
            }
            lock.withLock {
                if !reaped {
                    _ = Darwin.kill(-pgid, SIGKILL)
                    onSignal?(SIGKILL)
                }
            }
        }

        /// Called right before the leader is reaped: disarms the delayed kill.
        func markReaped() {
            lock.lock(); reaped = true; lock.unlock()
        }

        private var sentAt: Date? { lock.lock(); defer { lock.unlock() }; return termSentAt }

        func finish() async {
            if let sentAt {
                let remaining = grace - Date().timeIntervalSince(sentAt)
                if remaining > 0 {
                    // Not cancellable: the group must get its SIGKILL.
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        DispatchQueue.global().asyncAfter(deadline: .now() + remaining) { c.resume() }
                    }
                }
            }
            lock.withLock {
                if !reaped {
                    _ = Darwin.kill(-pgid, SIGKILL)
                    onSignal?(SIGKILL)
                }
            }
        }
    }
}

/// Process identity and tree helpers (libproc). An identity carries the start
/// time, so a signal is only ever sent to the SAME process that was observed,
/// never to a reused pid.
enum ProcessTree {
    struct Identity: Sendable, Hashable {
        let pid: pid_t
        let pgid: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    static func identity(of pid: pid_t) -> Identity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Identity(pid: pid, pgid: pid_t(info.pbi_pgid),
                        startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }

    /// True while the process observed as `id` is still running (same start time).
    static func isAlive(_ id: Identity) -> Bool {
        guard let now = identity(of: id.pid) else { return false }
        return now.startSeconds == id.startSeconds && now.startMicroseconds == id.startMicroseconds
    }

    static func children(of pid: pid_t) -> [pid_t] {
        listPids(filter: UInt32(PROC_PPID_ONLY), arg: UInt32(pid))
    }

    /// `proc_listpids`, growing the buffer until it isn't full (so a large fan
    /// of children/group members is never silently truncated).
    private static func listPids(filter: UInt32, arg: UInt32) -> [pid_t] {
        var capacity = 1024
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let bytes = buffer.withUnsafeMutableBytes { raw in
                proc_listpids(filter, arg, raw.baseAddress, Int32(raw.count))
            }
            guard bytes > 0 else { return [] }
            let count = Int(bytes) / MemoryLayout<pid_t>.stride
            if count < capacity { return Array(buffer.prefix(count)).filter { $0 > 0 } }
            capacity *= 2                                    // buffer was full: it may have truncated
            if capacity > 262_144 { return Array(buffer.prefix(count)).filter { $0 > 0 } }
        }
    }

    /// Every live descendant of `pid` (breadth first), with identities. A
    /// process for which `prune` is true is skipped together with its subtree.
    static func descendants(of pid: pid_t, limit: Int = 4096,
                            prune: (Identity) -> Bool = { _ in false }) -> [Identity] {
        var result: [Identity] = []
        var seen: Set<pid_t> = [pid]
        var queue = [pid]
        while let next = queue.first, result.count < limit {
            queue.removeFirst()
            for child in children(of: next) where !seen.contains(child) {
                seen.insert(child)
                guard let id = identity(of: child) else { continue }
                if prune(id) { continue }
                result.append(id)
                queue.append(child)
            }
        }
        return result
    }

    /// Sends `sig` to the observed process only if it is still that process.
    @discardableResult
    static func signal(_ id: Identity, _ sig: Int32) -> Bool {
        guard isAlive(id) else { return false }
        return Darwin.kill(id.pid, sig) == 0
    }

    /// The live (non-zombie) members of process group `pgid`, excluding
    /// `excluding` (the group leader). Identities carry the start time, so a
    /// later signal can't reach a reused pid. Used to discover a background job
    /// from the OS after its launching shell exits (F1 / Ruling 62a) — never
    /// from anything the command printed.
    static func liveGroupMembers(pgid: pid_t, excluding: pid_t) -> [Identity] {
        var result: [(id: Identity, ppid: pid_t)] = []
        for pid in listPids(filter: UInt32(PROC_PGRP_ONLY), arg: UInt32(pgid)) where pid > 0 && pid != excluding {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB),
                  pid_t(info.pbi_pgid) == pgid else { continue }
            result.append((Identity(pid: pid, pgid: pid_t(info.pbi_pgid),
                                    startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec),
                           pid_t(info.pbi_ppid)))
        }
        let members = Set(result.map(\.id.pid))
        // The subtree root(s) of the group come first: a process whose parent is
        // no longer a group member (reparented to launchd once the launching
        // shell was reaped) — that is the backgrounded command, which persists,
        // not its transient pipeline helpers. Deterministic representative.
        return result.sorted { a, b in
            let ar = !members.contains(a.ppid), br = !members.contains(b.ppid)
            if ar != br { return ar }
            return a.id.pid < b.id.pid
        }.map(\.id)
    }

    /// True while some process other than a zombie is in process group `pgid`.
    static func groupHasLiveMembers(_ pgid: pid_t) -> Bool {
        for pid in listPids(filter: UInt32(PROC_PGRP_ONLY), arg: UInt32(pgid)) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) {
                return true
            }
        }
        return false
    }

    /// Accumulates the descendant process groups that left a tree, across the
    /// kill escalation. `refresh` re-enumerates and unions in the new ones, so
    /// a stray spawned after the first snapshot (but before the leader exits)
    /// is still signalled. Identities carry the start time, so a signal never
    /// reaches a reused pid.
    final class StraySet: @unchecked Sendable {
        private let lock = NSLock()
        private var members: [pid_t: Identity] = [:]

        func refresh(under pid: pid_t, keepGroups: Set<pid_t>) {
            let fresh = ProcessTree.descendants(of: pid) { keepGroups.contains($0.pgid) }
                .filter { $0.pgid != pid }
            lock.withLock { for id in fresh where members[id.pid] == nil { members[id.pid] = id } }
        }

        func signalAll(_ sig: Int32) {
            let all = lock.withLock { Array(members.values) }
            all.forEach { ProcessTree.signal($0, sig) }
        }

        func anyAlive() -> Bool {
            let all = lock.withLock { Array(members.values) }
            return all.contains(where: ProcessTree.isAlive)
        }
    }

    /// The current working directory of `pid` (the kernel's view; a shell
    /// can't spoof it).
    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[..<end], as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
#endif
