import Darwin
import Foundation
import Virtualization

/// Who a lane command runs as: the owner's uid without privileges, or root for package
/// installs (secrets, consoles and devices out of reach; kernel-level capabilities dropped).
public enum LaneUser: String, Sendable { case lane, privileged }
public enum LaneStream: Sendable, Equatable { case stdout, stderr }
public enum LaneSignal: String, Sendable { case int = "INT", term = "TERM", kill = "KILL" }

/// A run's egress proxy: the host loopback port the lane's tunnels go to and the
/// credentials agentd puts in the run's proxy variables (the proxy checks them).
public struct LaneProxy: Sendable, Equatable {
    public let hostPort: UInt16
    public let user: String
    public let password: String

    public init(hostPort: UInt16, user: String, password: String) {
        self.hostPort = hostPort
        self.user = user
        self.password = password
    }
}

/// An edit run's view: the workspace clone `source` (relative to the workspaces share)
/// stands in, read-write, for the granted folder mounted at `path`.
public struct LaneBind: Sendable, Equatable {
    public let source: String
    public let path: String

    public init(source: String, path: String) {
        self.source = source
        self.path = path
    }
}

/// One authenticated agentd connection (vsock port 10000 + lane): one command at a time.
/// The handshake is blocking and runs before the reader thread starts; afterwards frames
/// arrive on that thread and writes go out on a serial queue.
final class VsockLane: @unchecked Sendable {
    let index: Int
    private let owner: AnyObject?  // retained: it owns the fd (a VZ connection)
    private let fd: Int32
    private let writes: DispatchQueue
    private let lock = NSLock()
    private var reader = AgentdProtocol.FrameReader()
    private var pending: [[String: Any]] = []
    private var active: ActiveRun?
    private var closed = false
    /// A request answered by one frame when the lane is idle (`sync` → `synced`, `sweep` → `swept`).
    private var syncWaiter: CheckedContinuation<Void, Error>?
    private var syncReply = "synced"
    private var syncGeneration = 0  // a timer ends only the request it was set for

    final class ActiveRun: @unchecked Sendable {
        let runId: String
        let started = Date()
        let onOutput: (@Sendable (LaneStream, Data) -> Void)?
        var continuation: CheckedContinuation<CommandResult, Error>?
        var output = Data()
        var spawnError: String?

        init(runId: String, onOutput: (@Sendable (LaneStream, Data) -> Void)?,
             continuation: CheckedContinuation<CommandResult, Error>) {
            self.runId = runId
            self.onOutput = onOutput
            self.continuation = continuation
        }
    }

    convenience init(index: Int, connection: VZVirtioSocketConnection) {
        self.init(index: index, fd: connection.fileDescriptor, owner: connection)
    }

    /// Any stream to an agent: a VZ vsock connection (which `owner` keeps open), or a plain
    /// socket this lane owns (`owner` nil; the hidden Mac's agent in tests).
    init(index: Int, fd: Int32, owner: AnyObject?) {
        self.index = index
        self.owner = owner
        self.fd = fd
        writes = DispatchQueue(label: "agentvm.lane\(index).write")
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        if owner == nil { Darwin.close(fd) }  // a VZ connection closes its own
    }

    // MARK: Handshake (blocking)

    func authenticate(secret: Data, timeout: Double) throws {
        let deadline = Date().addingTimeInterval(timeout)
        let clientNonce = AgentdProtocol.randomBytes(AgentdProtocol.nonceBytes)
        try writeAll(AgentdProtocol.encode(["type": "hello", "lane": index,
                                            "client_nonce": AgentdProtocol.hex(clientNonce)]))
        let challenge = try readFrame(until: deadline)
        guard challenge["type"] as? String == "challenge",
              let hex = challenge["server_nonce"] as? String,
              let serverNonce = AgentdProtocol.data(hex: hex), serverNonce.count == AgentdProtocol.nonceBytes
        else { throw AgentVMError.authenticationFailed(lane: index, why: "no challenge") }
        let mac = AgentdProtocol.authMAC(secret: secret, serverNonce: serverNonce,
                                         clientNonce: clientNonce, lane: index)
        try writeAll(AgentdProtocol.encode(["type": "auth", "mac": mac]))
        let ready = try readFrame(until: deadline)
        let proof = AgentdProtocol.serverProof(secret: secret, serverNonce: serverNonce,
                                               clientNonce: clientNonce, lane: index)
        guard ready["type"] as? String == "ready", (ready["lane"] as? NSNumber)?.intValue == index,
              let theirs = ready["mac"] as? String, AgentdProtocol.constantTimeEquals(theirs, proof)
        else {
            throw AgentVMError.authenticationFailed(lane: index,
                                                    why: (ready["message"] as? String) ?? "bad proof")
        }
    }

