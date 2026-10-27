import Darwin
import Foundation
import HelperSpawn

/// One command on the hidden Mac: `/bin/sh -c` in its own process group, as the guest user.
/// Output, the leader's exit, the timeout and the kill grace all go through one kqueue loop.
final class MacProcess: @unchecked Sendable {
    struct Ending: Equatable {
        let code: Int32?
        let signal: Int32?
        let timedOut: Bool
    }

    struct SpawnError: Error, CustomStringConvertible {
        let description: String
    }

    let pid: pid_t
    private var streams: [Int32: String]  // read end -> "o" | "e"
    private let lock = NSLock()
    private var reaped = false

    private init(pid: pid_t, out: Int32, err: Int32) {
        self.pid = pid
        streams = [out: "o", err: "e"]
    }

    /// Starts `command` in `cwd`. As root it drops to `account` (fork-and-drop, the helper's
    /// async-signal-safe child); otherwise it must already be that account.
    static func start(command: String, cwd: String, env: [String: String], account: MacAgentAccount,
                      dropToAccount: Bool) throws -> MacProcess {
        var out: [Int32] = [-1, -1]
        var err: [Int32] = [-1, -1]
        guard pipe(&out) == 0 else { throw SpawnError(description: "no pipe: \(errorText(errno))") }
        guard pipe(&err) == 0 else {
            close(out[0]); close(out[1])
            throw SpawnError(description: "no pipe: \(errorText(errno))")
        }
        for fd in out + err { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        let devNull = open("/dev/null", O_RDONLY | O_CLOEXEC)
        defer {
            close(out[1]); close(err[1])
            if devNull >= 0 { close(devNull) }
        }
        guard devNull >= 0 else {
            close(out[0]); close(err[0])
            throw SpawnError(description: "no /dev/null: \(errorText(errno))")
        }
        let argv = ["/bin/sh", "-c", command]
        let envp = env.map { "\($0.key)=\($0.value)" }.sorted()
        var pid: pid_t = 0
        let status: Int32 = withCStrings(argv) { argvPointer in
            withCStrings(envp) { envPointer in
                if dropToAccount {
                    let groups = Array(account.groups.prefix(Int(NGROUPS_MAX)))
                    let result = groups.withUnsafeBufferPointer { list in
                        aiagent_spawn_as(account.uid, account.gid, list.baseAddress, Int32(list.count), cwd,
                                         "/bin/sh", argvPointer, envPointer, devNull, out[1], err[1],
                                         getdtablesize())
                    }
                    if result > 0 { pid = result; return 0 }
                    return -result
                }
                return posixSpawn(&pid, cwd: cwd, argv: argvPointer, envp: envPointer,
                                  stdin: devNull, stdout: out[1], stderr: err[1])
            }
        }
        guard status == 0, pid > 0 else {
            close(out[0]); close(err[0])
            throw SpawnError(description: "couldn't start the command in \(cwd): \(errorText(status))")
        }
        return MacProcess(pid: pid, out: out[0], err: err[0])
    }

    private static func posixSpawn(_ pid: inout pid_t, cwd: String,
                                   argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                   envp: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
                                   stdin: Int32, stdout: Int32, stderr: Int32) -> Int32 {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = sigset_t()
        sigfillset(&everySignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        posix_spawn_file_actions_addchdir_np(&actions, cwd)
        return posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp)
    }

    /// INT, TERM or KILL to the whole process group (never once the leader is reaped: its
    /// group id could belong to someone else by then).
    func signal(_ sig: Int32) {
        lock.lock()
        defer { lock.unlock() }
        if !reaped { _ = killpg(pid, sig) }
    }

    /// Streams output until the command and everything it started are gone. After
    /// `timeout`, INT; after `killGrace` more, KILL. Once the leader exits, the rest of its
    /// group is killed and the pipes get `drain` seconds to empty.
    func wait(timeout: Double, killGrace: Double, drain: Double,
              onOutput: (_ stream: String, _ data: Data) -> Void) -> Ending {
        let queue = kqueue()
        defer { close(queue) }
        for fd in streams.keys {
            var change = event(ident: UInt(fd), filter: EVFILT_READ, flags: EV_ADD)
            _ = kevent(queue, &change, 1, nil, 0, nil)
        }
        var exitWatch = event(ident: UInt(pid), filter: EVFILT_PROC, flags: EV_ADD | EV_ONESHOT,
                              fflags: NOTE_EXIT)
        var status: Int32 = 0
        var exited = false
        var timedOut = false
        var drainDeadline = Double.infinity
        func reap() {
            // The leader is a zombie: its group id is still ours, so this reaches exactly
            // what it left behind.
            lock.lock()
            _ = killpg(pid, SIGKILL)
            reaped = true
            lock.unlock()
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            exited = true
            drainDeadline = now() + drain
        }
        if kevent(queue, &exitWatch, 1, nil, 0, nil) < 0 { reap() }  // ESRCH: already exited

        var interruptAt = now() + timeout
        var killAt = Double.infinity
        var events: [kevent] = Array(repeating: kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil),
                                     count: 8)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while !(exited && streams.isEmpty) {
            let moment = now()
            if exited {
                if moment >= drainDeadline { break }
            } else if moment >= killAt {
                signal(SIGKILL)
                killAt = .infinity  // KILL can't be refused: the exit comes
            } else if moment >= interruptAt {
                timedOut = true
                signal(SIGINT)
                interruptAt = .infinity
                killAt = moment + killGrace
            }
            let next = exited ? drainDeadline : min(interruptAt, killAt)
            var wait = timespec(seconds: next.isFinite ? max(0, next - moment) : 3600)
            let count = kevent(queue, nil, 0, &events, Int32(events.count), &wait)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            for item in events.prefix(Int(count)) {
                if item.filter == Int16(EVFILT_PROC) {
                    if !exited { reap() }
                    continue
                }
                let fd = Int32(item.ident)
                guard let stream = streams[fd] else { continue }
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    onOutput(stream, Data(buffer[0..<n]))
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    close(fd)
                    streams[fd] = nil
                }
            }
        }
        for fd in streams.keys { close(fd) }
        streams.removeAll()
        if !exited { reap() }  // the loop failed: still never leave a run behind
        let low = status & 0x7F
        if low == 0 { return Ending(code: (status >> 8) & 0xFF, signal: nil, timedOut: timedOut) }
        return Ending(code: nil, signal: low, timedOut: timedOut)
    }

    private func event(ident: UInt, filter: Int32, flags: Int32, fflags: UInt32 = 0) -> kevent {
        kevent(ident: ident, filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: 0, udata: nil)
    }

    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
}

private func errorText(_ code: Int32) -> String { String(cString: strerror(code)) }

private func withCStrings<R>(_ strings: [String],
                             _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
    defer { for pointer in pointers { free(pointer) } }
    return pointers.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
}

private extension timespec {
    init(seconds: Double) {
        let whole = floor(seconds)
        self.init(tv_sec: Int(whole), tv_nsec: Int((seconds - whole) * 1e9))
    }
}
