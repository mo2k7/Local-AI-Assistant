import AgentVM
import Darwin
import Foundation

public struct MacAgentConfig: Sendable {
    public var secret: Data
    public var account: MacAgentAccount
    public var lanes: Int
    /// After a timeout's INT, how long until KILL.
    public var killGrace: Double = 2
    /// After the command exits, how long its output may take to arrive.
    public var drain: Double = 2
    public var handshakeTimeout: Double = 10

    public init(secret: Data, account: MacAgentAccount, lanes: Int = 2) {
        self.secret = secret
        self.account = account
        self.lanes = lanes
    }
}

/// The hidden Mac's guest agent (agent environment H2): agentd's protocol on one port per
/// lane (vsock 10100 + lane in the guest). Mutual HMAC first; then one command at a time per
/// lane, each in its own process group as the guest user; a lane's newer connection
/// replaces the older one, and a connection's end kills its run.
public final class MacAgentServer: @unchecked Sendable {
    public static let basePath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    public static let sweepNeedsRoot = "only an agent running as root can end the guest user's processes"
    public static let maxLanes = 8
    /// Set by the agent only; a run's env can't override them (agentd's RESERVED_ENV).
    static let reservedEnv: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "AGENT_MAC_TICKETS", "NO_PROXY", "no_proxy",
        "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "all_proxy",
        "npm_config_proxy", "npm_config_https_proxy", "PIP_PROXY",
    ]

    public enum ConfigError: Error, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): return "the agent's configuration is invalid: \(why)"
            }
        }
    }

    let config: MacAgentConfig
    let dropToAccount: Bool
    private let lock = NSLock()
    private var current: [Int: MacAgentConnection] = [:]
    private var listeners: [Int32] = []
    private var stopped = false

    public init(config: MacAgentConfig) throws {
        guard config.secret.count == AgentdProtocol.secretBytes else {
            throw ConfigError.invalid("the secret must be \(AgentdProtocol.secretBytes) bytes")
        }
        guard (1...Self.maxLanes).contains(config.lanes) else {
            throw ConfigError.invalid("lanes must be 1-\(Self.maxLanes)")
        }
        guard config.account.uid != 0 else { throw ConfigError.invalid("commands never run as root") }
        let me = geteuid()
        guard me == 0 || config.account.uid == me else {
            throw ConfigError.invalid("only root can run commands as \(config.account.name)")
        }
        self.config = config
        dropToAccount = me == 0
    }

    /// A fixed base, then the caller's variables (never the reserved ones).
    func environment(for run: MacRunRequest) -> [String: String] {
        var env = ["PATH": Self.basePath, "LANG": "en_US.UTF-8", "TERM": "dumb", "TMPDIR": "/private/tmp",
                   "SHELL": "/bin/sh", "HOME": config.account.home, "USER": config.account.name,
                   "LOGNAME": config.account.name]
        for (key, value) in run.env where !Self.reservedEnv.contains(key) { env[key] = value }
        return env
    }

    /// Accepts connections for `lane` on a listening socket, each on its own thread.
    public func serve(lane: Int, listener: Int32) {
        lock.lock()
        listeners.append(listener)
        lock.unlock()
        let thread = Thread { [self] in
            while !isStopped {
                var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, 250)
                guard ready > 0 else { continue }
                if poller.revents & Int16(POLLNVAL) != 0 { return }
                let fd = accept(listener, nil, nil)
                guard fd >= 0 else { continue }
                Thread.detachNewThread { self.handle(connection: fd, lane: lane) }
            }
        }
        thread.name = "agentd-mac.lane\(lane).accept"
        thread.start()
    }

    /// One connection for `lane`, served on the calling thread until it ends.
    public func handle(connection fd: Int32, lane: Int) {
        MacAgentConnection(server: self, fd: fd, lane: lane).serve()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let open = Array(current.values)
        let sockets = listeners
        listeners.removeAll()
        lock.unlock()
        for connection in open { connection.terminate() }
        for socket in sockets { close(socket) }
    }

    var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    func register(_ connection: MacAgentConnection) {
        lock.lock()
        let previous = current[connection.lane]
        current[connection.lane] = connection
        let stopping = stopped
        lock.unlock()
        previous?.terminate()  // the host reconnected: the newer connection wins
        if stopping { connection.terminate() }
    }

    /// True while any lane runs a command.
    func anyRunActive() -> Bool {
        lock.lock()
        let open = Array(current.values)
        lock.unlock()
        return open.contains { $0.hasActiveRun }
    }

    /// Ends every process of the guest user: as root, a `kill -KILL -1` dropped to that
    /// user reaches exactly its processes (itself included). Only between runs, and done
    /// only once the kernel's process table shows none left (else an error: the host boots
    /// the machine fresh instead).
    func sweep() -> (code: String, message: String)? {
        guard !anyRunActive() else { return ("busy", "a command is running; sweep between runs") }
        guard dropToAccount else { return ("unsupported", Self.sweepNeedsRoot) }
        for attempt in 1...5 {
            do {
                let process = try MacProcess.start(command: "/bin/kill -KILL -1", cwd: "/", env: [
                    "PATH": Self.basePath, "HOME": config.account.home, "USER": config.account.name,
                ], account: config.account, dropToAccount: true)
                _ = process.wait(timeout: 10, killGrace: 1, drain: 1) { _, _ in }
            } catch {
                return ("spawn", "\(error)")
            }
            usleep(useconds_t(100_000 * attempt))  // launchd reaps what was killed
            guard let left = MacProcessTable.liveProcessCount(uid: config.account.uid) else {
                return ("incomplete", "the process table can't be read")
            }
            if left == 0 { return nil }
        }
        return ("incomplete", "processes of \(config.account.name) are still running")
    }

    func unregister(_ connection: MacAgentConnection) {
        lock.lock()
        if current[connection.lane] === connection { current[connection.lane] = nil }
        lock.unlock()
    }
}

