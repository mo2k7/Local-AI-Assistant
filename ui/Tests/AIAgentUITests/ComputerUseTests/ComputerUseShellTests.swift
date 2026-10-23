#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Task S7: computer use's run_shell runs in the chat shell's engine. Real
// /bin/bash under real sandbox-exec, in temp folders with a fake HOME (the
// fixture's only allowed root); never the owner's home, keychain or network.

/// A `ComputerUseShell` whose sessions are fixture `ShellSession`s; every
/// session it creates is kept so a test can look at an ended one.
final class FixtureShells: @unchecked Sendable {
    let fixture: ShellFixture
    private let lock = NSLock()
    private var made: [(id: String, session: ShellSession)] = []

    init() throws { fixture = try ShellFixture() }

    var sessions: [(id: String, session: ShellSession)] { lock.withLock { made } }

    func shell(graceSeconds: TimeInterval = 0.5,
               disclaim: @escaping DisclaimedSpawn.Disclaim = DisclaimedSpawn.systemDisclaim) -> ComputerUseShell {
        let fx = fixture
        return ComputerUseShell(makeSession: { [self] id, sandbox in
            let session = ShellSession(sessionId: id,
                                       allowedRoots: sandbox.allowedRoots.map { URL(fileURLWithPath: $0) },
                                       home: URL(fileURLWithPath: sandbox.home), path: sandbox.basePath,
                                       tempRoot: fx.tempRoot, graceSeconds: graceSeconds, disclaim: disclaim)
            lock.withLock { made.append((id, session)) }
            return session
        })
    }

    /// The act's `shell` object for this fixture: the fake home is the only root.
    var sandboxPayload: [String: Any] {
        ["allowed_roots": [fixture.home.path], "home": fixture.home.path, "base_path": ShellFixture.path]
    }

    var sandbox: ComputerUseShell.Sandbox { ComputerUseShell.Sandbox.parse(sandboxPayload)! }

    func cleanup() async {
        for entry in sessions { await entry.session.terminate() }
        fixture.cleanup()
    }
}

/// The computer-use shell's engine refuses `command` before running anything.
func computerShellRefuses(_ command: String) async throws -> Bool {
    let shells = try FixtureShells()
    let r = await shells.shell().run(LiveShellRun(command: command, sandbox: shells.sandbox, timeout: 5),
                                     isHalted: { false })
    await shells.cleanup()
    return r.error != nil && r.output == nil
}

private let fakeKey = "sk-proj-FaKe0123456789abcdefXYZFaKe0123456789abcdefXYZFa"

