#if os(macOS)
import Darwin
import Foundation

/// App-side, fail-closed gate for `run_shell` (Ruling 55b). The executor runs a
/// command only when this latch holds that EXACT command string.
///
/// The latch is filled ONLY by the overlay's real-click approval of a guard
/// card whose category is `shell` (the card's full command text): T12/T13 wire
/// `LiveOverlayModel`'s approval to `ShellApprovalLatch.shared.approve(_:scope:)`.
/// Nothing else, including anything the backend sends, may call `approve`.
/// - `.once`: consumed by the first run of that command.
/// - `.task`: kept until `clearAll()`, which T13 calls on session end, Stop and
///   the kill switch.
final class ShellApprovalLatch: @unchecked Sendable {
    static let shared = ShellApprovalLatch()

    enum Scope: String, Sendable { case once, task }

    private let lock = NSLock()
    private var once: [String: Int] = [:]
    private var task: Set<String> = []

    init() {}

    /// The owner clicked "Allow" on the SHELL guard card for `command`.
    func approve(_ command: String, scope: Scope) {
        lock.lock(); defer { lock.unlock() }
        switch scope {
        case .once: once[command, default: 0] += 1
        case .task: task.insert(command)
        }
    }

    /// True (and a `.once` approval used up) when `command` is approved.
    func consume(_ command: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if task.contains(command) { return true }
        guard let n = once[command], n > 0 else { return false }
        once[command] = n > 1 ? n - 1 : nil
        return true
    }

    func clearAll() {
        lock.lock(); defer { lock.unlock() }
        once.removeAll()
        task.removeAll()
    }
}

/// Runs one approved command line in its OWN process group, so a timeout, Stop
/// or task cancellation can kill the whole tree (`kill(-pgid, …)`): SIGTERM,
/// then SIGKILL after `graceSeconds`. Output is discarded (the protocol has no
/// field for it). Returns nil on exit status 0, else a sentence for the model.
enum ShellRunner {
    static func run(_ command: String, timeout: TimeInterval = 60, graceSeconds: TimeInterval = 2) async -> String? {
        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }
        posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attrs, 0)          // new group, id = child pid

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/zsh"), strdup("-c"), strdup(command), nil]
        defer { argv.forEach { free($0) } }
        let spawned = posix_spawn(&pid, "/bin/zsh", &actions, &attrs, argv, environ)
        guard spawned == 0 else { return "The command could not be started (error \(spawned))." }

        let child = pid
        let killer = GroupKiller(pgid: child, grace: graceSeconds)
        let timer = DispatchWorkItem { killer.kill(reason: .timeout) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        let status: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
                DispatchQueue.global().async {
                    var st: Int32 = 0
                    while waitpid(child, &st, 0) == -1 && errno == EINTR {}
                    cont.resume(returning: st)
                }
            }
        } onCancel: {
            killer.kill(reason: .cancelled)
        }
        timer.cancel()
        // The shell is gone; make sure nothing it started survives it.
        killer.kill(reason: killer.reason ?? .finished)

        switch killer.reason {
        case .timeout?: return "The command did not finish within \(Int(timeout)) seconds and was stopped."
        case .cancelled?: return "The command was stopped."
        default: break
        }
        let exited = (status & 0x7F) == 0
        let code = (status >> 8) & 0xFF
        if exited && code == 0 { return nil }
        return exited ? "The command exited with status \(code)." : "The command was terminated by a signal."
    }

    /// Sends SIGTERM to the whole group, then SIGKILL after the grace period.
    final class GroupKiller: @unchecked Sendable {
        enum Reason { case timeout, cancelled, finished }
        private let lock = NSLock()
        private let pgid: pid_t
        private let grace: TimeInterval
        private var sent = false
        private(set) var reason: Reason?

        init(pgid: pid_t, grace: TimeInterval) { self.pgid = pgid; self.grace = grace }

        func kill(reason: Reason) {
            lock.lock()
            if self.reason == nil, reason != .finished { self.reason = reason }
            let first = !sent
            sent = true
            lock.unlock()
            guard first else { return }
            _ = Darwin.kill(-pgid, SIGTERM)
            let pgid = self.pgid
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { _ = Darwin.kill(-pgid, SIGKILL) }
        }
    }
}
#endif