final class MacAgentConnection: @unchecked Sendable {
    let lane: Int
    private let server: MacAgentServer
    private let fd: Int32
    private var reader = AgentdProtocol.FrameReader()
    private var pending: [[String: Any]] = []
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var terminated = false
    private var active: ActiveRun?
    private var runFinished: DispatchSemaphore?

    /// The lane's run. A signal that arrives while it is still starting waits for it (a
    /// Stop pressed at once must not be lost); the strongest one wins.
    private struct ActiveRun {
        let runId: String
        var process: MacProcess?
        var pendingSignal: Int32?
    }

    private static func severity(_ sig: Int32) -> Int {
        switch sig {
        case SIGKILL: return 3
        case SIGTERM: return 2
        default: return 1
        }
    }

    init(server: MacAgentServer, fd: Int32, lane: Int) {
        self.server = server
        self.fd = fd
        self.lane = lane
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
    }

    func serve() {
        defer {
            stopRun()
            server.unregister(self)
            close(fd)
        }
        guard (0..<server.config.lanes).contains(lane) else {
            sendError("auth", "the hidden Mac has no lane \(lane)")
            return
        }
        guard authenticate() else { return }
        server.register(self)
        while let message = nextFrame(until: nil) { dispatch(message) }
    }

    var hasActiveRun: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return active != nil
    }

    /// Ends the connection from another thread; its own thread cleans up.
    func terminate() {
        stateLock.lock()
        terminated = true
        stateLock.unlock()
        shutdown(fd, SHUT_RDWR)
    }

    // MARK: Handshake

    private func authenticate() -> Bool {
        let deadline = Date().addingTimeInterval(server.config.handshakeTimeout)
        guard let hello = nextFrame(until: deadline), hello["type"] as? String == "hello",
              let laneNumber = hello["lane"] as? NSNumber, !MacRunRequest.isBool(laneNumber),
              laneNumber.intValue == lane, let clientNonce = nonce(hello["client_nonce"]) else {
            sendError("auth", "expected hello for this lane")
            return false
        }
        let serverNonce = AgentdProtocol.randomBytes(AgentdProtocol.nonceBytes)
        send(["type": "challenge", "server_nonce": AgentdProtocol.hex(serverNonce)])
        let expected = AgentdProtocol.authMAC(secret: server.config.secret, serverNonce: serverNonce,
                                              clientNonce: clientNonce, lane: lane)
        guard let auth = nextFrame(until: deadline), auth["type"] as? String == "auth",
              let mac = auth["mac"] as? String, mac.allSatisfy(\.isASCII),
              AgentdProtocol.constantTimeEquals(mac, expected) else {
            sendError("auth", "authentication failed")
            return false
        }
        send(["type": "ready", "lane": lane,
              "mac": AgentdProtocol.serverProof(secret: server.config.secret, serverNonce: serverNonce,
                                                clientNonce: clientNonce, lane: lane)])
        return true
    }

    /// A client nonce: exactly 16 bytes as lowercase hex (agentd's parse_nonce).
    private func nonce(_ value: Any?) -> Data? {
        guard let text = value as? String, text.utf8.count == AgentdProtocol.nonceBytes * 2,
              text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return AgentdProtocol.data(hex: text)
    }

    // MARK: Messages

    private func dispatch(_ message: [String: Any]) {
        let kind = message["type"] as? String ?? ""
        switch kind {
        case "run":
            stateLock.lock()
            if active != nil {
                stateLock.unlock()
                sendError("busy", "a command is already running in this lane")
                return
            }
            let request: MacRunRequest
            do {
                request = try MacRunRequest.parse(message)
            } catch let refusal as MacRunRequest.Refusal {
                stateLock.unlock()
                sendError("bad_request", refusal.message)
                return
            } catch {
                stateLock.unlock()
                sendError("bad_request", "\(error)")
                return
            }
            active = ActiveRun(runId: request.runId)
            let finished = DispatchSemaphore(value: 0)
            runFinished = finished
            stateLock.unlock()
            let thread = Thread { [self] in
                execute(request)
                finished.signal()
            }
            thread.name = "agentd-mac.lane\(lane).run"
            thread.start()
        case "sync":
            sync()
            send(["type": "synced"])
        case "sweep":
            if let refusal = server.sweep() {
                sendError(refusal.code, refusal.message)
            } else {
                send(["type": "swept"])
            }
        case "signal":
            let names: [String: Int32] = ["INT": SIGINT, "TERM": SIGTERM, "KILL": SIGKILL]
            guard let name = message["sig"] as? String, let number = names[name] else {
                sendError("bad_request", "sig must be INT, TERM or KILL")
                return
            }
            stateLock.lock()
            guard var run = active, run.runId == message["run_id"] as? String else {
                stateLock.unlock()
                return
            }
            if let process = run.process {
                stateLock.unlock()
                process.signal(number)
                return
            }
            if run.pendingSignal.map({ Self.severity($0) < Self.severity(number) }) ?? true {
                run.pendingSignal = number
                active = run
            }
            stateLock.unlock()
        default:
            sendError("bad_request", "unknown message type '\(kind)'")
        }
    }

    private func execute(_ request: MacRunRequest) {
        let process: MacProcess
        do {
            process = try MacProcess.start(command: request.command, cwd: request.cwd,
                                           env: server.environment(for: request), account: server.config.account,
                                           dropToAccount: server.dropToAccount)
        } catch {
            finish(request.runId)
            sendError("spawn", "\(error)")
            send(["type": "exit", "run_id": request.runId, "code": 127, "signal": NSNull(), "timed_out": false])
            return
        }
        stateLock.lock()
        let pending = active?.pendingSignal
        active?.process = process
        let ended = terminated
        stateLock.unlock()
        if ended {
            process.signal(SIGKILL)
        } else if let pending {
            process.signal(pending)
        }
        let ending = process.wait(timeout: request.timeout, killGrace: server.config.killGrace,
                                  drain: server.config.drain) { stream, data in
            var start = data.startIndex
            while start < data.endIndex {
                let end = data.index(start, offsetBy: 64 * 1024, limitedBy: data.endIndex) ?? data.endIndex
                send(["type": "out", "run_id": request.runId, "stream": stream,
                      "data": data[start..<end].base64EncodedString()])
                start = end
            }
        }
        // The lane is free before the host hears the exit, so its next run is never "busy".
        finish(request.runId)
        send(["type": "exit", "run_id": request.runId,
              "code": ending.code.map { NSNumber(value: $0) } ?? NSNull(),
              "signal": ending.signal.map { NSNumber(value: $0) } ?? NSNull(),
              "timed_out": ending.timedOut])
    }

    private func finish(_ runId: String) {
        stateLock.lock()
        if active?.runId == runId { active = nil }
        stateLock.unlock()
    }

    /// The connection is ending: its run is killed, and its thread finishes before the
    /// socket closes (a closed fd number could be reused by the next connection). That's
    /// bounded: KILL ends the leader, the drain has a deadline, and writes to a shut-down
    /// socket fail at once.
    private func stopRun() {
        stateLock.lock()
        terminated = true
        let process = active?.process
        let finished = runFinished  // the latest run's thread (signaled once, when it ends)
        stateLock.unlock()
        process?.signal(SIGKILL)
        finished?.wait()
    }

    // MARK: Frames

    private func nextFrame(until deadline: Date?) -> [String: Any]? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while pending.isEmpty {
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { return nil }
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, Int32(max(1, remaining * 1000)))
                if ready < 0, errno == EINTR { continue }
                guard ready > 0 else { return nil }
            }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, let frames = try? reader.feed(Data(buffer[0..<count])) else { return nil }
            pending += frames
        }
        return pending.removeFirst()
    }

    private func sendError(_ code: String, _ message: String) {
        send(["type": "error", "code": code, "message": message])
    }

    private func send(_ message: [String: Any]) {
        guard let frame = try? AgentdProtocol.encode(message) else { return }
        writeLock.lock()
        defer { writeLock.unlock() }
        frame.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                offset += n
            }
        }
    }
}