/// A run_shell act with the backend's `shell` sandbox (protocol C19).
private func shellAct(_ command: String, sandbox: [String: Any]?, expiresAtMs: Double = farFutureMs)
    -> sending [String: Any] {
    var payload: [String: Any] = ["op_id": "s7", "expires_at_ms": expiresAtMs, "perceive_id": 1,
                                  "action": ["type": "run_shell", "command": command]]
    if let sandbox { payload["shell"] = sandbox }
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@MainActor
private func executor(_ scene: FakeScene, _ shell: ComputerUseShell) -> LiveActionExecutor {
    var ex = scene.executor()
    ex.runShell = { run, isHalted in await shell.run(run, isHalted: isHalted) }
    return ex
}

private func output(_ r: [String: Any]) -> String? { r["output"] as? String }

private func cuFixture(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/computer_use/\(name)")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Suite(.serialized)
struct ComputerUseShellTests {
    // MARK: The executor's run_shell

    @Test @MainActor func runShellReturnsOutput() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let scene = FakeScene()
        let command = "printf 'hello\\n'; pwd; echo \"OPENAI_API_KEY=\(fakeKey)\""
        approveThroughOverlay(scene.latch, command, scope: .once)
        let r = await executor(scene, shell).perform(shellAct(command, sandbox: shells.sandboxPayload),
                                                     registry: scene.registry)
        #expect(ok(r), "\(errorText(r))")
        // The engine's model text: ONE redaction pass over the raw output (Ruling 62h).
        #expect(output(r) == "hello\n\(shells.fixture.home.path)\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n")
        #expect(!(output(r) ?? "").contains(fakeKey))
        #expect(r["after"] is NSNull)
        // It ran in the computer-use session's own shell, keyed by its id.
        #expect(shells.sessions.map(\.id) == [shell.currentSessionId])
        await shells.cleanup()
    }

    @Test @MainActor func runShellStillRequiresLatch() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let scene = FakeScene()
        let marker = shells.fixture.home.appendingPathComponent("ran")
        let command = "touch '\(marker.path)'"
        // Nothing approved, then a different command approved: refused, nothing runs,
        // no shell is even started, and the reply carries no output.
        for approve in [nil, "touch other"] as [String?] {
            if let approve { approveThroughOverlay(scene.latch, approve, scope: .task) }
            let r = await executor(scene, shell).perform(shellAct(command, sandbox: shells.sandboxPayload),
                                                         registry: scene.registry)
            #expect(!ok(r))
            #expect(errorText(r).contains("not approved"), "\(errorText(r))")
            #expect(r["output"] == nil)
        }
        #expect(!shell.hasSession && shells.sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        // Approved once: it runs once, and the approval is used up.
        approveThroughOverlay(scene.latch, command, scope: .once)
        let first = await executor(scene, shell).perform(shellAct(command, sandbox: shells.sandboxPayload),
                                                         registry: scene.registry)
        #expect(ok(first), "\(errorText(first))")
        #expect(FileManager.default.fileExists(atPath: marker.path))
        let again = await executor(scene, shell).perform(shellAct(command, sandbox: shells.sandboxPayload),
                                                         registry: scene.registry)
        #expect(!ok(again))
        await shells.cleanup()
    }

    @Test @MainActor func runShellWithoutAValidSandboxRunsNothing() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let marker = shells.fixture.home.appendingPathComponent("ran")
        let command = "touch '\(marker.path)'"
        let invalid: [[String: Any]?] = [
            nil,
            ["allowed_roots": ["relative/dir"], "home": shells.fixture.home.path, "base_path": "/usr/bin"],
            ["allowed_roots": [shells.fixture.home.path], "home": "~", "base_path": "/usr/bin"],
            ["allowed_roots": [shells.fixture.home.path], "home": shells.fixture.home.path, "base_path": ""],
            ["allowed_roots": shells.fixture.home.path, "home": shells.fixture.home.path, "base_path": "/usr/bin"],
        ]
        for sandbox in invalid {
            let scene = FakeScene()
            approveThroughOverlay(scene.latch, command, scope: .once)
            let r = await executor(scene, shell).perform(shellAct(command, sandbox: sandbox), registry: scene.registry)
            #expect(!ok(r))
            #expect(errorText(r) == ComputerUseShell.noSandboxError)
            #expect(r["output"] == nil)
        }
        #expect(!shell.hasSession)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        await shells.cleanup()
    }

    @Test @MainActor func failedCommandStillReturnsItsOutput() async throws {
        let shells = try FixtureShells()
        let scene = FakeScene()
        let command = "echo 'ls: nope: No such file or directory' >&2; exit 3"
        approveThroughOverlay(scene.latch, command, scope: .once)
        let r = await executor(scene, shells.shell()).perform(shellAct(command, sandbox: shells.sandboxPayload),
                                                              registry: scene.registry)
        #expect(!ok(r))
        #expect(errorText(r) == "The command exited with status 3.")
        #expect(output(r) == "ls: nope: No such file or directory\n")
        await shells.cleanup()
    }

    // MARK: The same sandbox as the chat shell

    @Test @MainActor func writesOnlyInsideTheAllowedRoots() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let inside = shells.fixture.home.appendingPathComponent("inside.txt")
        let outside = shells.fixture.outside.appendingPathComponent("outside.txt")
        let ok1 = await shell.run(LiveShellRun(command: "echo hi > '\(inside.path)'", sandbox: shells.sandbox,
                                               timeout: 20), isHalted: { false })
        #expect(ok1.error == nil, "\(ok1.error ?? "")")
        #expect(FileManager.default.fileExists(atPath: inside.path))
        let denied = await shell.run(LiveShellRun(command: "echo hi > '\(outside.path)'", sandbox: shells.sandbox,
                                                  timeout: 20), isHalted: { false })
        #expect(denied.error != nil)
        #expect((denied.output ?? "").contains("Operation not permitted"), "\(denied.output ?? "")")
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        await shells.cleanup()
    }

    @Test @MainActor func networkIsDenied() async throws {
        let shells = try FixtureShells()
        let listener = try LoopbackListener()
        defer { listener.close() }
        let r = await shells.shell().run(LiveShellRun(command: "/usr/bin/nc -z -G 2 127.0.0.1 \(listener.port)",
                                                      sandbox: shells.sandbox, timeout: 20), isHalted: { false })
        #expect(r.error != nil, "a sandboxed computer-use command reached the network")
        await shells.cleanup()
    }

    @Test @MainActor func cwdAndExportsCarryWithinTheSession() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let first = await shell.run(LiveShellRun(command: "cd sub && export FOO=bar", sandbox: shells.sandbox,
                                                 timeout: 20), isHalted: { false })
        #expect(first.error == nil, "\(first.error ?? "")")
        let second = await shell.run(LiveShellRun(command: "pwd; echo \"$FOO\"", sandbox: shells.sandbox,
                                                  timeout: 20), isHalted: { false })
        #expect(second.output == "\(shells.fixture.home.appendingPathComponent("sub").path)\nbar\n")
        #expect(shells.sessions.count == 1)
        // A new computer-use session starts fresh: home, nothing carried.
        await shell.endSession().value
        let fresh = await shell.run(LiveShellRun(command: "pwd; echo \"[$FOO]\"", sandbox: shells.sandbox,
                                                 timeout: 20), isHalted: { false })
        #expect(fresh.output == "\(shells.fixture.home.path)\n[]\n")
        #expect(shells.sessions.count == 2 && shells.sessions[0].id != shells.sessions[1].id)
        await shells.cleanup()
    }

    @Test @MainActor func controlCharactersAreRefusedByTheEngine() async throws {
        let shells = try FixtureShells()
        let r = await shells.shell().run(LiveShellRun(command: "echo hi\u{07}", sandbox: shells.sandbox,
                                                      timeout: 20), isHalted: { false })
        #expect(r.error == "The command contains control characters; nothing was run.")
        #expect(r.output == nil)
        await shells.cleanup()
    }

    // MARK: Session end, timeout, halt, cancellation

    @Test @MainActor func sessionEndTerminatesTheShellAndKillsItsJobs() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let pidFile = shells.fixture.home.appendingPathComponent("child.pid")
        let started = Date()
        let running = Task {
            await shell.run(LiveShellRun(command: "sleep 30 & echo $! > '\(pidFile.path)'; wait",
                                         sandbox: shells.sandbox, timeout: 60), isHalted: { false })
        }
        let child = try #require(await readPid(pidFile))
        let ended = try #require(shells.sessions.first)
        await shell.endSession().value
        let result = await running.value
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(result.error == "The command was stopped.")
        #expect(await processGone(child), "job \(child) survived the session end")
        #expect(!shell.hasSession)
        // The ended session refuses anything more; the next run gets a new session.
        let (late, _) = await ended.session.exec("echo late")
        #expect(late.refused == "The shell session has ended.")
        #expect(shell.currentSessionId != ended.id)
        await shells.cleanup()
    }

    @Test @MainActor func agentStopEndsTheComputerUseShell() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let scene = FakeScene()
        let agent = ComputerUseAgent(ipc: FakeLiveIPC(), provider: fakeAgentProvider(), executor: executor(scene, shell),
                                     registry: scene.registry, latch: scene.latch, computerShell: shell,
                                     startHalted: false)
        agent.uiSink = RecordingUISink()
        let first = await shell.run(LiveShellRun(command: "true", sandbox: shells.sandbox, timeout: 20),
                                    isHalted: { false })
        #expect(first.error == nil)
        let id = shell.currentSessionId
        #expect(shell.hasSession)
        agent.sendControl("stop")
        #expect(!shell.hasSession && shell.currentSessionId != id)
        // Every other way a session ends does the same.
        for end in ["done", "error", "state"] {
            _ = await shell.run(LiveShellRun(command: "true", sandbox: shells.sandbox, timeout: 20),
                                isHalted: { false })
            #expect(shell.hasSession)
            agent.handle(event("ui", end == "state" ? ["kind": "state", "state": "stopped"] : ["kind": end]))
            #expect(!shell.hasSession, "\(end)")
        }
        _ = await shell.run(LiveShellRun(command: "true", sandbox: shells.sandbox, timeout: 20), isHalted: { false })
        agent.killSwitch()
        #expect(!shell.hasSession)
        _ = await shell.run(LiveShellRun(command: "true", sandbox: shells.sandbox, timeout: 20), isHalted: { false })
        agent.backendDisconnected()
        #expect(!shell.hasSession)
        await shells.cleanup()
    }

    @Test @MainActor func timeoutKillsTheProcessGroup() async throws {
        let shells = try FixtureShells()
        let pidFile = shells.fixture.home.appendingPathComponent("child.pid")
        let r = await shells.shell().run(LiveShellRun(command: "sleep 30 & echo $! > '\(pidFile.path)'; wait",
                                                      sandbox: shells.sandbox, timeout: 1), isHalted: { false })
        #expect(r.error == "The command did not finish within 1 seconds and was stopped.")
        let child = try #require(await readPid(pidFile))
        #expect(await processGone(child), "child \(child) survived the timeout")
        await shells.cleanup()
    }

    @Test @MainActor func haltStopsARunningCommand() async throws {
        let shells = try FixtureShells()
        let pidFile = shells.fixture.home.appendingPathComponent("child.pid")
        let halt = LiveHalt()
        let started = Date()
        let running = Task {
            await shells.shell().run(LiveShellRun(command: "sleep 30 & echo $! > '\(pidFile.path)'; wait",
                                                  sandbox: shells.sandbox, timeout: 60), isHalted: { halt.isHalted })
        }
        let child = try #require(await readPid(pidFile))
        halt.halt()
        let r = await running.value
        #expect(r.error == "The command was stopped.")
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(await processGone(child))
        await shells.cleanup()
    }

    @Test @MainActor func cancellationKillsTheProcessGroup() async throws {
        let shells = try FixtureShells()
        let pidFile = shells.fixture.home.appendingPathComponent("child.pid")
        let running = Task {
            await shells.shell().run(LiveShellRun(command: "sleep 30 & echo $! > '\(pidFile.path)'; wait",
                                                  sandbox: shells.sandbox, timeout: 60), isHalted: { false })
        }
        let child = try #require(await readPid(pidFile))
        running.cancel()
        let r = await running.value
        #expect(r.error == "The command was stopped.")
        #expect(await processGone(child))
        await shells.cleanup()
    }

    @Test @MainActor func haltedBeforeStartRunsNothing() async throws {
        let shells = try FixtureShells()
        let shell = shells.shell()
        let r = await shell.run(LiveShellRun(command: "true", sandbox: shells.sandbox, timeout: 20), isHalted: { true })
        #expect(r == .failed(ComputerUseShell.stoppedBeforeStartError))
        #expect(!shell.hasSession)
        await shells.cleanup()
    }

    /// Ruling 111 with the real engine: a command never outlives its act.
    @Test @MainActor func shellKilledAtActExpiry() async throws {
        let shells = try FixtureShells()
        let scene = FakeScene()
        let marker = shells.fixture.home.appendingPathComponent("r111")
        let command = "sleep 20; touch '\(marker.path)'"
        approveThroughOverlay(scene.latch, command, scope: .once)
        let expiry = Date().timeIntervalSince1970 * 1000 + 1_500
        let started = Date()
        let r = await executor(scene, shells.shell()).perform(
            shellAct(command, sandbox: shells.sandboxPayload, expiresAtMs: expiry), registry: scene.registry)
        let elapsed = Date().timeIntervalSince(started)
        #expect(!ok(r))
        #expect(elapsed < 6, "ran \(elapsed) s — the command outlived its act")
        #expect(errorText(r) == LiveActionExecutor.shellExpiredError, "\(errorText(r))")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        await shells.cleanup()
    }

    // MARK: Ruling 99: no inherited TCC grants

    @Test @MainActor func refusedWhenDisclaimUnavailable() async throws {
        let shells = try FixtureShells()
        let marker = shells.fixture.home.appendingPathComponent("ran")
        for failing: Int32 in [-1, 1, 22] {
            let r = await shells.shell(disclaim: { _ in failing }).run(
                LiveShellRun(command: "touch '\(marker.path)'", sandbox: shells.sandbox, timeout: 20),
                isHalted: { false })
            #expect(r.error == ShellRunner.disclaimUnavailableError, "\(failing): \(r.error ?? "nil")")
            #expect(r.output == nil)
            #expect(!FileManager.default.fileExists(atPath: marker.path), "spawned without the disclaim")
        }
        await shells.cleanup()
    }

    @Test @MainActor func disclaimHappensBeforeSpawn() async throws {
        let shells = try FixtureShells()
        let marker = shells.fixture.home.appendingPathComponent("ran")
        let log = Calls()
        let r = await shells.shell(disclaim: { attrs in
            log.add("disclaim(spawned:\(FileManager.default.fileExists(atPath: marker.path)))")
            return ShellRunner.systemDisclaim(&attrs)
        }).run(LiveShellRun(command: "touch '\(marker.path)'", sandbox: shells.sandbox, timeout: 20),
               isHalted: { false })
        #expect(r.error == nil, "\(r.error ?? "")")
        #expect(log.all.first == "disclaim(spawned:false)")
        #expect(FileManager.default.fileExists(atPath: marker.path))
        await shells.cleanup()
    }

    // MARK: Outcome wording

    @Test func outcomeMapsEveryEnding() {
        func result(exit: Int32? = nil, timedOut: Bool = false, stopped: Bool = false, refused: String? = nil,
                    hint: String? = nil) -> ShellRunResult {
            ShellRunResult(exitCode: exit, durationMs: 1, cwd: "/", timedOut: timedOut, stopped: stopped,
                           refused: refused, truncatedBytes: 0, hint: hint, modelOutput: "out\n")
        }
        #expect(ComputerUseShell.outcome(result(exit: 0), timeout: 60) == LiveShellOutcome(error: nil, output: "out\n"))
        #expect(ComputerUseShell.outcome(result(exit: 2, hint: "Try pgrep."), timeout: 60)
                == .failed("The command exited with status 2. Try pgrep.", output: "out\n"))
        #expect(ComputerUseShell.outcome(result(timedOut: true), timeout: 60)
                == .failed("The command did not finish within 60 seconds and was stopped.", output: "out\n"))
        #expect(ComputerUseShell.outcome(result(stopped: true), timeout: 60)
                == .failed("The command was stopped.", output: "out\n"))
        #expect(ComputerUseShell.outcome(result(refused: ShellSession.promptRefusal), timeout: 60)
                == .failed(ComputerUseShell.promptError, output: "out\n"))
        #expect(ComputerUseShell.outcome(result(refused: "The shell session has ended."), timeout: 60)
                == .failed("The shell session has ended."))
        #expect(ComputerUseShell.outcome(result(), timeout: 60)
                == .failed("The command was terminated by a signal.", output: "out\n"))
    }

    @Test func nonShellActsCarryNoOutput() throws {
        let okKeys = Set(try cuFixture("act_result_ok.json").keys)
        let r = LiveActionExecutor.result("op", .done(.neutral), used: "ax")
        #expect(r["output"] == nil && Set(r.keys).isSubset(of: okKeys))
        let shellKeys = Set(try cuFixture("act_result_run_shell.json").keys)
        let s = LiveActionExecutor.result("op", .done(.neutral), used: "ax", output: "x")
        #expect(Set(s.keys) == shellKeys)
    }
}
#endif
