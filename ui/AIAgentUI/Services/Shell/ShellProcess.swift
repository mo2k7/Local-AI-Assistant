#if os(macOS)
import Darwin
import Foundation

enum ShellLaunchError: Error, Equatable {
    case pty                    // no pseudo-terminal could be set up
    case disclaim               // the TCC disclaim failed: nothing was spawned
    case spawn(Int32)           // posix_spawn's error (e.g. the cwd is gone)
}

/// One sandboxed `/bin/bash` on a PTY:
/// `sandbox-exec -p <profile> /bin/bash --noprofile --norc -c <bootstrap>`,
/// spawned disclaimed, in its own session (pgid = sid = pid) with the PTY
/// slave as its controlling terminal and fds 0–2.
///
/// The command is passed as the bash `-c` argument (never through the terminal).
/// The run ends when the process exits (Ruling 62a: nothing it prints is
/// parsed); its status comes from `waitpid`.
///
/// Output is read from the PTY master on a private serial queue and handed to
/// the attached `RunCollector`. A process source reports the shell's exit.
final class ShellProcess: @unchecked Sendable {

    let pid: pid_t
    let ttyPath: String
    let queue: DispatchQueue
    /// The process as observed right after the spawn (pid == pgid, start
    /// time): a background job's group is verified against it (Ruling 62g).
    let leaderIdentity: ProcessTree.Identity?

    private let lock = NSLock()
    private var masterFd: Int32
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var exitedFlag = false
    private var termination: Task<Int32?, Never>?
    private var collector: RunCollector?          // touched on `queue` only
    /// Bytes read before the run's collector was attached (`queue` only). Reading starts
    /// at spawn and the collector arrives a moment later, so a fast program (the
    /// privileged path has no bash bootstrap) could otherwise lose its whole output.
    private var early: [UInt8] = []
    /// More than any output cap: `early` only spans the instant before `attach`.
    static let maxEarlyBytes = 8 * 1_048_576

    private init(pid: pid_t, master: Int32, ttyPath: String) {
        self.pid = pid
        self.masterFd = master
        self.ttyPath = ttyPath
        self.leaderIdentity = ProcessTree.identity(of: pid)       // not reaped yet: still ours
        self.queue = DispatchQueue(label: "aiagent.shell.pty.\(pid)")
    }

    var isExited: Bool { lock.withLock { exitedFlag } }

    // MARK: Launch

    /// One sandboxed command: `sandbox-exec -p <profile> /bin/bash … -c <script>`
    /// (Ruling 56: a FRESH process per command, so functions / aliases / shell
    /// options never persist; the app carries cwd + filtered env between runs).
    static func launch(script: String, environment: [String: String], workingDirectory: String?,
                       childFd3: Int32? = nil, childFd4: Int32? = nil, disclaim: @escaping DisclaimedSpawn.Disclaim,
                       profile: (String) -> String) -> Result<ShellProcess, ShellLaunchError> {
        guard let (master, slave, tty) = openTerminal() else { return .failure(.pty) }
        let arguments = ["/usr/bin/sandbox-exec", "-p", profile(tty),
                         "/bin/bash", "--noprofile", "--norc", "-c", script]
        return finishLaunch(path: "/usr/bin/sandbox-exec", arguments: arguments, environment: environment,
                            workingDirectory: workingDirectory, master: master, slave: slave, tty: tty,
                            childFd3: childFd3, childFd4: childFd4, disclaim: disclaim)
    }

    /// Ruling 77f: a one-shot ARGV (no shell) under `sandbox-exec` on its own PTY.
    static func launchSandboxedArgv(arguments: [String], environment: [String: String], workingDirectory: String?,
                                    disclaim: @escaping DisclaimedSpawn.Disclaim,
                                    profile: (String) -> String) -> Result<ShellProcess, ShellLaunchError> {
        guard !arguments.isEmpty, let (master, slave, tty) = openTerminal() else { return .failure(.pty) }
        let full = ["/usr/bin/sandbox-exec", "-p", profile(tty)] + arguments
        return finishLaunch(path: "/usr/bin/sandbox-exec", arguments: full, environment: environment,
                            workingDirectory: workingDirectory, master: master, slave: slave, tty: tty,
                            disclaim: disclaim)
    }

    /// A one-shot child on its own PTY, NOT under sandbox-exec and with no
    /// bootstrap loop — it runs `arguments` and exits (the privileged sudo
    /// path, Ruling 26).
    static func launchRaw(arguments: [String], environment: [String: String], workingDirectory: String?,
                          disclaim: @escaping DisclaimedSpawn.Disclaim) -> Result<ShellProcess, ShellLaunchError> {
        guard let path = arguments.first else { return .failure(.spawn(EINVAL)) }
        guard let (master, slave, tty) = openTerminal() else { return .failure(.pty) }
        return finishLaunch(path: path, arguments: arguments, environment: environment,
                            workingDirectory: workingDirectory, master: master, slave: slave, tty: tty,
                            disclaim: disclaim)
    }

