import Foundation
import Testing
@testable import AgentVM
@testable import AgentdMacCore

/// The hidden Mac's guest agent (agent environment H2) end to end: the app's real lane
/// client (`VsockLane`) against the real agent over a socket pair, running real processes.
/// The agent speaks agentd's protocol exactly, so the same client drives both machines.
@Suite(.serialized)
final class AgentdMacTests {
    private let secret = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
    private let server: MacAgentServer
    private let folder: URL

    init() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agentd-mac-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var config = MacAgentConfig(secret: secret, account: try MacAgentAccount.current(), lanes: 2)
        config.killGrace = 0.4
        config.drain = 1
        server = try MacAgentServer(config: config)
    }

    deinit {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    /// A connected, authenticated, reading lane client over a fresh socket pair.
    private func connectLane(_ index: Int = 0, secret: Data? = nil, serverLane: Int? = nil) throws -> VsockLane {
        let fd = connect(serverLane ?? index)
        let lane = VsockLane(index: index, fd: fd, owner: nil)
        try lane.authenticate(secret: secret ?? self.secret, timeout: 5)
        lane.startReading()
        return lane
    }

    /// One end of a socket pair whose other end the agent serves as `lane`.
    private func connect(_ lane: Int) -> Int32 {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let agentEnd = fds[1]
        let server = self.server
        Thread.detachNewThread { server.handle(connection: agentEnd, lane: lane) }
        return fds[0]
    }

    private func run(_ lane: VsockLane, _ command: String, cwd: String? = nil, env: [String: String] = [:],
                     timeout: Double = 10,
                     onOutput: (@Sendable (LaneStream, Data) -> Void)? = nil) async throws -> CommandResult {
        try await lane.run(command, cwd: cwd ?? folder.path, env: env, user: .lane, timeout: timeout,
                           tickets: [], runId: "run-\(UUID().uuidString.prefix(8))", onOutput: onOutput)
    }

    private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            usleep(20_000)
        }
        return condition()
    }

    /// Raw frames, for what the lane client never sends.
    private func rawSession(lane: Int = 0) throws -> (fd: Int32, read: () throws -> [String: Any]) {
        let fd = connect(lane)
        var reader = AgentdProtocol.FrameReader()
        var pending: [[String: Any]] = []
        func next() throws -> [String: Any] {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while pending.isEmpty {
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&poller, 1, 5_000) > 0 else { throw AgentVMError.timedOut(lane: lane, seconds: 5) }
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                guard n > 0 else { throw AgentVMError.laneClosed(lane: lane) }
                pending += try reader.feed(Data(buffer[0..<n]))
            }
            return pending.removeFirst()
        }
        let nonce = AgentdProtocol.randomBytes(AgentdProtocol.nonceBytes)
        try send(fd, ["type": "hello", "lane": lane, "client_nonce": AgentdProtocol.hex(nonce)])
        let challenge = try next()
        let serverNonce = try #require(AgentdProtocol.data(hex: challenge["server_nonce"] as? String ?? ""))
        try send(fd, ["type": "auth", "mac": AgentdProtocol.authMAC(secret: secret, serverNonce: serverNonce,
                                                                   clientNonce: nonce, lane: lane)])
        #expect(try next()["type"] as? String == "ready")
        return (fd, next)
    }

    private func send(_ fd: Int32, _ message: [String: Any]) throws {
        let data = try AgentdProtocol.encode(message)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: Handshake

    @Test func theAppsLaneClientAuthenticatesAndTheAgentProvesItselfBack() throws {
        let lane = try connectLane()
        #expect(!(lane.isClosed))
        lane.close()
    }

    @Test func aWrongSecretIsRefusedBeforeAnythingRuns() {
        var wrong = secret
        wrong[0] ^= 0xFF
        let error = #expect(throws: AgentVMError.self) { try self.connectLane(secret: wrong) }
        guard case .authenticationFailed(lane: 0, _)? = error else {
            Issue.record("expected authenticationFailed, got \(String(describing: error))")
            return
        }
    }

    @Test func aHelloForAnotherLaneIsRefused() {
        #expect(throws: (any Error).self) { try self.connectLane(1, serverLane: 0) }
    }

    @Test func aLaneOutsideTheAgentsLanesIsRefused() {
        #expect(throws: (any Error).self) { try self.connectLane(2, serverLane: 2) }  // lanes: 2 means 0 and 1
    }

    @Test func anAgentWithAnotherSecretNeverCompletesTheHandshake() throws {
        // The host never trusts a listener just because it answered (a guest process can
        // bind a free port first): without the secret there is no `ready`.
        var other = secret
        other[31] ^= 0x01
        var config = MacAgentConfig(secret: other, account: try MacAgentAccount.current(), lanes: 1)
        config.handshakeTimeout = 2
        let impostor = try MacAgentServer(config: config)
        defer { impostor.stop() }
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let agentEnd = fds[1]
        Thread.detachNewThread { impostor.handle(connection: agentEnd, lane: 0) }
        let client = VsockLane(index: 0, fd: fds[0], owner: nil)
        #expect(throws: (any Error).self) { try client.authenticate(secret: secret, timeout: 3) }
    }

    // MARK: Running

    @Test func outputExitCodeAndStreamsAreExact() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let streams = Streams()
        let result = try await run(lane, "printf 'hello\\n'; printf 'oops\\n' >&2; exit 3",
                                   onOutput: { streams.add($0, $1) })
        #expect(result.exitCode == 3)
        #expect(result.signal == nil)
        #expect(!(result.timedOut))
        #expect(streams.text(.stdout) == "hello\n")
        #expect(streams.text(.stderr) == "oops\n")
        #expect(result.outputData.count == 11)
    }

    @Test func theRunStartsInItsFolderWithTheAccountsIdentity() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let account = try MacAgentAccount.current()
        let result = try await run(lane, "pwd; printf '%s|%s|%s|%s\\n' \"$HOME\" \"$USER\" \"$LOGNAME\" \"$(id -u)\"")
        let real = URL(fileURLWithPath: folder.path).resolvingSymlinksInPath().path
        let lines = result.output.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(URL(fileURLWithPath: lines[0]).resolvingSymlinksInPath().path == real)
        #expect(lines[1] == "\(account.home)|\(account.name)|\(account.name)|\(account.uid)")
    }

    @Test func theCallersEnvironmentNeverOverridesReservedVariables() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let home = try MacAgentAccount.current().home
        let result = try await run(lane, "printf '%s|%s|%s' \"$FOO\" \"$PATH\" \"$HOME\"",
                                   env: ["FOO": "bar baz", "PATH": "/evil", "HOME": "/evil"])
        #expect(result.output == "bar baz|\(MacAgentServer.basePath)|\(home)")
    }

    @Test func outputLargerThanOneFrameArrivesWholeAndInOrder() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        // 200,000 bytes: four frames of at most 64 KiB each.
        let result = try await run(lane, "i=0; while [ $i -lt 2000 ]; do printf '%099d\\n' $i; i=$((i+1)); done")
        #expect(result.exitCode == 0)
        #expect(result.outputData.count == 200_000)
        let lines = result.output.split(separator: "\n")
        #expect(lines.count == 2000)
        #expect(lines.first.map(String.init) == String(repeating: "0", count: 99))
        #expect(lines.last.map(String.init) == String(repeating: "0", count: 95) + "1999")
    }

    @Test func aMissingFolderIsASpawnRefusalWithExit127() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let result = try await run(lane, "echo never", cwd: folder.appendingPathComponent("missing").path)
        #expect(result.exitCode == 127)
        #expect(result.output.hasPrefix("agentd: "), "\(result.output)")
        #expect(!(result.output.contains("never")))
    }

    @Test func theLaneRunsOneCommandAfterAnother() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        for n in 1...3 {
            let result = try await run(lane, "exit \(n)")
            #expect(result.exitCode == Int32(n))
        }
    }

    @Test func twoLanesRunAtTheSameTime() async throws {
        let a = try connectLane(0)
        let b = try connectLane(1)
        defer { a.close(); b.close() }
        let started = Date()
        async let first = run(a, "sleep 0.6; echo a")
        async let second = run(b, "sleep 0.6; echo b")
        let (ra, rb) = try await (first, second)
        #expect(ra.output == "a\n")
        #expect(rb.output == "b\n")
        #expect(Date().timeIntervalSince(started) < 1.15)  // overlapped, not 1.2 s back to back
    }

    // MARK: Stopping

    @Test func aTimeoutInterruptsTheCommand() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let result = try await run(lane, "sleep 30", timeout: 0.3)
        #expect(result.timedOut)
        #expect(result.signal == SIGINT)
        #expect(result.exitCode == 128 + SIGINT)
    }

    @Test func aCommandThatIgnoresInterruptIsKilledAfterTheGrace() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let started = Date()
        let result = try await run(lane, "trap '' INT; sleep 30", timeout: 0.3)
        #expect(result.timedOut)
        #expect(result.signal == SIGKILL)
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func stopReachesTheWholeProcessGroup() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let pidFile = folder.appendingPathComponent("child.pid").path
        let task = Task { try await run(lane, "sleep 300 & echo $! > '\(pidFile)'; wait") }
        #expect(waitUntil(5) { (try? String(contentsOfFile: pidFile)) != nil })
        let child = pid_t(try String(contentsOfFile: pidFile).trimmingCharacters(in: .whitespacesAndNewlines))!
        #expect(alive(child))
        lane.signal(.term)
        let result = try await task.value
        #expect(result.signal == SIGTERM)
        #expect(waitUntil(3) { !self.alive(child) }, "the background child outlived Stop")
    }

    @Test func nothingTheCommandStartedOutlivesIt() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        let pidFile = folder.appendingPathComponent("orphan.pid").path
        let started = Date()
        // The leader exits at once; its background child keeps the output pipe open.
        let result = try await run(lane, "(sleep 300 & echo $! > '\(pidFile)'); echo done")
        #expect(result.exitCode == 0)
        #expect(result.output == "done\n")
        #expect(Date().timeIntervalSince(started) < 3)
        let orphan = pid_t(try String(contentsOfFile: pidFile).trimmingCharacters(in: .whitespacesAndNewlines))!
        #expect(waitUntil(3) { !self.alive(orphan) }, "a process the run started outlived it")
    }

    @Test func closingTheConnectionKillsItsRun() async throws {
        let lane = try connectLane()
        let pidFile = folder.appendingPathComponent("leader.pid").path
        let task = Task { try await run(lane, "echo $$ > '\(pidFile)'; sleep 300") }
        #expect(waitUntil(5) { (try? String(contentsOfFile: pidFile))?.isEmpty == false })
        let leader = pid_t(try String(contentsOfFile: pidFile).trimmingCharacters(in: .whitespacesAndNewlines))!
        lane.close()
        _ = try? await task.value
        #expect(waitUntil(5) { !self.alive(leader) }, "the run outlived its connection")
    }

    // MARK: Requests the lane client never sends

    @Test func aBusyLaneRefusesASecondRun() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        let run: [String: Any] = ["type": "run", "run_id": "r1", "command": "sleep 2", "cwd": folder.path,
                                  "env": [String: String](), "user": "lane", "timeout_s": 5]
        try send(fd, run)
        var second = run
        second["run_id"] = "r2"
        try send(fd, second)
        let reply = try next()
        #expect(reply["type"] as? String == "error")
        #expect(reply["code"] as? String == "busy")
        try send(fd, ["type": "signal", "run_id": "r1", "sig": "KILL"])
        let exit = try next()
        #expect(exit["type"] as? String == "exit")
        #expect(exit["run_id"] as? String == "r1")
        #expect((exit["signal"] as? NSNumber)?.int32Value == SIGKILL)
    }

    /// Regression: a signal that arrived while the command was still starting was dropped,
    /// so a Stop pressed at once let the command run on.
    @Test func aStopSentWithTheRunIsNeverLost() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        var frames = try AgentdProtocol.encode([
            "type": "run", "run_id": "r1", "command": "sleep 5", "cwd": folder.path,
            "env": [String: String](), "user": "lane", "timeout_s": 10,
        ])
        frames.append(try AgentdProtocol.encode(["type": "signal", "run_id": "r1", "sig": "KILL"]))
        let started = Date()
        _ = frames.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }  // one write: mid-start
        let exit = try next()
        #expect(exit["type"] as? String == "exit")
        #expect((exit["signal"] as? NSNumber)?.int32Value == SIGKILL)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func aSignalForAnotherRunIsIgnored() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        try send(fd, ["type": "run", "run_id": "r1", "command": "sleep 0.3; echo ran", "cwd": folder.path,
                      "env": [String: String](), "user": "lane", "timeout_s": 5])
        try send(fd, ["type": "signal", "run_id": "someone-else", "sig": "KILL"])
        let out = try next()
        #expect(out["type"] as? String == "out")
        #expect(Data(base64Encoded: out["data"] as? String ?? "") == Data("ran\n".utf8))
        let exit = try next()
        #expect((exit["code"] as? NSNumber)?.int32Value == 0)
        #expect(exit["signal"] is NSNull)
    }

    @Test func malformedAndUnsupportedRequestsAreRefusedAndTheLaneStaysUsable() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        let base: [String: Any] = ["type": "run", "run_id": "r1", "command": "true", "cwd": folder.path,
                                   "env": [String: String](), "user": "lane", "timeout_s": 5]
        let cases: [(String, Any, String)] = [
            ("cwd", "relative/path", "cwd must be an absolute path"),
            ("run_id", "bad id!", "run_id"),
            ("timeout_s", 0, "timeout_s"),
            ("command", "", "command"),
            ("env", ["1BAD": "x"], "env"),
            ("user", "privileged", "privileged"),
            ("binds", [["source": "a", "path": "/b"]], "binds"),
            ("proxy", ["user": "agent", "password": String(repeating: "a", count: 16)], "network"),
            ("tickets", [["id": "t"]], "mac"),
        ]
        for (key, value, expected) in cases {
            var message = base
            message[key] = value
            try send(fd, message)
            let reply = try next()
            #expect(reply["type"] as? String == "error", "\(key)")
            #expect(reply["code"] as? String == "bad_request", "\(key)")
            #expect((reply["message"] as? String ?? "").contains(expected), "\(key): \(reply["message"] ?? "")")
        }
        try send(fd, ["type": "launch_missiles"])
        #expect(try next()["code"] as? String == "bad_request")
        try send(fd, base)
        let exit = try next()
        #expect(exit["type"] as? String == "exit")
        #expect((exit["code"] as? NSNumber)?.int32Value == 0)
    }

    @Test func syncAnswersSynced() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        try send(fd, ["type": "sync"])
        #expect(try next()["type"] as? String == "synced")
    }

    @Test func aNewerConnectionReplacesTheLanesOlderOne() async throws {
        let older = try connectLane()
        let newer = try connectLane()
        defer { newer.close() }
        #expect(waitUntil(3) { older.isClosed })
        let result = try await run(newer, "echo ok")
        #expect(result.output == "ok\n")
    }

    // MARK: Listening and configuration

    @Test func theAgentServesALaneOnAListeningSocket() async throws {
        let path = folder.appendingPathComponent("l0.sock").path
        let listener = try MacAgentListener.unix(path: path)
        server.serve(lane: 0, listener: listener)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            _ = path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
        }
        #expect(connected == 0)
        let lane = VsockLane(index: 0, fd: fd, owner: nil)
        try lane.authenticate(secret: secret, timeout: 5)
        lane.startReading()
        defer { lane.close() }
        let result = try await run(lane, "echo listening")
        #expect(result.output == "listening\n")
    }

    @Test func theConfigurationIsChecked() throws {
        let account = try MacAgentAccount.current()
        #expect(throws: (any Error).self) { try MacAgentServer(config: MacAgentConfig(secret: Data(count: 16), account: account)) }
        #expect(throws: (any Error).self) { try MacAgentServer(config: MacAgentConfig(secret: secret, account: account, lanes: 0)) }
        #expect(throws: (any Error).self) { try MacAgentServer(config: MacAgentConfig(secret: secret, account: account, lanes: 9)) }
    }

    @Test func theSecretFileMustBePrivateAndExactlyOneSecret() throws {
        let file = folder.appendingPathComponent("secret")
        let hex = AgentdProtocol.hex(secret)
        try (hex + "\n").write(to: file, atomically: true, encoding: .utf8)
        chmod(file.path, 0o600)
        #expect(try MacAgentSecret.load(path: file.path, owner: getuid()) == secret)
        chmod(file.path, 0o644)
        #expect(throws: (any Error).self) { try MacAgentSecret.load(path: file.path, owner: getuid()) }  // others can read it
        chmod(file.path, 0o600)
        #expect(throws: (any Error).self) { try MacAgentSecret.load(path: file.path, owner: getuid() + 1) }  // someone else's
        try "abcd\n".write(to: file, atomically: true, encoding: .utf8)
        chmod(file.path, 0o600)
        #expect(throws: (any Error).self) { try MacAgentSecret.load(path: file.path, owner: getuid()) }  // too short
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: (any Error).self) { try MacAgentSecret.load(path: link.path, owner: getuid()) }  // never through a link
    }

    @Test func theAccountIsResolvedByName() throws {
        let me = try MacAgentAccount.current()
        let named = try MacAgentAccount.named(me.name)
        #expect(named == me)
        #expect(me.uid == getuid())
        #expect(me.groups.contains(me.gid))
        #expect(throws: (any Error).self) { try MacAgentAccount.named("no-such-user-\(UUID().uuidString.prefix(6))") }
    }
}

