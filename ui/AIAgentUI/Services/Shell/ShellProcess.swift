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
/// The bootstrap reads ONE line at a time from the terminal and evals it.
/// The line is read inside a command substitution, so it never sits in a shell
/// variable a command could print (it carries the run's end-marker nonce).
/// Each line the session writes is `. '<control file>'; printf '<marker>' $?`:
/// the command text itself never goes through the terminal, so a command that
/// reads stdin can't swallow the end frame, a trailing `#` comment can't
/// disable it, and long commands don't hit the terminal's line limit.
///
/// Output is read from the PTY master on a private serial queue and handed to
/// the attached `RunCollector`. A process source reports the shell's exit.
final class ShellProcess: @unchecked Sendable {
    static let bootstrap = #"while :; do eval "$(IFS= read -r l || l='exit 0'; printf '%s' "$l")"; done"#

    let pid: pid_t
    let ttyPath: String
    let queue: DispatchQueue

    private let lock = NSLock()
    private var masterFd: Int32
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var exitedFlag = false
    private var termination: Task<Int32?, Never>?
    private var collector: RunCollector?          // touched on `queue` only

    private init(pid: pid_t, master: Int32, ttyPath: String) {
        self.pid = pid
        self.masterFd = master
        self.ttyPath = ttyPath
        self.queue = DispatchQueue(label: "aiagent.shell.pty.\(pid)")
    }

    var isExited: Bool { lock.withLock { exitedFlag } }

    // MARK: Launch

