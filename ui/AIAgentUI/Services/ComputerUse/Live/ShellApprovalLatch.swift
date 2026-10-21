#if os(macOS)
import Darwin
import Foundation
import Security

/// Proof that an approval comes from the owner's real click on a SHELL guard
/// card. ONLY `Views/ComputerUse/Live/LiveOverlayModel.swift` may construct it
/// (tests too); `shellLatchApproveOnlyCalledFromOverlay` scans the app sources
/// and fails on any other caller. The deliberately awkward initializer name is
/// the marker that scan looks for.
///
/// Ruling 94: the token carries this launch's random nonce, which the latch
/// checks, so a bit-cast or zeroed value is not a token. (13b-2 moves the type
/// into LiveOverlayModel.swift with a `fileprivate init`, so the compiler
/// enforces who constructs it; the source scan stays as a backstop.)
struct OverlayApprovalToken: Sendable {
    fileprivate let nonce: UInt64
    /// A private stored property of a type only this file can name: no
    /// initializer can be added in an extension elsewhere (Z4).
    private let witness: Witness
    init(onlyTheLiveOverlayModelMayCreateThis _: Void) {
        nonce = launchNonce
        witness = Witness()
    }
}

fileprivate struct Witness: Sendable {}

/// Polish: the nonce never shows up in logs, `print`, `dump` or a debugger's
/// reflection (an approval token is a capability).
extension OverlayApprovalToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "OverlayApprovalToken(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Minted once per launch from the system CSPRNG; never 0.
fileprivate let launchNonce: UInt64 = {
    var n: UInt64 = 0
    while n == 0 {
        let status = withUnsafeMutableBytes(of: &n) { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        if status != errSecSuccess { n = UInt64.random(in: 1...UInt64.max) }    // also a CSPRNG on Darwin
    }
    return n
}()

/// App-side, fail-closed gate for `run_shell` (Rulings 55b, 68, X2). The
/// executor runs a command only when this latch holds that EXACT command,
/// compared as UTF-8 bytes (never Swift `String` equality, which treats
/// canonically equivalent strings as equal).
///
/// - `.once`: consumed by the first run of that command.
/// - `.task`: kept until `clearAll()` (session end, Stop, kill switch).
/// Commands containing NUL, other C0 controls (except tab and newline) or DEL
/// are never approved and never consumed.
final class ShellApprovalLatch: @unchecked Sendable {
    static let shared = ShellApprovalLatch()

    enum Scope: String, Sendable { case once, task }

    private let lock = NSLock()
    private var once: [[UInt8]: Int] = [:]
    private var task: Set<[UInt8]> = []

    init() {}

    /// Rulings 68 + 77, checked per Unicode scalar: no NUL, no C0 control other
    /// than `\t` / `\n`, no DEL, no C1 control (U+0080–009F), no line or
    /// paragraph separator (U+2028/2029), no format character (general category
    /// Cf: bidi controls, zero-width characters, U+FEFF, U+00AD, tag
    /// characters, …), no combining grapheme joiner (U+034F) and no variation
    /// selector (U+FE00–FE0F, U+E0100–E01EF), and (Ruling 78) no
    /// default-ignorable code point, no unassigned / private-use / surrogate
    /// scalar and no U+180B–180F. These either change what the shell runs or
    /// hide what the owner approved. Letters of any script stay allowed.
    static func isAcceptableCommand(_ command: String) -> Bool {
        !command.unicodeScalars.contains { scalar in
            let v = scalar.value
            if v < 0x20 { return v != 0x09 && v != 0x0A }
            if v == 0x7F || (0x80...0x9F).contains(v) { return true }
            if v == 0x2028 || v == 0x2029 || v == 0x034F { return true }
            if (0xFE00...0xFE0F).contains(v) || (0xE0100...0xE01EF).contains(v) { return true }
            if (0x180B...0x180F).contains(v) { return true }                // Ruling 78: Mongolian FVS / MVS
            let props = scalar.properties
            if props.isDefaultIgnorableCodePoint { return true }
            switch props.generalCategory {
            case .format, .unassigned, .privateUse, .surrogate: return true
            default: return false
            }
        }
    }

    /// The owner clicked "Allow" on the SHELL guard card for `command`.
    /// False (nothing recorded) for an unacceptable command.
    @discardableResult
    func approve(_ command: String, scope: Scope, token: OverlayApprovalToken) -> Bool {
        guard token.nonce == launchNonce else { return false }      // Ruling 94: a forged token
        guard Self.isAcceptableCommand(command) else { return false }
        let key = Array(command.utf8)
        lock.lock(); defer { lock.unlock() }
        switch scope {
        case .once: once[key, default: 0] += 1
        case .task: task.insert(key)
        }
        return true
    }

    /// True (and a `.once` approval used up) when exactly these bytes are approved.
    func consume(_ command: String) -> Bool {
        guard Self.isAcceptableCommand(command) else { return false }
        let key = Array(command.utf8)
        lock.lock(); defer { lock.unlock() }
        if task.contains(key) { return true }
        guard let n = once[key], n > 0 else { return false }
        once[key] = n > 1 ? n - 1 : nil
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
/// then SIGKILL after `graceSeconds`. The child gets only /dev/null on fds 0–2
/// (`POSIX_SPAWN_CLOEXEC_DEFAULT`: no app descriptor is inherited), default
/// signal dispositions and an empty signal mask. The leader's exit is observed
/// with `waitid(…WNOWAIT)` and it is reaped only after the group was killed, so
/// a group signal can never hit a reused pid. Output is discarded. Returns nil
/// on exit status 0, else a sentence for the model.
///
/// Known limit (docs at T14): children that call setsid, double-fork, or are
/// started through `open` / `launchctl` leave the group and are not killed.
enum ShellRunner {
    // MARK: Ruling 99 — no inherited TCC grants

    /// Shown on every shell approval (the panel, and the live SHELL guard card).
    static let permissionNote = ComputerUseApprovalRequest.shellPermissionNote

    static let disclaimUnavailableError = "shell commands are disabled: could not drop inherited permissions"

    /// Marks the spawn attributes so the child is its OWN TCC-responsible
    /// process: it does not inherit this app's Accessibility, Screen Recording
    /// or Input Monitoring grants. Returns 0 on success.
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

    static func run(_ command: String, timeout: TimeInterval = 60, graceSeconds: TimeInterval = 2,
                    isHalted: @Sendable () -> Bool = { false },
                    disclaim: Disclaim = systemDisclaim) async -> String? {
        guard ShellApprovalLatch.isAcceptableCommand(command) else {
            return "The command contains control characters; nothing was run."
        }
        if Task.isCancelled || isHalted() { return "The command was stopped before it started." }

        var attrs: posix_spawnattr_t?
        guard posix_spawnattr_init(&attrs) == 0 else { return "The command could not be prepared; nothing was run." }
        defer { posix_spawnattr_destroy(&attrs) }
        var all = sigset_t()
        sigfillset(&all)
        sigdelset(&all, SIGKILL)
        sigdelset(&all, SIGSTOP)
        var none = sigset_t()
        sigemptyset(&none)
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            return "The command could not be prepared; nothing was run."
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let prepared = [
            posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                  | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)),
            posix_spawnattr_setpgroup(&attrs, 0),          // new group, id = child pid
            posix_spawnattr_setsigdefault(&attrs, &all),
            posix_spawnattr_setsigmask(&attrs, &none),
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0),
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0),
        ]
        guard prepared.allSatisfy({ $0 == 0 }) else {
            return "The command could not be prepared; nothing was run."
        }
        // Ruling 99: never spawn with this app's TCC grants; no fallback.
        guard disclaim(&attrs) == 0 else { return disclaimUnavailableError }

        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/zsh"), strdup("-c"), strdup(command), nil]
        defer { argv.forEach { free($0) } }
        if Task.isCancelled || isHalted() { return "The command was stopped before it started." }
        let spawned = posix_spawn(&pid, "/bin/zsh", &actions, &attrs, argv, environ)
        guard spawned == 0 else { return "The command could not be started (error \(spawned))." }

        let child = pid
        let killer = GroupKiller(pgid: child, grace: graceSeconds)
        let timer = DispatchWorkItem { killer.terminate(reason: .timeout) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        // Observe the exit WITHOUT reaping (the pid, and so the group id, stay
        // reserved while the leader is a zombie).
        let info: siginfo_t = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<siginfo_t, Never>) in
                DispatchQueue.global().async {
                    var si = siginfo_t()
                    while waitid(P_PID, id_t(child), &si, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
                    cont.resume(returning: si)
                }
            }
        } onCancel: {
            killer.terminate(reason: .cancelled)
        }
        timer.cancel()
        // Kill whatever the command left behind in its group, then reap. The
        // delayed SIGKILL is disarmed BEFORE the reap, so it can never hit a
        // reused pid group.
        await killer.finish()
        killer.markReaped()
        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1 && errno == EINTR {}

        switch killer.reason {
        case .timeout?: return "The command did not finish within \(Int(timeout)) seconds and was stopped."
        case .cancelled?: return "The command was stopped."
        default: break
        }
        if info.si_code == CLD_EXITED && info.si_status == 0 { return nil }
        return info.si_code == CLD_EXITED
            ? "The command exited with status \(info.si_status)."
            : "The command was terminated by a signal."
    }

    /// SIGTERM to the whole group on timeout/cancel. `finish()` runs after the
    /// leader exited and before it is reaped: it waits out the rest of the
    /// grace period (if a SIGTERM was sent) and sends the final SIGKILL, so no
    /// signal is ever sent after the reap.
    final class GroupKiller: @unchecked Sendable {
        enum Reason { case timeout, cancelled }
        private let lock = NSLock()
        private let pgid: pid_t
        private let grace: TimeInterval
        private var termSentAt: Date?
        private var storedReason: Reason?
        private var reaped = false

        init(pgid: pid_t, grace: TimeInterval) { self.pgid = pgid; self.grace = grace }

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
            }
            lock.unlock()
            guard first else { return }
            // Z1: a group that ignores SIGTERM still dies after the grace period
            // (its leader may never exit on its own, so `finish` would never run).
            let (pgid, grace) = (self.pgid, self.grace)
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if !self.reaped { _ = Darwin.kill(-pgid, SIGKILL) }
                self.lock.unlock()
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
            _ = Darwin.kill(-pgid, SIGKILL)
        }
    }
}
#endif