/// Output chunks per stream, collected from the lane's reader thread.
private final class Streams: @unchecked Sendable {
    private let lock = NSLock()
    private var data: [LaneStream: Data] = [:]

    func add(_ stream: LaneStream, _ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data[stream, default: Data()].append(chunk)
    }

    func text(_ stream: LaneStream) -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data[stream] ?? Data(), as: UTF8.self)
    }
}

/// `sweep` (kill every process of the guest user between runs) needs a root agent and an
/// idle machine; the root path is proven in the real guest by `agentvm mac-selftest`.
extension AgentdMacTests {
    @Test func aSweepNeedsTheAgentToBeRoot() throws {
        let (fd, next) = try rawSession()
        defer { close(fd) }
        try send(fd, ["type": "sweep"])
        let reply = try next()
        #expect(reply["type"] as? String == "error")
        #expect(reply["code"] as? String == "unsupported")
        #expect((reply["message"] as? String ?? "").contains("root"))
    }

    @Test func aSweepWaitsForEveryLaneToBeIdle() throws {
        let (busy, _) = try rawSession(lane: 0)
        defer { close(busy) }
        try send(busy, ["type": "run", "run_id": "r1", "command": "sleep 2", "cwd": folder.path,
                        "env": [String: String](), "user": "lane", "timeout_s": 5])
        Thread.sleep(forTimeInterval: 0.2)
        let (fd, next) = try rawSession(lane: 1)
        defer { close(fd) }
        try send(fd, ["type": "sweep"])
        let reply = try next()
        #expect(reply["code"] as? String == "busy")
    }