    /// The persistent sandboxed shell: `sandbox-exec -p <profile> /bin/bash … -c <bootstrap>`.
    static func launch(environment: [String: String], workingDirectory: String?,
                       disclaim: @escaping DisclaimedSpawn.Disclaim,
                       profile: (String) -> String) -> Result<ShellProcess, ShellLaunchError> {
        guard let (master, slave, tty) = openTerminal() else { return .failure(.pty) }
        let arguments = ["/usr/bin/sandbox-exec", "-p", profile(tty),
                         "/bin/bash", "--noprofile", "--norc", "-c", bootstrap]
        return finishLaunch(path: "/usr/bin/sandbox-exec", arguments: arguments, environment: environment,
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
        let master = posix_openpt(O_RDWR | O_NOCTTY)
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
        // No echo (the frame line never shows up in the output), no output
        // post-processing (bytes arrive as written, "\n" not "\r\n"), no
        // flow control or CR translation on input.
        t.c_lflag &= ~tcflag_t(ECHO | ECHOE | ECHOK | ECHONL | ECHOCTL | ECHOKE)
        t.c_oflag &= ~tcflag_t(OPOST)
        t.c_iflag &= ~tcflag_t(IXON | IXOFF | ICRNL | INLCR)
        guard tcsetattr(slave, TCSANOW, &t) == 0 else { close(master); close(slave); return nil }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        return (master, slave, tty)
    }

    private static func finishLaunch(path: String, arguments: [String], environment: [String: String],
                                     workingDirectory: String?, master: Int32, slave: Int32, tty: String,
                                     disclaim: @escaping DisclaimedSpawn.Disclaim)
        -> Result<ShellProcess, ShellLaunchError> {
        defer { close(slave) }          // after the spawn: the child holds its own copy by then
        let env = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let spawned = DisclaimedSpawn.spawn(path: path, arguments: arguments, environment: env,
                                            stdio: .terminal(path: tty), workingDirectory: workingDirectory,
                                            disclaim: disclaim)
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
                collector?.ingest(buffer[0..<n])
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
        readSource?.cancel()                              // a closed terminal is always readable: stop polling
        collector?.finish(.eof)
    }

    // MARK: Runs

    /// Attaches `collector` (on the queue, so it sees only bytes read after
    /// this call). A collector attached to an exited shell ends at once.
    func attach(_ collector: RunCollector) {
        queue.async {
            self.collector = collector
            if self.isExited { collector.finish(.eof) }
        }
    }

    func detach(_ collector: RunCollector) {
        queue.async { if self.collector === collector { self.collector = nil } }
    }

    /// Writes one frame line to the terminal. False when it can't be written.
    func send(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return lock.withLock {
            var offset = 0
            var spins = 0
            while offset < bytes.count {
                guard masterFd >= 0 else { return false }
                let n = bytes[offset...].withUnsafeBytes { Darwin.write(masterFd, $0.baseAddress, $0.count) }
                if n > 0 { offset += n; continue }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && errno == EAGAIN && spins < 200 { spins += 1; usleep(5_000); continue }
                return false
            }
            return true
        }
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
                let strays = ProcessTree.descendants(of: pid) { keepGroups.contains($0.pgid) }
                    .filter { $0.pgid != pid }
                let killer = DisclaimedSpawn.GroupKiller(pgid: pid, grace: grace) { sig in
                    strays.forEach { ProcessTree.signal($0, sig) }
                }
                killer.terminate(reason: .cancelled)
                _ = await DisclaimedSpawn.waitForExitWithoutReaping(pid)
                // SIGKILL whatever is still alive when the grace period ends;
                // stop waiting early once the group and the strays are gone.
                await killer.finish(pollingUntil: {
                    !ProcessTree.groupHasLiveMembers(pid) && !strays.contains(where: ProcessTree.isAlive)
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
}

/// Collects one run's output from the PTY, confined to the shell's queue.
/// - finds the end frame `\n__AIA_END_<nonce>_<code>[_<pid>]__\n` (the nonce is
///   per run and never visible to the command), which is never forwarded;
/// - forwards at most `cap` bytes to `forward` as redacted text, whole lines
///   at a time (so a secret is never split across two chunks), and counts the
///   rest in `truncated`;
/// - optionally detects an interactive prompt left waiting on the last line;
/// - optionally captures the raw bytes (internal commands).
final class RunCollector: @unchecked Sendable {
    enum End: Equatable {
        case marker(code: Int32, extra: Int32?)
        case eof
        case timeout
        case stopped
        case prompt
    }

    static let promptQuietSeconds: TimeInterval = 0.3
    static let captureLimit = 8 * 1_048_576
    private static let lineHoldLimit = 4096
    /// Kept back when a chunk is force-flushed without a newline, or trimmed
    /// before the output cap, so a secret straddling the boundary is never
    /// split across what the viewer sees (Ruling 30). Larger than any single
    /// token pattern; private-key bodies are handled as whole-line blocks.
    static let secretOverlap = 256
    private static let displayTailLimit = 65_536
    private static let promptPattern = try! NSRegularExpression(
        pattern: #"(?i)password[^\n]*:\s*$|\[y/n\]|\(yes/no(/\[fingerprint\])?\)\?\s*$"#)

    private let prefix: [UInt8]
    private let cap: Int
    private let forward: (@Sendable (String) -> Void)?
    private let capture: Bool
    private let detectPrompts: Bool
    private let queue: DispatchQueue
    private let redactor: ShellRedactor.Stream
    private var completion: ((End) -> Void)?

    private var pending: [UInt8] = []
    private var lineBuffer: [UInt8] = []
    private var lastLine: [UInt8] = []
    private var generation = 0
    private(set) var forwarded = 0
    private(set) var truncated = 0
    private(set) var captured: [UInt8] = []
    private(set) var displayTail = ""

    init(nonce: String, cap: Int, forward: (@Sendable (String) -> Void)?, capture: Bool, detectPrompts: Bool,
         queue: DispatchQueue, redactor: ShellRedactor = .shared, completion: @escaping (End) -> Void) {
        self.prefix = Array("\n__AIA_END_\(nonce)_".utf8)
        self.cap = cap
        self.forward = forward
        self.capture = capture
        self.detectPrompts = detectPrompts
        self.queue = queue
        self.redactor = ShellRedactor.Stream(redactor)
        self.completion = completion
    }

    static func frame(nonce: String) -> String { "__AIA_END_\(nonce)_" }

    func ingest(_ bytes: ArraySlice<UInt8>) {
        guard completion != nil else { return }
        generation += 1
        pending.append(contentsOf: bytes)
        scan()
        if completion != nil && detectPrompts { schedulePromptCheck() }
    }

    func finish(_ end: End) {
        guard let completion else { return }
        self.completion = nil
        if case .marker = end {} else {
            consume(pending[...])
            pending.removeAll()
        }
        flushLines(all: true)
        completion(end)
    }

    // MARK: Frame scanning

    private enum MarkerParse { case complete(Int32, Int32?), incomplete, invalid }

    private func scan() {
        while completion != nil {
            if let start = indexOfPrefix() {
                consume(pending[..<start])
                pending.removeFirst(start)
                switch parseMarker() {
                case .complete(let code, let extra):
                    pending.removeAll()                    // nothing after the frame belongs to this run
                    finish(.marker(code: code, extra: extra))
                    return
                case .incomplete:
                    return
                case .invalid:
                    consume(pending[..<1])
                    pending.removeFirst(1)
                }
            } else {
                let keep = partialPrefixLength()
                consume(pending[..<(pending.count - keep)])
                pending.removeFirst(pending.count - keep)
                return
            }
        }
    }

    private func indexOfPrefix() -> Int? {
        guard pending.count >= prefix.count else { return nil }
        var i = 0
        let last = pending.count - prefix.count
        while i <= last {
            guard let nl = pending[i...last].firstIndex(of: 0x0A) else { return nil }
            if pending[nl..<(nl + prefix.count)].elementsEqual(prefix) { return nl }
            i = nl + 1
        }
        return nil
    }

    /// The longest tail of `pending` that could still grow into the prefix.
    private func partialPrefixLength() -> Int {
        let maxLen = min(prefix.count - 1, pending.count)
        var len = maxLen
        while len > 0 {
            if pending[(pending.count - len)...].elementsEqual(prefix[..<len]) { return len }
            len -= 1
        }
        return 0
    }

    /// `pending` starts with the prefix; reads `-?digits(_digits)?__\n`.
    private func parseMarker() -> MarkerParse {
        var i = prefix.count
        func number() -> (Int32?, Bool) {          // (value, ranOut)
            var negative = false
            if i < pending.count, pending[i] == UInt8(ascii: "-") { negative = true; i += 1 }
            var value: Int64 = 0
            var digits = 0
            while i < pending.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(pending[i]) {
                value = value * 10 + Int64(pending[i] - UInt8(ascii: "0"))
                digits += 1; i += 1
                if digits > 10 { return (nil, false) }
            }
            if i >= pending.count { return (nil, true) }
            guard digits > 0, value <= Int64(Int32.max) else { return (nil, false) }
            return (Int32(negative ? -value : value), false)
        }
        let (code, ranOut) = number()
        if ranOut { return .incomplete }
        guard let code else { return .invalid }
        var extra: Int32?
        if pending[i] == UInt8(ascii: "_"), i + 1 < pending.count, pending[i + 1] != UInt8(ascii: "_") {
            i += 1
            let (value, out) = number()
            if out { return .incomplete }
            guard let value else { return .invalid }
            extra = value
        }
        let tail: [UInt8] = Array("__\n".utf8)
        for expected in tail {
            if i >= pending.count { return .incomplete }
            guard pending[i] == expected else { return .invalid }
            i += 1
        }
        return .complete(code, extra)
    }

    // MARK: Output

    private func consume(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        if detectPrompts {
            if let cut = bytes.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                lastLine = Array(bytes[(cut + 1)...].suffix(1024))
            } else {
                lastLine.append(contentsOf: bytes)
                if lastLine.count > 1024 { lastLine.removeFirst(lastLine.count - 1024) }
            }
        }
        if capture, captured.count < Self.captureLimit {
            captured.append(contentsOf: bytes.prefix(Self.captureLimit - captured.count))
        }
        guard forward != nil else { return }
        var take = max(0, min(cap - forwarded, bytes.count))
        // At the cap, trim back to a whitespace boundary (within the overlap)
        // so a secret straddling the cap isn't shown half-masked.
        if take > 0, take < bytes.count {
            let slice = Array(bytes.prefix(take))
            var cut = take
            let floor = max(0, take - Self.secretOverlap)
            while cut > floor, !(slice[cut - 1] == 0x20 || slice[cut - 1] == 0x09
                                 || slice[cut - 1] == 0x0A || slice[cut - 1] == 0x0D) { cut -= 1 }
            if cut > floor { take = cut }
        }
        if take > 0 {
            lineBuffer.append(contentsOf: bytes.prefix(take))
            forwarded += take
            flushLines(all: false)
        }
        truncated += bytes.count - take
    }

    private func flushLines(all: Bool) {
        guard forward != nil, !lineBuffer.isEmpty else { return }
        var end = lineBuffer.count
        if !all {
            if let cut = lineBuffer.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                end = cut + 1
            } else if lineBuffer.count >= Self.lineHoldLimit {
                // No newline in a very long run: flush most of it but keep a
                // tail overlap (cut at whitespace), redacted with the next chunk.
                guard lineBuffer.count > Self.secretOverlap else { return }
                var cut = lineBuffer.count - Self.secretOverlap
                while cut > 0, !(lineBuffer[cut - 1] == 0x20 || lineBuffer[cut - 1] == 0x09) { cut -= 1 }
                end = cut > 0 ? cut : lineBuffer.count - Self.secretOverlap
            } else {
                return
            }
        }
        let text = String(decoding: lineBuffer[..<end], as: UTF8.self)
        lineBuffer.removeFirst(end)
        let shown = redactor.redact(text)
        displayTail += shown
        if displayTail.utf8.count > Self.displayTailLimit {
            displayTail = String(displayTail.suffix(Self.displayTailLimit / 2))
        }
        forward?(shown)
    }

    // MARK: Prompts

    private func schedulePromptCheck() {
        guard isPrompt() else { return }
        let seen = generation
        queue.asyncAfter(deadline: .now() + Self.promptQuietSeconds) { [weak self] in
            guard let self, self.completion != nil, self.generation == seen, self.isPrompt() else { return }
            self.finish(.prompt)
        }
    }

    /// The unterminated last line looks like a password or confirmation prompt.
    private func isPrompt() -> Bool {
        guard !lastLine.isEmpty else { return false }
        let text = String(decoding: lastLine, as: UTF8.self)
        return Self.promptPattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
#endif
