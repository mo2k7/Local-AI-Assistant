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
/// The command is passed as the bash `-c` argument (never through the terminal),
/// and ends by printing a hidden end-marker carrying its exit code (and, for a
/// background run, the job's pid). The process exits when the command is done.
///
/// Output is read from the PTY master on a private serial queue and handed to
/// the attached `RunCollector`. A process source reports the shell's exit.
final class ShellProcess: @unchecked Sendable {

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

    /// One sandboxed command: `sandbox-exec -p <profile> /bin/bash … -c <script>`
    /// (Ruling 56: a FRESH process per command, so functions / aliases / shell
    /// options never persist; the app carries cwd + filtered env between runs).
    static func launch(script: String, environment: [String: String], workingDirectory: String?,
                       childFd3: Int32? = nil, disclaim: @escaping DisclaimedSpawn.Disclaim,
                       profile: (String) -> String) -> Result<ShellProcess, ShellLaunchError> {
        guard let (master, slave, tty) = openTerminal() else { return .failure(.pty) }
        let arguments = ["/usr/bin/sandbox-exec", "-p", profile(tty),
                         "/bin/bash", "--noprofile", "--norc", "-c", script]
        return finishLaunch(path: "/usr/bin/sandbox-exec", arguments: arguments, environment: environment,
                            workingDirectory: workingDirectory, master: master, slave: slave, tty: tty,
                            childFd3: childFd3, disclaim: disclaim)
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
        // No echo (the frame line never shows up in the output), no output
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
                                     childFd3: Int32? = nil, disclaim: @escaping DisclaimedSpawn.Disclaim)
        -> Result<ShellProcess, ShellLaunchError> {
        defer { close(slave) }          // after the spawn: the child holds its own copy by then
        let env = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let spawned = DisclaimedSpawn.spawn(path: path, arguments: arguments, environment: env,
                                            stdio: .terminal(path: tty), workingDirectory: workingDirectory,
                                            childFd3: childFd3, disclaim: disclaim)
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
        // A closed terminal is always readable: stop polling. The run does NOT
        // end here — end of command is the process exiting (Ruling 62a), so a
        // command that closes its stdio (`exec >/dev/null`) and keeps working is
        // not cut short. The exit source finishes the collector.
        readSource?.cancel()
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
}

/// Collects one run's output from the PTY, confined to the shell's queue.
/// Ruling 62a removed the in-band end marker: a command no longer prints
/// anything the app parses, so a command can't forge the end of the run or a
/// job pid. The run ends when the bash process exits (`.exited`), on a
/// timeout/Stop, or on a detected prompt — all driven by `ShellProcess`.
/// - forwards at most `cap` bytes to `forward` as redacted text, holding back a
///   `holdBytes` overlap so a secret is never split across a flush boundary
///   (I3), and counts the rest in `truncated`;
/// - time-based flush (F6 / Ruling 62e): held text that can't be an open secret
///   prefix is emitted within `idleFlushSeconds`, so dev-server / progress
///   output is visible promptly; an open secret prefix (a token still arriving,
///   or a `key:`/`KEY=` awaiting its value) is held until it completes or
///   `maxOpenHoldSeconds`, then emitted redacted best-effort;
/// - optionally detects an interactive prompt left waiting on the last line;
/// - optionally captures the raw bytes (internal commands).
final class RunCollector: @unchecked Sendable {
    enum End: Equatable {
        case exited                 // the bash process exited (the normal end)
        case timeout
        case stopped
        case prompt
        /// Back-compat spelling for the process-exit end used by call sites /
        /// tests written before Ruling 62a renamed it.
        static var eof: End { .exited }
    }

