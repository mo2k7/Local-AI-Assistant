import Darwin
import Foundation
import HelperSpawn

/// Runs one command in its own process group with captured, capped output. Stop and the
/// timeout end the whole group: TERM, then KILL after a grace.
public final class ProcessRunner: @unchecked Sendable {
    /// Who an owner command runs as (the helper itself is root).
    public struct Account: Sendable, Equatable {
        public let uid: uid_t
        public let gid: gid_t
        public let groups: [gid_t]

        public init(uid: uid_t, gid: gid_t, groups: [gid_t]) {
            self.uid = uid
            self.gid = gid
            self.groups = groups
        }
    }

    public struct Spec: Sendable {
        public var executable: String
        public var argv: [String]
        public var environment: [String: String]
        public var cwd: String?
        public var stdin: Data
        public var timeout: TimeInterval
        /// Set: fork, drop to this account (never back to root), then exec. Nil: as is.
        public var account: Account?

        public init(executable: String, argv: [String], environment: [String: String], cwd: String?,
                    stdin: Data = Data(), timeout: TimeInterval, account: Account? = nil) {
            self.executable = executable
            self.argv = argv
            self.environment = environment
            self.cwd = cwd
            self.stdin = stdin
            self.timeout = timeout
            self.account = account
        }
    }

    private let lock = NSLock()
    private var groups: [String: pid_t] = [:]
    private var stopped: Set<String> = []
    private let grace: TimeInterval

    public init(grace: TimeInterval = 2) {
        self.grace = grace
    }

    public func stop(runId: String) {
        let pid: pid_t? = lock.withLock {
            stopped.insert(runId)
            return groups[runId]
        }
        if let pid { terminate(group: pid) }
    }

    private func terminate(group pid: pid_t) {
        killpg(pid, SIGTERM)
        let grace = self.grace
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { killpg(pid, SIGKILL) }
    }

    public func run(_ spec: Spec, runId: String, cap: Int = HostRunReply.maxOutput) -> HostRunReply {
        if lock.withLock({ stopped.contains(runId) }) { return HostRunReply(stopped: true) }
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
            for fd in inPipe + outPipe + errPipe where fd >= 0 { close(fd) }
            return .refused("couldn't make pipes")
        }
        let argv = spec.argv.map { strdup($0) } + [nil]
        let envp = spec.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let status: Int32
        if let account = spec.account {
            // Fork, drop, exec: no second program ever runs as root on the way down.
            let groups = Array(account.groups.prefix(Int(NGROUPS_MAX)))
            let result = groups.withUnsafeBufferPointer { list in
                aiagent_spawn_as(account.uid, account.gid, list.baseAddress, Int32(list.count), spec.cwd ?? "/",
                                 spec.executable, argv, envp, inPipe[0], outPipe[1], errPipe[1], getdtablesize())
            }
            if result > 0 { pid = result; status = 0 } else { status = -result }
        } else {
            status = posixSpawn(&pid, spec, argv: argv, envp: envp, stdin: inPipe[0], stdout: outPipe[1],
                                stderr: errPipe[1])
        }
        close(inPipe[0]); close(outPipe[1]); close(errPipe[1])
        guard status == 0 else {
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0])
            return .refused("couldn't start \(spec.argv.first ?? "the command"): \(String(cString: strerror(status)))")
        }
        lock.withLock { groups[runId] = pid }
        defer { lock.withLock { groups[runId] = nil } }
        if lock.withLock({ stopped.contains(runId) }) { terminate(group: pid) }

        let stdinData = spec.stdin
        let writer = Thread {
            var on: Int32 = 1
            _ = setsockopt(inPipe[1], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
            stdinData.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(inPipe[1], raw.baseAddress! + offset, raw.count - offset)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { break }
                    offset += n
                }
            }
            close(inPipe[1])
        }
        writer.start()
        let out = CappedReader(fd: outPipe[0], cap: cap)
        let err = CappedReader(fd: errPipe[0], cap: cap)
        out.start(); err.start()

        let exited = DispatchSemaphore(value: 0)
        var waitStatus: Int32 = 0
        let waiter = Thread {
            while waitpid(pid, &waitStatus, 0) < 0, errno == EINTR {}
            exited.signal()
        }
        waiter.start()
        var timedOut = false
        if exited.wait(timeout: .now() + spec.timeout) == .timedOut {
            timedOut = true
            terminate(group: pid)
            exited.wait()
        }
        killpg(pid, SIGKILL)  // anything it left behind in its group
        let stdout = out.finish(), stderr = err.finish()
        let wasStopped = lock.withLock { stopped.remove(runId) != nil }
        let signaled = (waitStatus & 0x7f) != 0 && (waitStatus & 0x7f) != 0x7f
        return HostRunReply(exitCode: signaled ? nil : (waitStatus >> 8) & 0xff,
                            signal: signaled ? waitStatus & 0x7f : nil,
                            stdout: stdout, stderr: stderr, timedOut: timedOut, stopped: wasStopped && !timedOut)
    }
}

/// `posix_spawn` in its own process group, signals reset, no inherited descriptors.
private func posixSpawn(_ pid: inout pid_t, _ spec: ProcessRunner.Spec, argv: [UnsafeMutablePointer<CChar>?],
                        envp: [UnsafeMutablePointer<CChar>?], stdin: Int32, stdout: Int32, stderr: Int32) -> Int32 {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, stdin, 0)
    posix_spawn_file_actions_adddup2(&actions, stdout, 1)
    posix_spawn_file_actions_adddup2(&actions, stderr, 2)
    if let cwd = spec.cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attributes, 0)
    var all = sigset_t()
    sigfillset(&all)
    posix_spawnattr_setsigdefault(&attributes, &all)
    var none = sigset_t()
    sigemptyset(&none)
    posix_spawnattr_setsigmask(&attributes, &none)
    return posix_spawn(&pid, spec.executable, &actions, &attributes, argv, envp)
}

/// Reads a pipe to its end on its own thread, keeping at most `cap` bytes.
final class CappedReader: @unchecked Sendable {
    private let fd: Int32
    private let cap: Int
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)

    init(fd: Int32, cap: Int) {
        self.fd = fd
        self.cap = cap
    }

    func start() {
        let thread = Thread { [self] in
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { break }
                if data.count < cap { data.append(contentsOf: buffer[0..<min(n, cap - data.count)]) }
            }
            close(fd)
            done.signal()
        }
        thread.start()
    }

    func finish() -> Data {
        done.wait()
        return data
    }
}