    private func readFrame(until deadline: Date) throws -> [String: Any] {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while pending.isEmpty {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw AgentVMError.authenticationFailed(lane: index, why: "timed out") }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32(max(1, remaining * 1000)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { throw AgentVMError.authenticationFailed(lane: index, why: "timed out") }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw AgentVMError.authenticationFailed(lane: index, why: "closed") }
            pending += try reader.feed(Data(buffer[0..<count]))
        }
        return pending.removeFirst()
    }

    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw AgentVMError.laneClosed(lane: index) }
                offset += n
            }
        }
    }

    // MARK: Running

    func startReading() {
        let thread = Thread { [self] in readLoop() }
        thread.name = "agentvm.lane\(index).read"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func readLoop() {
        for frame in pending { handle(frame) }
        pending.removeAll()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, let frames = try? reader.feed(Data(buffer[0..<count])) else { break }
            for frame in frames { handle(frame) }
        }
        markClosed()
    }

    private func handle(_ frame: [String: Any]) {
        if let type = frame["type"] as? String, type == "synced" || type == "swept" {
            lock.lock()
            guard type == syncReply else { lock.unlock(); return }
            let waiter = syncWaiter
            syncWaiter = nil
            lock.unlock()
            waiter?.resume()
            return
        }
        let runId = frame["run_id"] as? String
        lock.lock()
        if frame["type"] as? String == "error", active == nil, let waiter = syncWaiter {
            syncWaiter = nil  // an agent that doesn't know sync (or refused it)
            lock.unlock()
            waiter.resume(throwing: AgentVMError.agentRefused(code: frame["code"] as? String ?? "error",
                                                              message: frame["message"] as? String ?? ""))
            return
        }
        guard let run = active, runId == nil || runId == run.runId else { lock.unlock(); return }
        switch frame["type"] as? String {
        case "out":
            guard let text = frame["data"] as? String, let data = Data(base64Encoded: text) else {
                lock.unlock(); return
            }
            run.output.append(data)
            lock.unlock()
            run.onOutput?(frame["stream"] as? String == "e" ? .stderr : .stdout, data)
        case "exit":
            active = nil
            let continuation = run.continuation
            run.continuation = nil
            lock.unlock()
            let signal = (frame["signal"] as? NSNumber).map { Int32(truncatingIfNeeded: $0.intValue) }
            let code = (frame["code"] as? NSNumber).map { Int32(truncatingIfNeeded: $0.intValue) }
            var output = String(decoding: run.output, as: UTF8.self)
            if let spawnError = run.spawnError { output += (output.isEmpty ? "" : "\n") + spawnError + "\n" }
            continuation?.resume(returning: CommandResult(
                exitCode: code ?? (128 + (signal ?? 9)), output: output,
                seconds: Date().timeIntervalSince(run.started), signal: signal,
                timedOut: frame["timed_out"] as? Bool ?? false, outputData: run.output))
        case "error":
            let code = frame["code"] as? String ?? "error"
            let message = frame["message"] as? String ?? ""
            if code == "spawn" {  // an exit frame follows
                run.spawnError = "agentd: \(message)"
                lock.unlock()
                return
            }
            active = nil
            let continuation = run.continuation
            run.continuation = nil
            lock.unlock()
            continuation?.resume(throwing: AgentVMError.agentRefused(code: code, message: message))
        default:
            lock.unlock()
        }
    }

    func run(_ command: String, cwd: String, env: [String: String], user: LaneUser, timeout: Double,
             tickets: [Data], binds: [LaneBind] = [], proxy: LaneProxy? = nil, visible: [String]? = nil,
             runId: String,
             onOutput: (@Sendable (LaneStream, Data) -> Void)?) async throws -> CommandResult {
        let ticketObjects = try tickets.map { data -> Any in
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AgentVMError.invalidConfiguration("a bridge ticket must be a JSON object")
            }
            return object
        }
        var message: [String: Any] = [
            "type": "run", "run_id": runId, "command": command, "cwd": cwd, "env": env,
            "user": user.rawValue, "timeout_s": timeout, "tickets": ticketObjects,
            "cgroup": [String: Any](),
            "binds": binds.map { ["source": $0.source, "path": $0.path] },
        ]
        if let proxy { message["proxy"] = ["user": proxy.user, "password": proxy.password] }
        // Only these granted folders appear in the run's namespace (agentd: `visible`).
        if let visible { message["visible"] = visible }
        let frame = try AgentdProtocol.encode(message)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: AgentVMError.laneClosed(lane: index))
                return
            }
            if active != nil {
                lock.unlock()
                continuation.resume(throwing: AgentVMError.agentRefused(code: "busy", message: "lane \(index) is busy"))
                return
            }
            let run = ActiveRun(runId: runId, onOutput: onOutput, continuation: continuation)
            active = run
            lock.unlock()
            send(frame)
            // agentd enforces the timeout itself; this only catches an agent that stopped answering.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 10) { [weak self] in
                self?.watchdog(run, timeout: timeout)
            }
        }
    }

    private func watchdog(_ run: ActiveRun, timeout: Double) {
        lock.lock()
        let stillRunning = active === run
        lock.unlock()
        guard stillRunning else { return }
        signal(.kill)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.active === run, let continuation = run.continuation else { self.lock.unlock(); return }
            self.active = nil
            run.continuation = nil
            self.lock.unlock()
            continuation.resume(throwing: AgentVMError.timedOut(lane: self.index, seconds: timeout,
                                                                 tail: "agentd stopped answering"))
            self.close()  // never reuse a lane whose agent didn't answer
        }
    }

    /// Asks agentd to flush every write (an idle lane only), waiting for its answer.
    func sync(timeout: Double) async throws {
        try await idleRequest("sync", reply: "synced", timeout: timeout)
    }

    /// Asks the hidden Mac's agent to end every process of its guest user (between runs;
    /// only when no lane runs a command, and only a root agent can).
    func sweep(timeout: Double) async throws {
        try await idleRequest("sweep", reply: "swept", timeout: timeout)
    }

    private func idleRequest(_ type: String, reply: String, timeout: Double) async throws {
        let frame = try AgentdProtocol.encode(["type": type])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if closed || syncWaiter != nil {
                lock.unlock()
                continuation.resume(throwing: AgentVMError.laneClosed(lane: index))
                return
            }
            syncWaiter = continuation
            syncReply = reply
            syncGeneration += 1
            let generation = syncGeneration
            lock.unlock()
            send(frame)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard self.syncGeneration == generation else { self.lock.unlock(); return }
                let waiter = self.syncWaiter
                self.syncWaiter = nil
                self.lock.unlock()
                waiter?.resume(throwing: AgentVMError.timedOut(lane: self.index, seconds: timeout, tail: type))
            }
        }
    }

    /// INT/TERM to the running command's process group; KILL ends its whole namespace.
    func signal(_ sig: LaneSignal) {
        lock.lock()
        let runId = active?.runId
        lock.unlock()
        guard let runId, let frame = try? AgentdProtocol.encode(
            ["type": "signal", "run_id": runId, "sig": sig.rawValue]) else { return }
        send(frame)
    }

    var isBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return active != nil
    }

    var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    private func send(_ frame: Data) {
        writes.async { [weak self] in
            guard let self else { return }
            do { try self.writeAll(frame) } catch { self.close() }
        }
    }

    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        if !wasClosed { shutdown(fd, SHUT_RDWR) }
        markClosed()
    }

    private func markClosed() {
        lock.lock()
        closed = true
        let run = active
        active = nil
        let continuation = run?.continuation
        run?.continuation = nil
        let waiter = syncWaiter
        syncWaiter = nil
        lock.unlock()
        continuation?.resume(throwing: AgentVMError.laneClosed(lane: index))
        waiter?.resume(throwing: AgentVMError.laneClosed(lane: index))
    }
}