    static let promptQuietSeconds: TimeInterval = 0.3
    static let captureLimit = 8 * 1_048_576
    /// Bytes kept back on every non-final flush (I3): large enough to cover a
    /// realistic long token (an 8 KB JWT), so a secret spanning two reads is
    /// redacted whole and never split across what the viewer sees.
    static let holdBytes = 8192
    /// Upper bound on the held tail: a secret-character run or a straddling
    /// match longer than this is pathological (not a real token, which fits in
    /// `holdBytes`) and is emitted rather than pinning the buffer. Keeping it
    /// close to `holdBytes` also bounds the per-read work (I3 #4).
    static let maxHoldBytes = 16_384
    /// Only this many bytes on each side of the cut are scanned for a straddling
    /// secret match, so per-read work is O(new + overlap) even under tiny reads;
    /// a longer run is caught by the secret-character-run hold instead.
    static let straddleWindow = 2048
    /// A partial flush does real work only once at least this much is waiting
    /// beyond the held overlap, so many tiny reads batch into one scan (I3 #4).
    static let flushBatchBytes = 4096
    /// F6: held output that is NOT an open secret prefix is shown this soon after
    /// it arrives, even if nothing more comes (dev servers, `tail -f`, progress).
    static let idleFlushSeconds: TimeInterval = 0.12
    /// F6: the longest an open secret prefix is held before being emitted
    /// redacted best-effort (so a stuck partial token can't blank output).
    static let maxOpenHoldSeconds: TimeInterval = 1.0
    private static let displayTailLimit = 65_536
    private static let promptPattern = try! NSRegularExpression(
        pattern: #"(?i)password[^\n]*:\s*$|\[y/n\]|\(yes/no(/\[fingerprint\])?\)\?\s*$"#)
    private let cap: Int
    private let forward: (@Sendable (String) -> Void)?
    private let capture: Bool
    private let detectPrompts: Bool
    private let queue: DispatchQueue
    private let redactor: ShellRedactor
    private var completion: ((End) -> Void)?

    // I3 display pipeline: only NEW bytes are decoded/ANSI-stripped per read; the
    // already-stripped text waits in `heldText`, so per-read work is O(new).
    private var heldText = ""                      // ANSI-stripped, not yet emitted
    private var heldSince: Date?                   // when the current held tail first formed (F6)
    private var pendingUTF8: [UInt8] = []          // an incomplete trailing multi-byte char
    private var ansiCarry = ""                     // an incomplete trailing escape sequence
    private var lastLine: [UInt8] = []
    private var generation = 0
    private var capReached = false
    private var inKeyBlock = false                 // inside a private-key block (I3 #4 / F7)
    private var bytesSinceFlush = 0                 // batches tiny reads (O(1) defer check)
    private(set) var forwarded = 0                 // raw display bytes accepted (<= cap)
    private(set) var truncated = 0
    private(set) var captured: [UInt8] = []
    private(set) var displayTail = ""

    init(cap: Int, forward: (@Sendable (String) -> Void)?, capture: Bool = false, detectPrompts: Bool,
         queue: DispatchQueue, redactor: ShellRedactor = .shared, completion: @escaping (End) -> Void) {
        self.cap = cap
        self.forward = forward
        self.capture = capture
        self.detectPrompts = detectPrompts
        self.queue = queue
        self.redactor = redactor
        self.completion = completion
    }

    func ingest(_ bytes: ArraySlice<UInt8>) {
        guard completion != nil else { return }
        generation += 1
        consume(bytes)
        if completion != nil {
            if detectPrompts { schedulePromptCheck() }
            scheduleIdleFlush()
        }
    }

    func finish(_ end: End) {
        guard let completion else { return }
        self.completion = nil
        flush(.end)
        completion(end)
    }

    // MARK: Output (I3: streaming redaction)

    /// Characters a secret can be made of; an unbroken run of them that reaches
    /// the flush boundary is held whole, so a multi-part token (a long JWT) is
    /// never emitted half-formed before the rest arrives.
    private static func secretByte(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
            || b == 0x2E || b == 0x5F || b == 0x2D || b == 0x2B || b == 0x2F || b == 0x3D || b == 0x7E
    }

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
        if capReached { truncated += bytes.count; return }      // nothing more is ever shown after the cap
        let accept = max(0, min(cap - forwarded, bytes.count))
        if accept > 0 {
            forwarded += accept
            // Decode only the NEW bytes (plus any carried incomplete char), then
            // ANSI-strip (carrying a trailing incomplete escape); append to the
            // already-processed held text. Nothing already held is re-scanned.
            pendingUTF8.append(contentsOf: bytes.prefix(accept))
            let validLen = Self.validUTF8PrefixLength(pendingUTF8)
            let newText = String(decoding: pendingUTF8[0..<validLen], as: UTF8.self)
            pendingUTF8.removeFirst(validLen)
            appendStripped(newText)
            bytesSinceFlush += accept
        }
        truncated += bytes.count - accept
        if accept < bytes.count { capReached = true }           // this read crossed the cap
        if heldSince == nil, !heldText.isEmpty { heldSince = Date() }
        flush(capReached ? .cap : .partial)
    }