    /// Opens a PTY, with echo, flow control and CR/NL translation off on the
    /// slave. Returns the non-blocking master fd, the OPEN slave fd (the caller
    /// closes it only after the spawn, so the master never sees a spurious EOF
    /// before the child has opened the terminal) and the slave device path.
    private static func openTerminal() -> (master: Int32, slave: Int32, tty: String)? {
        // O_CLOEXEC atomically (no window where a concurrent spawn on another
        // thread could inherit the master); spawns also use CLOEXEC_DEFAULT.
        var master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC)
        if master < 0 {
            master = posix_openpt(O_RDWR | O_NOCTTY)
            if master >= 0 { _ = fcntl(master, F_SETFD, FD_CLOEXEC) }
        }
        guard master >= 0 else { return nil }
        var nameBuffer = [CChar](repeating: 0, count: 128)
        guard grantpt(master) == 0, unlockpt(master) == 0,
              ptsname_r(master, &nameBuffer, nameBuffer.count) == 0 else {
            close(master); return nil
        }
        let tty = String(decoding: nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let slave = open(tty, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else { close(master); return nil }
        var t = termios()
        guard tcgetattr(slave, &t) == 0 else { close(master); close(slave); return nil }
        // No echo (nothing written to the terminal is echoed back), no output
        // post-processing (bytes arrive as written, "\n" not "\r\n"), no
        // flow control or CR translation on input.
        t.c_lflag &= ~tcflag_t(ECHO | ECHOE | ECHOK | ECHONL | ECHOCTL | ECHOKE)
        t.c_oflag &= ~tcflag_t(OPOST)
        t.c_iflag &= ~tcflag_t(IXON | IXOFF | ICRNL | INLCR)
        guard tcsetattr(slave, TCSANOW, &t) == 0 else { close(master); close(slave); return nil }
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)      // CLOEXEC set atomically above
        return (master, slave, tty)
    }

    private static func finishLaunch(path: String, arguments: [String], environment: [String: String],
                                     workingDirectory: String?, master: Int32, slave: Int32, tty: String,
                                     childFd3: Int32? = nil, childFd4: Int32? = nil,
                                     disclaim: @escaping DisclaimedSpawn.Disclaim)
        -> Result<ShellProcess, ShellLaunchError> {
        defer { close(slave) }          // after the spawn: the child holds its own copy by then
        let env = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let spawned = DisclaimedSpawn.spawn(path: path, arguments: arguments, environment: env,
                                            stdio: .terminal(path: tty), workingDirectory: workingDirectory,
                                            childFd3: childFd3, childFd4: childFd4, disclaim: disclaim)
        switch spawned {
        case .success(let pid):
            let process = ShellProcess(pid: pid, master: master, ttyPath: tty)
            process.start()
            return .success(process)
        case .failure(let failure):
            close(master)
            switch failure {
            case .disclaim: return .failure(.disclaim)
            case .spawn(let error): return .failure(.spawn(error))
            case .prepare, .aborted: return .failure(.spawn(EINVAL))
            }
        }
    }