/// Listening sockets for the agent's lanes.
public enum MacAgentListener {
    public struct ListenError: Error, CustomStringConvertible {
        public let description: String
    }

    /// vsock `port` on any CID: the hidden Mac's guest side (the host connects to it).
    public static func vsock(port: UInt32) throws -> Int32 {
        let fd = socket(AF_VSOCK, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ListenError(description: "no vsock socket: \(String(cString: strerror(errno)))") }
        var address = sockaddr_vm()
        address.svm_len = UInt8(MemoryLayout<sockaddr_vm>.size)
        address.svm_family = sa_family_t(AF_VSOCK)
        address.svm_port = port
        address.svm_cid = VMADDR_CID_ANY
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_vm>.size))
            }
        }
        return try listening(fd, bound, "vsock port \(port)")
    }

    /// A Unix socket at `path` that only this user can reach (tests and development).
    public static func unix(path: String) throws -> Int32 {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ListenError(description: "socket path too long: \(path)")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ListenError(description: "no socket: \(String(cString: strerror(errno)))") }
        unlink(path)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if bound == 0 { chmod(path, 0o600) }
        return try listening(fd, bound, path)
    }

    private static func listening(_ fd: Int32, _ bound: Int32, _ what: String) throws -> Int32 {
        guard bound == 0, listen(fd, 16) == 0 else {
            let why = String(cString: strerror(errno))
            close(fd)
            throw ListenError(description: "can't listen on \(what): \(why)")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }
}