    /// ANSI-strips `newText` (prepending any carried partial escape) and appends
    /// the result to `heldText`, carrying a still-incomplete trailing escape.
    private func appendStripped(_ newText: String) {
        let stripped = redactor.stripAnsi(ansiCarry + newText)
        if let esc = stripped.lastIndex(of: "\u{1b}"), stripped.distance(from: esc, to: stripped.endIndex) < 4096 {
            heldText += stripped[..<esc]
            ansiCarry = String(stripped[esc...])
        } else {
            heldText += stripped
            ansiCarry = ""
        }
    }

    private enum FlushReason { case partial, idle, cap, end }

    /// F6: a timer-driven flush of held output that nothing is completing. Runs
    /// `idleFlushSeconds` after the latest read, so a complete line or an
    /// unterminated non-secret tail (progress bars, prompts) is shown promptly
    /// even when no more bytes come.
    private func scheduleIdleFlush() {
        scheduleIdleFlush(after: Self.idleFlushSeconds, seen: generation)
    }

    /// (Re)arms an idle flush. When an idle flush leaves an OPEN secret tail
    /// held, it arms another so the `maxOpenHoldSeconds` best-effort emit still
    /// fires even if no more output arrives.
    private func scheduleIdleFlush(after: TimeInterval, seen: Int) {
        queue.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, self.completion != nil, self.generation == seen else { return }
            let before = self.heldText
            self.flush(.idle)
            if self.completion != nil, !self.heldText.isEmpty {
                self.scheduleIdleFlush(after: Self.idleFlushSeconds, seen: seen)   // open tail remains
            }
            _ = before
        }
    }