    private func start() {
        let read = DispatchSource.makeReadSource(fileDescriptor: masterFd, queue: queue)
        read.setEventHandler { [weak self] in
            guard let self else { return }
            if self.drain(maxReads: 8) { self.readEnded() }
        }
        read.setCancelHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if self.masterFd >= 0 { close(self.masterFd); self.masterFd = -1 }
            }
        }
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in
            guard let self else { return }
            _ = self.drain(maxReads: 64)                 // what the shell wrote before it exited
            self.lock.withLock { self.exitedFlag = true }
            self.exitSource?.cancel()
            self.collector?.finish(.eof)
        }
        lock.withLock {
            readSource = read
            exitSource = exit
        }
        read.resume()
        exit.resume()
    }

    /// Reads what is available (bounded, so timers on the queue still run under
    /// a flood). True at end of file.
    private func drain(maxReads: Int) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        for _ in 0..<maxReads {
            let n: Int = lock.withLock {
                guard masterFd >= 0 else { return 0 }
                return buffer.withUnsafeMutableBytes { Darwin.read(masterFd, $0.baseAddress, $0.count) }
            }
            if n > 0 {
                if let collector {
                    collector.ingest(buffer[0..<n])
                } else if early.count < Self.maxEarlyBytes {
                    early.append(contentsOf: buffer[0..<min(n, Self.maxEarlyBytes - early.count)])
                }
                continue
            }
            if n == 0 { return true }
            switch errno {
            case EAGAIN: return false
            case EINTR: continue
            default: return true                         // EIO: no process holds the terminal any more
            }
        }
        return false
    }

    private func readEnded() {
        // A closed terminal is always readable: stop polling. The run does NOT
        // end here — end of command is the process exiting (Ruling 62a), so a
        // command that closes its stdio (`exec >/dev/null`) and keeps working is
        // not cut short. The exit source finishes the collector.
        readSource?.cancel()
    }

    // MARK: Runs

    /// Attaches `collector` (on the queue). It first gets what the process wrote before
    /// this call (each process has exactly one run, so that output is the run's own).
    /// A collector attached to an exited shell then ends at once.
    func attach(_ collector: RunCollector) {
        queue.async {
            self.collector = collector
            if !self.early.isEmpty {
                let pending = self.early
                self.early = []
                collector.ingest(pending[...])
            }
            if self.isExited { collector.finish(.eof) }
        }
    }

    func detach(_ collector: RunCollector) {
        queue.async { if self.collector === collector { self.collector = nil } }
    }

    // MARK: Termination

    /// Kills the shell's process group and every descendant that left it
    /// (except subtrees led by `keepGroups`, the session's background jobs):
    /// SIGTERM, then SIGKILL after `grace`. Then reaps the shell and closes
    /// the terminal. Idempotent. Returns the shell's wait status.
    @discardableResult
    func terminate(grace: TimeInterval, keepGroups: Set<pid_t>) async -> Int32? {
        let task: Task<Int32?, Never> = lock.withLock {
            if let termination { return termination }
            let pid = self.pid
            let created = Task { () -> Int32? in
                // Strays are the descendants that left the group (setsid, a new
                // `set -m` job). Re-snapshot on every signal and keep the union,
                // so a stray spawned between SIGTERM and the leader's exit is
                // still killed (identities carry start time, so a dead pid is a
                // no-op, never a reused pid).
                let strays = ProcessTree.StraySet()
                strays.refresh(under: pid, keepGroups: keepGroups)
                let killer = DisclaimedSpawn.GroupKiller(pgid: pid, grace: grace) { sig in
                    strays.refresh(under: pid, keepGroups: keepGroups)
                    strays.signalAll(sig)
                }
                killer.terminate(reason: .cancelled)
                _ = await DisclaimedSpawn.waitForExitWithoutReaping(pid)
                // SIGKILL whatever is still alive when the grace period ends;
                // stop waiting early once the group and the strays are gone.
                await killer.finish(pollingUntil: {
                    !ProcessTree.groupHasLiveMembers(pid) && !strays.anyAlive()
                })
                killer.markReaped()
                let status = await withCheckedContinuation { (c: CheckedContinuation<Int32?, Never>) in
                    DispatchQueue.global().async {
                        var status: Int32 = 0
                        var r: pid_t
                        repeat { r = waitpid(pid, &status, 0) } while r == -1 && errno == EINTR
                        c.resume(returning: r == pid ? status : nil)
                    }
                }
                self.closeTerminal()
                return status
            }
            termination = created
            return created
        }
        return await task.value
    }

    /// Reaps the shell WITHOUT signalling its process group, then closes the
    /// terminal (F1 / Ruling 62a: a background run leaves its own process group
    /// alive so the app can register the job from the OS). Idempotent.
    @discardableResult
    func reapOnly() async -> Int32? {
        let task: Task<Int32?, Never> = lock.withLock {
            if let termination { return termination }
            let pid = self.pid
            let created = Task { () -> Int32? in
                let status = await withCheckedContinuation { (c: CheckedContinuation<Int32?, Never>) in
                    DispatchQueue.global().async {
                        var status: Int32 = 0
                        var r: pid_t
                        repeat { r = waitpid(pid, &status, 0) } while r == -1 && errno == EINTR
                        c.resume(returning: r == pid ? status : nil)
                    }
                }
                self.closeTerminal()
                return status
            }
            termination = created
            return created
        }
        return await task.value
    }

    private func closeTerminal() {
        let (read, exit) = lock.withLock { (readSource, exitSource) }
        exit?.cancel()
        if let read {
            read.cancel()                                 // its cancel handler closes the master
        } else {
            lock.withLock { if masterFd >= 0 { close(masterFd); masterFd = -1 } }
        }
    }

    /// The decoded exit code of a wait status, or nil if it was a signal.
    static func exitCode(fromWaitStatus status: Int32) -> Int32? {
        (status & 0x7f) == 0 ? (status >> 8) & 0xff : nil
    }

    /// The signal that killed the process (B-M5), or nil if it exited normally.
    static func signal(fromWaitStatus status: Int32) -> Int32? {
        let sig = status & 0x7f
        return sig != 0 && sig != 0x7f ? sig : nil
    }
}

#endif
