#if os(macOS)
import Darwin
import Foundation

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
        guard token.isGenuine else { return false }      // Ruling 94: a forged / bit-cast token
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
    // MARK: Ruling 99 — no inherited TCC grants (shared with ShellSession: DisclaimedSpawn)

    /// Shown on every shell approval (the panel, and the live SHELL guard card).
    static let permissionNote = ComputerUseApprovalRequest.shellPermissionNote

    static let disclaimUnavailableError = "shell commands are disabled: could not drop inherited permissions"

    typealias Disclaim = DisclaimedSpawn.Disclaim
    typealias GroupKiller = DisclaimedSpawn.GroupKiller

    /// `responsibility_spawnattrs_setdisclaim`, resolved at run time, or nil.
    static func disclaimFunction() -> UnsafeMutableRawPointer? { DisclaimedSpawn.disclaimFunction() }

    /// The real disclaim: -1 when the symbol is missing (fail closed).
    static let systemDisclaim: Disclaim = DisclaimedSpawn.systemDisclaim

    static func run(_ command: String, timeout: TimeInterval = 60, graceSeconds: TimeInterval = 2,
                    isHalted: @Sendable () -> Bool = { false },
                    disclaim: Disclaim = systemDisclaim) async -> String? {
        guard ShellApprovalLatch.isAcceptableCommand(command) else {
            return "The command contains control characters; nothing was run."
        }
        if Task.isCancelled || isHalted() { return "The command was stopped before it started." }

        let spawned = DisclaimedSpawn.spawn(path: "/bin/zsh", arguments: ["/bin/zsh", "-c", command],
                                            environment: nil, stdio: .devNull, disclaim: disclaim,
                                            shouldAbort: { Task.isCancelled || isHalted() })
        let child: pid_t
        switch spawned {
        case .success(let pid): child = pid
        case .failure(.prepare): return "The command could not be prepared; nothing was run."
        case .failure(.disclaim): return disclaimUnavailableError
        case .failure(.aborted): return "The command was stopped before it started."
        case .failure(.spawn(let error)): return "The command could not be started (error \(error))."
        }

        let killer = GroupKiller(pgid: child, grace: graceSeconds)
        let timer = DispatchWorkItem { killer.terminate(reason: .timeout) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        // Observe the exit WITHOUT reaping (the pid, and so the group id, stay
        // reserved while the leader is a zombie).
        let info: siginfo_t = await withTaskCancellationHandler {
            await DisclaimedSpawn.waitForExitWithoutReaping(child)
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
}
#endif