    /// Emits redacted output, holding back a tail so no secret is ever split
    /// across a flush (I3). On a streaming (`.partial`) flush the tail is at
    /// least `holdBytes`, extended so it never ends inside a secret match or an
    /// unbroken secret-character run (a long JWT still arriving), up to
    /// `maxHoldBytes`. An `.idle` flush (F6) holds back only a trailing OPEN
    /// secret (a token prefix, or a `key:`/`KEY=` awaiting its value) so held
    /// output is shown within `idleFlushSeconds`; an open tail held longer than
    /// `maxOpenHoldSeconds` is emitted redacted best-effort. Private-key blocks
    /// are masked incrementally (one tag, then the body dropped, resuming at the
    /// first non-body line — F7) so a huge or unterminated key never pins the
    /// buffer. `heldText` is already ANSI-stripped, so an escape inside a token
    /// can't hide it. `.cap` drops the held tail and counts it; `.end` emits
    /// everything remaining, decoding any incomplete trailing UTF-8 as U+FFFD (F8).
    private func flush(_ reason: FlushReason) {
        guard forward != nil else { return }
        if reason == .end {
            heldText += ansiCarry; ansiCarry = ""                 // nothing more will complete it
            if !pendingUTF8.isEmpty {                             // F8: incomplete trailing char → U+FFFD
                heldText += String(decoding: pendingUTF8, as: UTF8.self); pendingUTF8 = []
            }
        }

        // Inside a private-key block (F7): drop base64-ish body lines and resume
        // normal output at the first non-body line (or after the END line).
        if inKeyBlock {
            drainKeyBlock(final: reason == .end)
            if inKeyBlock {                                       // still buffering the body
                if reason == .cap { capFinish() }
                return
            }
        }
        guard !heldText.isEmpty else { heldSince = nil; if reason == .cap { capFinish() }; return }
        // Batch tiny reads: a streaming flush defers until enough is waiting
        // beyond the overlap, so per-read work stays O(new) under 1-byte reads.
        // (A deferred key block is HELD, not leaked; masked on the next flush.)
        if reason == .partial, bytesSinceFlush < Self.flushBatchBytes { return }
        if reason != .idle { bytesSinceFlush = 0 }

        let ns = heldText as NSString
        // A key block that starts anywhere in the held text is masked once here;
        // the body after BEGIN is dropped (bounds the buffer — I3 #4 / F7).
        if let begin = Self.rangeOf(ShellRedactor.keyBlockBegin, in: heldText) {
            let head = ns.substring(to: begin.location)
            emit(redactor.redact(head) + redactor.mask(for: "private_key_block"))
            heldText = ns.substring(from: begin.location + begin.length)
            inKeyBlock = true
            heldSince = Date()
            flush(reason)                                         // drain the body / resume after it
            return
        }
        // At the cap nothing more will arrive, so only a trailing PARTIAL secret
        // (up to one token, or an open long token) must be withheld — not the
        // full streaming overlap, which would blank a small cap entirely.
        let emitEnd: Int
        switch reason {
        case .end: emitEnd = ns.length
        case .cap: emitEnd = emitBoundary(ns, minHold: min(Self.holdBytes, ShellRedactor.maxSecretLength))
        case .idle: emitEnd = idleBoundary(ns)
        case .partial: emitEnd = emitBoundary(ns, minHold: Self.holdBytes)
        }
        if reason != .end, emitEnd <= 0 {
            if reason == .cap { capFinish() }
            return
        }
        let emitted = ns.substring(to: emitEnd)
        if reason == .cap {
            truncated += Array(ns.substring(from: emitEnd).utf8).count + pendingUTF8.count
            heldText = ""; pendingUTF8 = []; heldSince = nil
        } else {
            heldText = ns.substring(from: emitEnd)
            heldSince = heldText.isEmpty ? nil : (heldSince ?? Date())
        }
        emit(redactor.redact(emitted))
    }

    /// F7: consume held text while inside a private-key block — drop each
    /// base64-ish body line, stop (resume normal output) at the first line that
    /// is NOT key body, and clear the block at an END line. Bounded per call:
    /// each line is examined once and removed. A partial final line is dropped
    /// only when `final` (end of run) or when it is unambiguously body.
    private func drainKeyBlock(final: Bool) {
        while inKeyBlock, !heldText.isEmpty {
            let ns = heldText as NSString
            if let end = Self.rangeOf(ShellRedactor.keyBlockEnd, in: heldText) {
                heldText = ns.substring(from: end.location + end.length)
                inKeyBlock = false
                return
            }
            let nl = ns.range(of: "\n")
            if nl.location == NSNotFound {
                // No complete line yet. If what we have still looks like body,
                // keep waiting; otherwise (or at end of run) resume here.
                if final { heldText = ""; inKeyBlock = false }
                else if Self.looksLikeKeyBody(ns as String) { return }   // wait for more
                else { inKeyBlock = false }
                return
            }
            let line = ns.substring(to: nl.location)
            if Self.looksLikeKeyBody(line) {
                heldText = ns.substring(from: nl.location + nl.length)   // drop the body line
            } else {
                inKeyBlock = false                                       // resume at this line
                return
            }
        }
    }