    @Test func theLaneClientSweepsAndReportsARefusal() async throws {
        let lane = try connectLane()
        defer { lane.close() }
        do {
            try await lane.sweep(timeout: 5)
            Issue.record("a sweep succeeded without root")
        } catch AgentVMError.agentRefused(let code, let message) {
            #expect(code == "unsupported")
            #expect(message == MacAgentServer.sweepNeedsRoot)
        }
    }
}

/// The sweep counts what's left through the kernel's process table, not by trusting `kill`.
@Test func theProcessTableCountsAUsersLiveProcesses() throws {
    let mine = try #require(MacProcessTable.liveProcessCount(uid: getuid()))
    #expect(mine >= 1)  // this test process, at least
    #expect(MacProcessTable.liveProcessCount(uid: 4_242_424) == 0)
}

@Test func aChildIsListedWhileAliveAndNotAsAZombie() throws {
    var pid: pid_t = 0
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
    defer { for pointer in argv { free(pointer) } }
    #expect(posix_spawn(&pid, "/bin/sleep", nil, nil, &argv, environ) == 0)
    #expect(MacProcessTable.livePids(uid: getuid())?.contains(pid) == true)
    kill(pid, SIGKILL)
    usleep(200_000)  // dead, not yet reaped: a zombie can't act, so it doesn't count
    #expect(MacProcessTable.livePids(uid: getuid())?.contains(pid) == false)
    var status: Int32 = 0
    #expect(waitpid(pid, &status, 0) == pid)
}