    /// A private-key body line: base64/PEM content or a PEM header, possibly
    /// surrounded by whitespace. Anything else ends the block (F7).
    private static func looksLikeKeyBody(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        if t.hasSuffix(":") { return true }                              // Proc-Type:, DEK-Info:, Comment:
        return t.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0)
                || $0 == "+" || $0 == "/" || $0 == "=" || $0 == "\r"
        }
    }

    /// Drops whatever is held at the cap and marks it truncated.
    private func capFinish() {
        truncated += Array(heldText.utf8).count + pendingUTF8.count
        heldText = ""; pendingUTF8 = []; heldSince = nil
    }

    /// F6: the UTF-16 offset to emit up to on an idle (latency) flush — hold back
    /// only a trailing OPEN secret: a token still arriving (`incompleteSecretStart`)
    /// or a `key:`/`KEY=` whose value hasn't come yet. An open tail held longer
    /// than `maxOpenHoldSeconds` is emitted anyway (redacted best-effort), so a
    /// stuck partial can't blank output forever.
    private func idleBoundary(_ ns: NSString) -> Int {
        let len = ns.length
        var hold = len
        let scanFrom = max(0, len - Self.maxHoldBytes)
        if let start = redactor.incompleteSecretStart(in: ns, notBefore: scanFrom, end: len) { hold = min(hold, start) }
        if hold >= len { return len }                             // nothing open: show it all
        if let since = heldSince, Date().timeIntervalSince(since) >= Self.maxOpenHoldSeconds { return len }
        return hold
    }

    private func emit(_ shown: String) {
        guard !shown.isEmpty else { return }
        displayTail += shown
        if displayTail.utf8.count > Self.displayTailLimit {
            displayTail = String(displayTail.suffix(Self.displayTailLimit / 2))
        }
        forward?(shown)
    }

    /// The UTF-16 offset to emit up to: `holdBytes` from the end, pulled back so
    /// it never lands inside a secret match or an unbroken secret-character run,
    /// but never holding more than `maxHoldBytes`. Works in UTF-16 units over the
    /// bridged NSString (O(1) index access), so per-read work is bounded (I3 #4).
    private func emitBoundary(_ ns: NSString, minHold: Int) -> Int {
        let len = ns.length
        if len <= minHold { return 0 }
        var cut = len - minHold
        // If the tail is an OPEN secret token (a long JWT still arriving), hold
        // from its start — but only a real secret-prefix token, not ordinary
        // output, so a flood is never pinned (O(window) regex, not a byte scan).
        let scanFrom = max(0, cut - Self.maxHoldBytes)
        if let start = redactor.incompleteSecretStart(in: ns, notBefore: scanFrom, end: len), start < cut {
            cut = start
        }
        // Pull before any whole secret match straddling the cut, scanning only a
        // bounded window around it (O(window) per read, not O(buffer)).
        let winStart = max(0, cut - Self.straddleWindow)
        let winLen = min(len, cut + Self.straddleWindow) - winStart
        if winLen > 0 {
            let window = ns.substring(with: NSRange(location: winStart, length: winLen))
            for r in redactor.matchRanges(in: window) {
                let start = winStart + r.location, end = start + r.length
                if start < cut && end > cut { cut = min(cut, start) }
            }
        }
        if len - cut > Self.maxHoldBytes { cut = max(cut, len - Self.maxHoldBytes) }
        return max(0, cut)
    }

    private static func isSecretUnit(_ u: unichar) -> Bool { u < 0x80 && secretByte(UInt8(u)) }

    /// The length of the longest prefix of `bytes` that is complete valid UTF-8
    /// (i.e. doesn't end in the middle of a multi-byte sequence).
    static func validUTF8PrefixLength(_ bytes: [UInt8]) -> Int {
        var i = bytes.count
        var back = 0
        while i > 0 && back < 4 {
            let b = bytes[i - 1]
            if b & 0x80 == 0 { return i }                 // ASCII byte: boundary
            if b & 0xC0 == 0xC0 {                          // lead byte
                let need = b >= 0xF0 ? 4 : (b >= 0xE0 ? 3 : 2)
                return (back + 1 >= need) ? i : i - 1 - back
            }
            i -= 1; back += 1                              // continuation byte
        }
        return bytes.count
    }

    private static func rangeOf(_ regex: NSRegularExpression, in text: String) -> NSRange? {
        let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        return m.map { $0.range }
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
