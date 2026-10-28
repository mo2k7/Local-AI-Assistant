#if os(macOS)
import Combine
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Task S4b: the app side of the shell protocol (docs/shell-protocol.md).
// A real IPCClient talks over a real WebSocket to an in-process fake backend;
// every command runs in a real ShellSession (bash under sandbox-exec) in temp
// folders with a fake HOME. Nothing touches the owner's dotfiles or Keychain,
// and no app is launched.

/// One connected app ↔ fake backend pair.
@MainActor
final class ShellBridgeHarness {
    let fx: ShellFixture
    let backend: FakeShellBackend
    let url: String
    let client: IPCClient
    let shell: ShellState
    let handler: ShellIPCHandler

    init(privilegedProgram: String = "/usr/bin/sudo", graceSeconds: TimeInterval = 1,
         backendFeatures: [String] = FakeShellBackend.features,
         engine: ((ShellIPCHandler.SessionConfig) -> any ShellEngineSession)? = nil) async throws {
        let fx = try ShellFixture()
        self.fx = fx
        backend = try FakeShellBackend(features: backendFeatures)
        url = try await backend.start()
        client = IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout)
        client.configureAuthToken("test-token")
        shell = ShellState(stopRetryDelay: 60)
        let tempRoot = fx.tempRoot
        let make: (ShellIPCHandler.SessionConfig) -> any ShellEngineSession = engine ?? { config in
            ShellSession(sessionId: config.sessionId, allowedRoots: config.allowedRoots.map { URL(fileURLWithPath: $0) },
                         home: URL(fileURLWithPath: config.home), path: config.basePath,
                         hardDeniedWrites: config.hardDeniedWrites.map { URL(fileURLWithPath: $0) },
                         writeRoots: config.writeRoots?.map { URL(fileURLWithPath: $0) }, tempRoot: tempRoot,
                         graceSeconds: graceSeconds, privilegedProgram: privilegedProgram)
        }
        handler = ShellIPCHandler(ipc: client, state: shell, makeSession: make, jobsPollInterval: 0.2)
        handler.bindConnection(client.$isConnected.eraseToAnyPublisher())
        let shell = self.shell
        client.onSystemEvent = { event in _ = AppState.routeShellEvent(event, to: shell) }
        try await client.connect(toWebSocketURL: url)
    }

    func close() async {
        handler.connectionLost()
        client.disconnect()
        backend.stop()
        _ = await eventually(20) { self.handler.isIdle }
        fx.cleanup()
    }

    var home: String { fx.home.path }

    func run(_ runId: String, _ command: String, session: String = "chat-1", timeout: Int = 20,
             background: Bool = false, extraWritePaths: [String] = [], network: Bool = false,
             privilegedArgv: [String] = [], privileged: Bool? = nil, env: [String: Any] = [:],
             overrides: [String: Any] = [:]) {
        var payload: [String: Any] = [
            "run_id": runId, "session_id": session, "command": command, "timeout_s": timeout,
            "background": background, "extra_write_paths": extraWritePaths, "allow_network": network,
            "allow_open": false, "privileged": privileged ?? !privilegedArgv.isEmpty,
            "privileged_argv": privilegedArgv, "env_overrides": env, "base_path": ShellFixture.path,
            "allowed_roots": [home], "home": home, "cwd": home,
            "hard_denied_writes": [fx.outside.appendingPathComponent("backend").path],
        ]
        for (key, value) in overrides { payload[key] = value }
        backend.sendShell("run", payload)
    }

    /// Waits for the run's `shell.done` and returns its params, through the fake's explicit
    /// gate (`awaitDone`). It used to poll on the main actor against a wall-clock deadline: in
    /// the full suite, render tests keep the shared main actor busy, and two of these runs
    /// (changedWriteRootsStartAFreshSession, theBridgeHandsTheSandboxTheRunsWriteRoots) failed
    /// together at 136.69 s alongside ~20 tests finishing in the same instant (191.37 s in the
    /// next landing): the poll's deadline passed while the run's own main-actor steps were still
    /// queued. The gate resumes the moment the done arrives; 300 s is only a safety net, longer
    /// than the whole suite takes (~190 s), so a green run never depends on it.
    func done(_ runId: String, within seconds: Double = 300) async throws -> [String: Any] {
        let arrived = await backend.awaitDone(runId: runId, within: seconds)
        try #require(arrived, "no shell.done for \(runId)")
        return backend.dones(runId: runId)[0].params
    }

    /// The latest `shell.jobs` for a session.
    func lastJobs(_ session: String = "chat-1") -> [[String: Any]]? {
        backend.requests("shell.jobs").last { $0.params["session_id"] as? String == session }?
            .params["jobs"] as? [[String: Any]]
    }

    /// Ruling 82f: the last list names no running job (an ended one is listed once with
    /// `running: false` and its exit code).
    func noRunningJobs(_ session: String = "chat-1") -> Bool {
        guard let jobs = lastJobs(session) else { return false }
        return jobs.allSatisfy { $0["running"] as? Bool == false }
    }
}

/// Runs `body` against a fresh harness and always closes it.
@MainActor
func withBridge(privilegedProgram: String = "/usr/bin/sudo",
                engine: ((ShellIPCHandler.SessionConfig) -> any ShellEngineSession)? = nil,
                _ body: (ShellBridgeHarness) async throws -> Void) async throws {
    let h = try await ShellBridgeHarness(privilegedProgram: privilegedProgram, engine: engine)
    do {
        try await body(h)
    } catch {
        await h.close()
        throw error
    }
    await h.close()
}

private let fakeToken = "ghp_" + "FaKe0123456789abcdefXYZFaKe012345678"

@Suite(.serialized) @MainActor
struct ShellIPCHandlerTests {
    @Test @MainActor func backendInstallProtectionFeaturesFollowAuthenticatedConnection() async throws {
        #expect(!IPCClient(rpcTimeout: FakeShellBackend.rpcTimeout).supports("shell.install_protection.v1"))
        let h = try await ShellBridgeHarness()
        #expect(h.client.supports("shell.install_protection.v1"))
        await h.close()
        #expect(h.client.backendFeatures.isEmpty)
        #expect(!h.client.supports("shell.install_protection.v1"))
    }

    @Test @MainActor func backendInstallProtectionDisablesShellOnOlderBackend() async throws {
        let h = try await ShellBridgeHarness(
            backendFeatures: FakeShellBackend.features.filter { $0 != "shell.install_protection.v1" })
        do {
            let manifest = DeviceBridgeManifest(deviceId: "fixture", platform: "macOS", deviceName: "Fixture",
                                                appVersion: "test", capabilities: [.screenCapture], supportedTools: [])
            _ = try await h.client.registerDevice(manifest,
                capabilities: ["screen_capture", "shell", "shell.install_protection.v1", "shell.sudo_touch_id"])
            let sent = try #require(h.backend.requests("device.register").last?.params["capabilities"] as? [String])
            #expect(sent == ["screen_capture"])
        } catch {
            await h.close()
            throw error
        }
        await h.close()
    }

    @Test @MainActor func backendInstallProtectionPreventsMovingItsAncestor() async throws {
        try await withBridge { h in
            let parent = h.fx.home.appendingPathComponent("developer", isDirectory: true)
            let install = parent.appendingPathComponent("backend", isDirectory: true)
            try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
            h.run("move-install-parent", "mv '\(parent.path)' '\(h.home)/renamed'",
                  overrides: ["hard_denied_writes": [install.path]])
            let done = try await h.done("move-install-parent")
            #expect(done["exit_code"] as? Int != 0)
            #expect(FileManager.default.fileExists(atPath: install.path))
        }
    }

    @Test @MainActor func backendInstallProtectionRefusesMissingOrInvalidPolicy() async throws {
        try await withBridge { h in
            let marker = h.fx.home.appendingPathComponent("must-not-run")
            let invalid: [Any] = [NSNull(), [], ["relative"], ["/"], ["/tmp/bad\0path"], 4,
                                  Array(repeating: "/fixture/backend", count: 33),
                                  ["/" + String(repeating: "a", count: 4096)]]
            for (index, value) in invalid.enumerated() {
                let id = "invalid-install-policy-\(index)"
                h.run(id, "touch '\(marker.path)'", overrides: ["hard_denied_writes": value])
                let done = try await h.done(id)
                #expect(done["refused"] is String)
                #expect(!FileManager.default.fileExists(atPath: marker.path))
            }
            let missing: [String: Any] = ["run_id": "missing-policy", "session_id": "chat", "command": "pwd",
                                         "allowed_roots": [h.home], "home": h.home, "base_path": ShellFixture.path,
                                         "timeout_s": 5]
            if case .success = ShellRunPayload.parse(missing) {
                Issue.record("A run without backend install protection was accepted")
            }
        }
    }

    @Test @MainActor func backendInstallProtectionSurvivesExplicitWriteGrant() async throws {
        try await withBridge { h in
            let install = h.fx.home.appendingPathComponent("developer/backend", isDirectory: true)
            let environment = h.fx.home.appendingPathComponent("environments/python", isDirectory: true)
            for folder in [install, environment] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try "original".write(to: folder.appendingPathComponent("code.py"), atomically: true, encoding: .utf8)
            }
            for (index, folder) in [install, environment].enumerated() {
                let id = "blocked-install-\(index)"
                h.run(id, "printf altered > '\(folder.path)/code.py'",
                      extraWritePaths: [folder.path],
                      overrides: ["hard_denied_writes": [install.path, environment.path]])
                let done = try await h.done(id)
                #expect(done["exit_code"] as? Int != 0)
                #expect(try String(contentsOf: folder.appendingPathComponent("code.py"), encoding: .utf8) == "original")
            }
            h.run("ordinary-write", "printf allowed > '\(h.home)/ordinary.txt'",
                  overrides: ["hard_denied_writes": [install.path, environment.path]])
            let allowed = try await h.done("ordinary-write")
            #expect(allowed["exit_code"] as? Int == 0)
        }
    }


    // MARK: run → output chunks (increasing seq) → exactly one done

    @Test func runStreamsOutputThenSendsExactlyOneDone() async throws {
        try await withBridge { h in
            h.run("r1", "printf 'one\\n'; sleep 0.3; printf 'two\\n'; exit 3")
            let done = try await h.done("r1")
            #expect(done["exit_code"] as? Int == 3)
            #expect(done["output"] as? String == "one\ntwo\n")
            #expect(done["output_truncated_bytes"] as? Int == 0)
            #expect(done["truncated_bytes"] as? Int == 0)
            #expect(done["path"] as? String == ShellFixture.path)
            #expect(done["cwd"] as? String == h.home)
            #expect(done["timed_out"] as? Bool == false)
            #expect(done["stopped"] as? Bool == false)
            #expect(done["refused"] is NSNull)
            #expect((done["duration_ms"] as? Int ?? -1) >= 300)
            #expect(done["background_pid"] == nil)
            // The stream: every chunk names the run, seq strictly increases, text in order.
            let outputs = h.backend.outputs(runId: "r1")
            #expect(!outputs.isEmpty)
            let seqs = outputs.compactMap { $0.params["seq"] as? Int }
            #expect(seqs.count == outputs.count)
            #expect(seqs == seqs.sorted() && Set(seqs).count == seqs.count && (seqs.first ?? -1) >= 0)
            #expect(h.backend.streamedText(runId: "r1") == "one\ntwo\n")
            // Every chunk arrived before the done.
            let order = h.backend.allRequests.filter { $0.params["run_id"] as? String == "r1" }.map(\.method)
            #expect(order.last == "shell.done")
            // Exactly one done, even a while later.
            try await Task.sleep(nanoseconds: 400_000_000)
            #expect(h.backend.dones(runId: "r1").count == 1)
            // The drawer saw the run start, its output and its end.
            let run = try #require(h.shell.run(id: "r1"))
            #expect(run.output == "one\ntwo\n")
            #expect(run.phase == .finished(ShellRunOutcome(exitCode: 3, durationMs: done["duration_ms"] as! Int,
                                                           cwd: h.home, timedOut: false, stopped: false,
                                                           refused: nil, truncatedBytes: 0)))
        }
    }

    @Test func aRepeatedRunIdIsNeverRunTwice() async throws {
        try await withBridge { h in
            h.run("r1", "echo x >> count.txt")
            _ = try await h.done("r1")
            h.run("r1", "echo x >> count.txt")
            h.run("r2", "true")
            _ = try await h.done("r2")
            #expect(h.backend.dones(runId: "r1").count == 1)
            let count = try String(contentsOf: h.fx.home.appendingPathComponent("count.txt"), encoding: .utf8)
            #expect(count == "x\n")
        }
    }

    // MARK: cwd / PATH carried and reported in every done

    @Test func everyDoneCarriesTheSessionsNextPath() async throws {
        try await withBridge { h in
            try FileManager.default.createDirectory(at: h.fx.home.appendingPathComponent("tools"),
                                                    withIntermediateDirectories: true)
            h.run("p1", "cd sub && export PATH=\"\(h.home)/tools:$PATH\"")
            let first = try await h.done("p1")
            let carried = "\(h.home)/tools:\(ShellFixture.path)"
            #expect(first["path"] as? String == carried)
            #expect(first["cwd"] as? String == "\(h.home)/sub")
            // A refused run (control character) still reports the session's PATH and cwd.
            h.run("p2", "echo \u{07}bell")
            let refused = try await h.done("p2")
            #expect(refused["refused"] as? String != nil)
            #expect(refused["exit_code"] is NSNull)
            #expect(refused["output"] as? String == "")
            #expect(refused["path"] as? String == carried)
            #expect(refused["cwd"] as? String == "\(h.home)/sub")
            // A run refused by the bridge before the engine (bad payload) too.
            h.run("p3", "ls", overrides: ["timeout_s": "soon"])
            let bad = try await h.done("p3")
            #expect(bad["refused"] as? String != nil)
            #expect(bad["path"] as? String == carried)
            // And a timed-out run.
            h.run("p4", "sleep 10", timeout: 1)
            let timedOut = try await h.done("p4")
            #expect(timedOut["timed_out"] as? Bool == true)
            #expect(timedOut["path"] as? String == carried)
            // The next command really uses that PATH.
            h.run("p5", "printf '%s' \"$PATH\"")
            #expect(try await h.done("p5")["output"] as? String == carried)
        }
    }

    @Test func aSessionWithoutStateReportsTheBasePath() async throws {
        try await withBridge { h in
            h.run("b1", "ls", overrides: ["allowed_roots": ["relative/root"]])
            let done = try await h.done("b1")
            #expect(done["refused"] as? String != nil)
            #expect(done["path"] as? String == ShellFixture.path)
            #expect(h.handler.sessionCount == 0)
        }
    }

    // MARK: env_overrides

    @Test func everyEnvOverrideAppliesToThatRunOnly() async throws {
        try await withBridge { h in
            let hardening = ["GIT_NO_LAZY_FETCH": "1", "GIT_LITERAL_PATHSPECS": "0", "GIT_GLOB_PATHSPECS": "0",
                             "GIT_NOGLOB_PATHSPECS": "0"]
            h.run("e1", "printf '%s|%s|%s|%s' \"$GIT_LITERAL_PATHSPECS\" \"$GIT_GLOB_PATHSPECS\" "
                  + "\"$GIT_NOGLOB_PATHSPECS\" \"$GIT_NO_LAZY_FETCH\"", env: hardening)
            let e1 = try await h.done("e1")
            #expect(e1["output"] as? String == "0|0|0|1")
            h.run("e2", "printf '%s|%s|%s' \"$GIT_LITERAL_PATHSPECS\" \"$GIT_GLOB_PATHSPECS\" \"$GIT_NOGLOB_PATHSPECS\"")
            let e2 = try await h.done("e2")
            #expect(e2["output"] as? String == "||")
        }
    }

    /// M-3: only the backend's git hardening keys, with short single-line values;
    /// anything else refuses the run (fail closed) and nothing runs.
    @Test func envOverridesOutsideTheHardeningSetAreRefused() async throws {
        try await withBridge { h in
            let cases: [[String: Any]] = [
                ["AIA_TEST": "1"], ["PATH": "/tmp/evil"], ["BASH_ENV": "/tmp/x"], ["HOME": "/"],
                ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"], ["GIT_CONFIG_COUNT": "0"],
                ["GIT_LITERAL_PATHSPECS": "0\nX=1"], ["GIT_LITERAL_PATHSPECS": "a\rb"],
                ["GIT_LITERAL_PATHSPECS": "a\u{0}b"], ["GIT_LITERAL_PATHSPECS": String(repeating: "0", count: 4097)],
                ["GIT_LITERAL_PATHSPECS": 0], ["A=B": "1"], ["": "x"],
            ]
            for (index, env) in cases.enumerated() {
                let runId = "e-bad-\(index)"
                h.run(runId, "touch ran-\(index).txt", env: env)
                let done = try await h.done(runId)
                let refused = done["refused"] as? String ?? ""
                #expect(refused.contains("git hardening"), "\(env.keys)")
                #expect(done["exit_code"] is NSNull)
                #expect(!FileManager.default.fileExists(atPath: "\(h.home)/ran-\(index).txt"), "\(env.keys)")
            }
            // At the size limit is fine.
            h.run("e-max", "printf '%s' \"${#GIT_LITERAL_PATHSPECS}\"",
                  env: ["GIT_LITERAL_PATHSPECS": String(repeating: "0", count: 4096)])
            #expect(try await h.done("e-max")["output"] as? String == "4096")
        }
    }

    /// The allowlist is exactly the backend's git hardening plus bound proxy keys.
    @Test func envOverrideAllowlistMatchesTheBackend() throws {
        let classifier = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agent_host/adapters/tools/shell/classifier.py")
        let source = try String(contentsOf: classifier, encoding: .utf8)
        let start = try #require(source.range(of: "_GIT_HARDENING_ENV = {"))
        let body = try #require(source[start.upperBound...].split(separator: "}", maxSplits: 1).first)
        let regex = try NSRegularExpression(pattern: "\"([A-Z_]+)\"\\s*:")
        let text = String(body)
        let keys = Set(regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        })
        #expect(!keys.isEmpty)
        let proxySource = try String(contentsOf: classifier.deletingLastPathComponent()
            .appendingPathComponent("egress_proxy.py"), encoding: .utf8)
        let proxyStart = try #require(proxySource.range(of: "PROXY_ENV_KEYS = ("))
        let proxyBody = try #require(proxySource[proxyStart.upperBound...].split(separator: ")", maxSplits: 1).first)
        let proxyText = String(proxyBody)
        let proxyRegex = try NSRegularExpression(pattern: "\"([A-Za-z_]+)\"")
        let proxyKeys = Set(proxyRegex.matches(in: proxyText, range: NSRange(proxyText.startIndex..., in: proxyText)).compactMap {
            Range($0.range(at: 1), in: proxyText).map { String(proxyText[$0]) }
        })
        #expect(proxyKeys == ShellNetworkScope.keys)
        #expect(keys.union(proxyKeys) == ShellRunPayload.allowedEnvOverrides)
    }

    // MARK: Background jobs → shell.jobs; stop kills the job

    @Test func backgroundJobIsReportedAndStopKillsIt() async throws {
        try await withBridge { h in
            h.run("bg1", "sleep 30", background: true)
            let done = try await h.done("bg1")
            #expect(done["exit_code"] is NSNull)
            let pid = try #require(done["background_pid"] as? Int)
            let logPath = try #require(done["log_path"] as? String)
            #expect(logPath.hasPrefix(h.fx.tempRoot.path))
            #expect(done["path"] as? String == ShellFixture.path)
            #expect(kill(pid_t(pid), 0) == 0)
            // shell.jobs lists it as running, after the done.
            #expect(await eventually { (h.lastJobs()?.count ?? 0) == 1 })
            let job = try #require(h.lastJobs()?.first)
            #expect(job["run_id"] as? String == "bg1")
            #expect(job["running"] as? Bool == true)
            let methods = h.backend.allRequests.map(\.method)
            #expect(methods.firstIndex(of: "shell.done")! < methods.firstIndex(of: "shell.jobs")!)
            #expect(h.shell.jobs.map(\.runId) == ["bg1"])
            // The backend stops it: the job dies, the list empties, no second done.
            h.backend.sendShell("stop", ["run_id": "bg1", "session_id": "chat-1"])
            #expect(await processGone(pid_t(pid)))
            #expect(await eventually { h.noRunningJobs() })
            #expect(await eventually { h.shell.jobs.isEmpty })
            if case .finished(let outcome) = h.shell.run(id: "bg1")?.phase {
                #expect(outcome.stopped && (outcome.signal == SIGTERM || outcome.signal == SIGKILL))
                let item = TerminalCommandItem(run: try #require(h.shell.run(id: "bg1")))
                #expect(item.status == .stopped)
                #expect(TerminalStatusText(item, now: Date()).pill.contains("signal"))
            } else { Issue.record("Stopped service row still running") }
            #expect(h.backend.dones(runId: "bg1").count == 1)
        }
    }

    /// Ruling 82e: shell.done carries the names (never values) of the carried variables.
    @Test func doneCarriesTheCarriedVariableNames() async throws {
        try await withBridge { h in
            h.run("cv1", "export DATABASE_URL=postgres://pw@h/db")
            _ = try await h.done("cv1")
            h.run("cv2", "true")
            let done = try await h.done("cv2")
            let carried = done["carried"] as? [String] ?? []
            #expect(carried.contains("DATABASE_URL"), "\(carried)")
            #expect(!carried.joined().contains("pw@"))
        }
    }

    @Test func aJobThatExitsOnItsOwnLeavesTheList() async throws {
        try await withBridge { h in
            h.run("bg2", "sleep 1; exit 4", background: true)
            _ = try await h.done("bg2")
            #expect(h.shell.run(id: "bg2")?.isRunning == true)
            #expect(await eventually { (h.lastJobs()?.count ?? 0) == 1 })
            #expect(await eventually(10) { h.noRunningJobs() })
            // Ruling 82f: the ended job is reported once with its exit code.
            let ended = h.backend.requests("shell.jobs").flatMap { $0.params["jobs"] as? [[String: Any]] ?? [] }
                .first { $0["running"] as? Bool == false }
            #expect(ended?["run_id"] as? String == "bg2" && ended?["exit_code"] as? Int == 4, "\(String(describing: ended))")
            #expect(await eventually { h.shell.jobs.isEmpty })
            if case .finished(let outcome) = h.shell.run(id: "bg2")?.phase {
                #expect(outcome.exitCode == 4)
            } else { Issue.record("Background row never received its actual exit") }
        }
    }

    // MARK: Stop

    @Test func backendStopEndsTheRunOnceAndKillsTheProcess() async throws {
        try await withBridge { h in
            h.run("s1", "sleep 30 & echo $! > child.pid; wait")
            let pidFile = h.fx.home.appendingPathComponent("child.pid")
            let child = try #require(await readPid(pidFile))
            h.backend.sendShell("stop", ["run_id": "s1", "session_id": "chat-1"])
            let done = try await h.done("s1")
            #expect(done["stopped"] as? Bool == true)
            #expect(done["exit_code"] is NSNull)
            #expect(done["path"] as? String == ShellFixture.path)
            #expect(await processGone(child))
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(h.backend.dones(runId: "s1").count == 1)
            // The session stays usable.
            h.run("s2", "echo ok")
            #expect(try await h.done("s2")["output"] as? String == "ok\n")
        }
    }

    @Test func theDoneGateOpensOnArrivalAndClosesOnTimeoutOrStop() async throws {
        try await withBridge { h in
            h.run("g1", "true")
            #expect(await h.backend.awaitDone(runId: "g1", within: 300))
            #expect(await h.backend.awaitDone(runId: "g1", within: 0.1))  // already here
            #expect(await h.backend.awaitDone(runId: "never", within: 0.2) == false)
        }
        let backend = try FakeShellBackend()
        _ = try await backend.start()
        async let pending = backend.awaitDone(runId: "x", within: 300)
        try await Task.sleep(nanoseconds: 200_000_000)
        backend.stop()
        #expect(await pending == false)
    }

    @Test func aStopThatArrivesWithTheRunStillStopsIt() async throws {
        try await withBridge { h in
            h.run("s3", "sleep 30")
            h.backend.sendShell("stop", ["run_id": "s3", "session_id": "chat-1"])
            let done = try await h.done("s3")  // fast: duration_ms below
            #expect(done["stopped"] as? Bool == true)
            #expect((done["duration_ms"] as? Int ?? 99_999) < 9_000)
        }
    }

    @Test func ownerStopInTheDrawerStopsTheRunAndTellsTheBackend() async throws {
        try await withBridge { h in
            #expect(h.shell.canStop)
            h.run("o1", "sleep 30")
            #expect(await eventually { h.shell.run(id: "o1")?.isRunning == true })
            try await Task.sleep(nanoseconds: 300_000_000)
            h.shell.requestStop(runId: "o1")
            let done = try await h.done("o1")
            #expect(done["stopped"] as? Bool == true)
            let stops = h.backend.requests("shell.stop")
            #expect(stops.count == 1)
            #expect(stops.first?.params["run_id"] as? String == "o1")
            let methods = h.backend.allRequests.map(\.method)
            #expect(methods.firstIndex(of: "shell.stop")! < methods.firstIndex(of: "shell.done")!)
        }
    }

    @Test func ownerStopOfABackgroundJob() async throws {
        try await withBridge { h in
            h.run("bg3", "sleep 30", background: true)
            let pid = try #require(try await h.done("bg3")["background_pid"] as? Int)
            #expect(await eventually { h.shell.jobs.count == 1 })
            h.shell.requestStop(runId: "bg3")
            #expect(await processGone(pid_t(pid)))
            #expect(await eventually { h.noRunningJobs() })
            #expect(h.backend.requests("shell.stop").first?.params["run_id"] as? String == "bg3")
        }
    }

    // MARK: end / disconnect

    @Test func endTerminatesTheSessionAndItsJobs() async throws {
        try await withBridge { h in
            h.run("n1", "cd sub")
            #expect(try await h.done("n1")["cwd"] as? String == "\(h.home)/sub")
            h.run("n2", "sleep 30", background: true)
            let pid = try #require(try await h.done("n2")["background_pid"] as? Int)
            h.run("n3", "sleep 30", session: "chat-2")
            #expect(await eventually { h.handler.sessionCount == 2 })
            h.backend.sendShell("end", ["session_id": "chat-1"])
            #expect(await processGone(pid_t(pid)))
            #expect(await eventually { h.handler.sessionCount == 1 })
            #expect(await eventually { h.shell.jobs.isEmpty })
            // The other chat is untouched.
            #expect(h.shell.run(id: "n3")?.isRunning == true)
            // The chat starts fresh: home, base PATH.
            h.run("n4", "pwd")
            let fresh = try await h.done("n4")
            #expect(fresh["output"] as? String == "\(h.home)\n")
            #expect(fresh["path"] as? String == ShellFixture.path)
            h.backend.sendShell("stop", ["run_id": "n3", "session_id": "chat-2"])
            _ = try await h.done("n3")
        }
    }

    @Test func endStopsARunningCommandAndItsDoneIsSentOnce() async throws {
        try await withBridge { h in
            h.run("x1", "sleep 30 & echo $! > child.pid; wait")
            let child = try #require(await readPid(h.fx.home.appendingPathComponent("child.pid")))
            h.backend.sendShell("end", ["session_id": "chat-1"])
            let done = try await h.done("x1")
            #expect(done["stopped"] as? Bool == true)
            #expect(await processGone(child))
            #expect(await eventually { h.shell.run(id: "x1")?.isRunning == false })
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(h.backend.dones(runId: "x1").count == 1)
        }
    }

    @Test func losingTheBackendEndsEverySession() async throws {
        try await withBridge { h in
            h.run("d1", "sleep 30", background: true)
            let pid1 = try #require(try await h.done("d1")["background_pid"] as? Int)
            h.run("d2", "cd sub && sleep 30", session: "chat-2", background: true)
            let pid2 = try #require(try await h.done("d2")["background_pid"] as? Int)
            h.run("d3", "sleep 30 & echo $! > child.pid; wait", session: "chat-3")
            let child = try #require(await readPid(h.fx.home.appendingPathComponent("child.pid")))
            #expect(h.handler.sessionCount == 3)
            h.backend.dropConnections()
            #expect(await processGone(pid_t(pid1)))
            #expect(await processGone(pid_t(pid2)))
            #expect(await processGone(child))
            #expect(await eventually { h.handler.sessionCount == 0 })
            #expect(await eventually { h.shell.jobs.isEmpty && h.shell.run(id: "d3")?.isRunning == false })
            // Reconnect: both sides start fresh (cwd = home).
            let before = h.backend.dones(runId: "d3").count
            try await h.client.connect(toWebSocketURL: h.url)
            h.run("d4", "pwd", session: "chat-2")
            #expect(try await h.done("d4")["output"] as? String == "\(h.home)\n")
            // The run cut off by the disconnect never reports on the new connection.
            #expect(h.backend.dones(runId: "d3").count == before)
        }
    }

    // MARK: Privileged (sudo) argv — the test seam replaces /usr/bin/sudo with /bin/echo

    @Test func privilegedArgvIsExecutedDirectly() async throws {
        try await withBridge(privilegedProgram: "/bin/echo") { h in
            h.run("u1", "sudo -k whoami 'a b'", privilegedArgv: ["sudo", "-k", "whoami", "a b"])
            let done = try await h.done("u1")
            #expect(done["exit_code"] as? Int == 0)
            #expect(done["output"] as? String == "-k -- whoami a b\n")
            #expect(done["path"] as? String == ShellFixture.path)
        }
    }

    @Test func malformedPrivilegedRunsAreRefusedAndRunNothing() async throws {
        try await withBridge(privilegedProgram: "/bin/echo") { h in
            let cases: [(argv: [String], privileged: Bool?, extra: [String: Any])] = [
                (["sudo", "ls"], nil, [:]),                                   // no -k
                (["sudo", "-k"], nil, [:]),                                   // nothing to run
                (["/usr/bin/sudo", "-k", "ls"], nil, [:]),
                (["su", "-k", "ls"], nil, [:]),
                (["sudo", "-k", "ls", ";", "rm", "-rf", "/"], nil, [:]),      // a ';' element
                (["sudo", "-k", "ls;rm"], nil, [:]),
                (["sudo", "-k", "ls\nrm"], nil, [:]),                         // a newline element
                (["sudo", "-k", "ls", "a\rb"], nil, [:]),
                (["sudo", "-k", "echo", "$(id)"], nil, [:]),
                (["sudo", "-k", "echo", "a|b"], nil, [:]),
                (["sudo", "-k", "-u", "root", "ls"], nil, [:]),               // a sudo option
                (["sudo", "-k", "FOO=1", "ls"], nil, [:]),                    // an assignment
                ([], true, [:]),                                              // flag without argv
                (["sudo", "-k", "ls"], false, [:]),                           // argv without flag
                (["sudo", "-k", "ls"], nil, ["background": true]),
                (["sudo", "-k", "ls"], nil, ["env_overrides": ["X": "1"]]),
            ]
            for (index, c) in cases.enumerated() {
                let runId = "bad-\(index)"
                h.run(runId, "sudo -k ls", privilegedArgv: c.argv, privileged: c.privileged, overrides: c.extra)
                let done = try await h.done(runId)
                #expect(done["refused"] as? String != nil, "\(c.argv)")
                #expect(done["exit_code"] is NSNull, "\(c.argv)")
                #expect(done["output"] as? String == "", "\(c.argv)")
                #expect(h.backend.outputs(runId: runId).isEmpty, "\(c.argv)")
                #expect(done["path"] as? String == ShellFixture.path, "\(c.argv)")
            }
            #expect(h.backend.requests("shell.output").isEmpty)
        }
    }

    // MARK: Redaction: the model's text is ShellRunResult.modelOutput

    @Test func secretsAreMaskedInTheDoneOutputAndTheStream() async throws {
        try await withBridge { h in
            let half = String(fakeToken.prefix(12)), rest = String(fakeToken.dropFirst(12))
            h.run("k1", "printf 'token=%s%s\\nfine\\n' '\(half)' '\(rest)'")
            let done = try await h.done("k1")
            let output = try #require(done["output"] as? String)
            #expect(output.contains("[REDACTED:"))
            #expect(output.hasSuffix("fine\n"))
            #expect(!output.contains("FaKe0123456789abcdef"))
            #expect(!h.backend.streamedText(runId: "k1").contains("FaKe0123456789abcdef"))
        }
    }

    @Test func doneOutputIsTheModelTextNeverTheStream() async throws {
        // An engine whose drawer stream leaks a secret while its model text is clean:
        // `output` must be the model text.
        let engine = LeakyStreamEngine(stream: "deploy key \(fakeToken)\n",
                                       model: "deploy key [REDACTED:github_token]\n")
        try await withBridge(engine: { _ in engine }) { h in
            h.run("m1", "cat key.txt")
            let done = try await h.done("m1")
            #expect(done["output"] as? String == "deploy key [REDACTED:github_token]\n")
            #expect(done["output_truncated_bytes"] as? Int == 7)
            #expect(done["path"] as? String == "/engine/bin:/usr/bin")
            #expect(h.backend.streamedText(runId: "m1") == "deploy key \(fakeToken)\n")   // the stream is drawer-only
            #expect(engine.lastRequest?.command == "cat key.txt")
        }
    }

    @Test func modelCaptureContinuesPastTheDrawerCap() async throws {
        try await withBridge { h in
            h.run("t1", "yes aaaaaaaa | head -c 3000000")
            let done = try await h.done("t1")
            let truncated = try #require(done["output_truncated_bytes"] as? Int)
            #expect(truncated == 0)
            #expect(done["truncated_bytes"] as? Int == 0) // the drawer keeps rolling
            let output = try #require(done["output"] as? String)
            #expect(output.utf8.count == 3_000_000)
            #expect(done["output_has_gaps"] == nil)
        }
    }

    // MARK: Inputs the bridge refuses

    @Test func malformedRunsAreRefusedWithAReason() async throws {
        try await withBridge { h in
            let cases: [[String: Any]] = [
                ["session_id": ""],
                ["session_id": 5],
                ["home": "relative"],
                ["allowed_roots": "not-a-list"],
                ["write_roots": "not-a-list"],
                ["write_roots": ["relative/path"]],
                ["write_roots": [h.fx.outside.path]],          // never wider than allowed_roots
                ["write_roots": ["\(h.home)/../outside"]],
                ["extra_write_paths": ["relative/path"]],
                ["base_path": ""],
                ["timeout_s": 0],
                ["timeout_s": 1801],
                ["command": 7],
            ]
            for (index, overrides) in cases.enumerated() {
                let runId = "m-\(index)"
                h.run(runId, "touch made-\(index)", overrides: overrides)
                let done = try await h.done(runId)
                #expect(done["refused"] as? String != nil, "\(overrides)")
                #expect(!FileManager.default.fileExists(atPath: "\(h.home)/made-\(index)"), "\(overrides)")
                // A refusal with no usable base_path and no session leaves `path` out (M-4).
            #expect(done["path"] is String || overrides["base_path"] != nil, "\(overrides)")
            }
            // Without a run_id nothing can be answered, and nothing runs.
            h.backend.sendShell("run", ["session_id": "chat-1", "command": "touch nope", "home": h.home,
                                        "allowed_roots": [h.home], "base_path": ShellFixture.path])
            try await Task.sleep(nanoseconds: 500_000_000)
            #expect(!FileManager.default.fileExists(atPath: "\(h.home)/nope"))
        }
    }

    @Test func changedRootsStartAFreshSession() async throws {
        try await withBridge { h in
            h.run("c0", "sleep 30", background: true)
            let pid = try #require(try await h.done("c0")["background_pid"] as? Int)
            #expect(await eventually { h.lastJobs()?.count == 1 })
            h.run("c1", "cd sub")
            _ = try await h.done("c1")
            // The owner's allowed folders changed: the old sandbox must not live on.
            // The backend classified this command at home, the fresh session's start.
            h.run("c2", "pwd; touch inside.txt", overrides: ["allowed_roots": [h.fx.outside.path]])
            let done = try await h.done("c2")
            #expect(done["output"] as? String == "\(h.home)\n" + "touch: inside.txt: Operation not permitted\n")
            #expect(!FileManager.default.fileExists(atPath: "\(h.home)/inside.txt"))
            #expect(h.handler.sessionCount == 1)
            // The old session's job died with it, and the backend is told.
            #expect(await processGone(pid_t(pid)))
            #expect(await eventually { h.lastJobs()?.isEmpty == true })
            #expect(await eventually { h.shell.jobs.isEmpty })
        }
    }

    /// M-5: after a reset the command runs in the cwd the backend classified it
    /// against when that is inside the new roots, and is refused otherwise.
    @Test func aResetSessionRunsInTheBackendsCwdOrRefuses() async throws {
        try await withBridge { h in
            let sub = "\(h.home)/sub"
            h.run("r1", "cd sub")
            _ = try await h.done("r1")
            // New roots still contain sub: the fresh shell starts there.
            h.run("r2", "pwd", overrides: ["allowed_roots": [h.home, h.fx.outside.path], "cwd": sub])
            let inside = try await h.done("r2")
            #expect(inside["output"] as? String == "\(sub)\n")
            #expect(inside["cwd"] as? String == sub)
            // New roots no longer contain it: refused, nothing runs, never elsewhere.
            h.run("r3", "touch \(h.fx.outside.path)/ran.txt",
                  overrides: ["allowed_roots": [h.fx.outside.path], "cwd": sub])
            let outside = try await h.done("r3")
            #expect((outside["refused"] as? String ?? "").contains("run it again"))
            #expect(!FileManager.default.fileExists(atPath: "\(h.fx.outside.path)/ran.txt"))
            #expect(outside["path"] as? String == ShellFixture.path)
            // A cwd that doesn't exist is refused too.
            h.run("r4", "touch \(h.fx.outside.path)/ran2.txt",
                  overrides: ["allowed_roots": [h.home], "cwd": "\(h.home)/gone"])
            #expect(try await h.done("r4")["refused"] as? String != nil)
            #expect(!FileManager.default.fileExists(atPath: "\(h.fx.outside.path)/ran2.txt"))
            // Without a reset the same chat keeps working as usual.
            h.run("r5", "pwd", overrides: ["allowed_roots": [h.home], "cwd": "\(h.home)/gone"])
            #expect(try await h.done("r5")["output"] as? String == "\(h.home)\n")
        }
    }

    // MARK: I-1: path lists every candidate, even one that doesn't exist yet

    @Test func pathReportsACarriedDirectoryBeforeItExists() async throws {
        try await withBridge { h in
            let later = "\(h.home)/later/bin"
            // A job started earlier will create the folder in a moment…
            h.run("i0", "sleep 0.6; mkdir -p later/bin", background: true)
            _ = try await h.done("i0")
            // …while the model puts it on PATH before it exists.
            h.run("i1", "export PATH=\"$HOME/later/bin:$PATH\"")
            let first = try await h.done("i1")
            #expect(!FileManager.default.fileExists(atPath: later))
            #expect(first["path"] as? String == "\(later):\(ShellFixture.path)")    // missing, still reported
            #expect(await eventually { FileManager.default.fileExists(atPath: later) })
            // The next command really has it on PATH: the backend already knew.
            h.run("i3", "printf '%s' \"$PATH\"")
            let third = try await h.done("i3")
            #expect(third["output"] as? String == "\(later):\(ShellFixture.path)")
            #expect(third["path"] as? String == "\(later):\(ShellFixture.path)")
        }
    }

    // MARK: M-1: stop vs launch races (bridge level)

    @Test func aStopRightAfterABackgroundRunNeverLeavesAJob() async throws {
        try await withBridge { h in
            for index in 0..<8 {
                let runId = "race-\(index)"
                h.run(runId, "sleep 30", background: true)
                if index % 2 == 1 { try await Task.sleep(nanoseconds: UInt64(index) * 15_000_000) }
                h.backend.sendShell("stop", ["run_id": runId, "session_id": "chat-1"])
                let done = try await h.done(runId)
                if let pid = done["background_pid"] as? Int { #expect(await processGone(pid_t(pid)), "\(runId)") }
                #expect(await eventually { h.handler.isIdle })
                try await Task.sleep(nanoseconds: 300_000_000)
                #expect(await eventually { h.shell.jobs.isEmpty }, "\(runId)")
            }
        }
    }

    // MARK: M-2: stop only within its own chat

    @Test func aStopNamingAnotherChatIsIgnored() async throws {
        try await withBridge { h in
            h.run("g1", "sleep 30")
            h.run("g2", "sleep 30", session: "chat-2", background: true)
            let pid = try #require(try await h.done("g2")["background_pid"] as? Int)
            #expect(await eventually { h.shell.run(id: "g1")?.isRunning == true })
            h.backend.sendShell("stop", ["run_id": "g1", "session_id": "chat-2"])     // wrong chat
            h.backend.sendShell("stop", ["run_id": "g1"])                             // no chat
            h.backend.sendShell("stop", ["run_id": "g2", "session_id": "chat-1"])     // job, wrong chat
            try await Task.sleep(nanoseconds: 600_000_000)
            #expect(h.backend.dones(runId: "g1").isEmpty)
            #expect(h.shell.run(id: "g1")?.isRunning == true)
            #expect(!h.shell.isStopping("g1"))
            #expect(kill(pid_t(pid), 0) == 0)
            // The right chat stops them.
            h.backend.sendShell("stop", ["run_id": "g1", "session_id": "chat-1"])
            #expect(try await h.done("g1")["stopped"] as? Bool == true)
            h.backend.sendShell("stop", ["run_id": "g2", "session_id": "chat-2"])
            #expect(await processGone(pid_t(pid)))
        }
    }

    // MARK: M-4: path is never empty

    @Test func pathIsNeverEmpty() async throws {
        try await withBridge { h in
            // No session anywhere and no usable base_path: left out (unknown to the backend).
            h.run("q1", "ls", overrides: ["base_path": ""])
            let none = try await h.done("q1")
            #expect(none["refused"] as? String != nil)
            #expect(none["path"] == nil)
            // Another chat's session knows the base PATH (one value for the backend).
            h.run("q2", "true", session: "chat-2")
            _ = try await h.done("q2")
            h.run("q3", "ls", overrides: ["base_path": 7])
            #expect(try await h.done("q3")["path"] as? String == ShellFixture.path)
            for request in h.backend.requests("shell.done") {
                if let path = request.params["path"] as? String { #expect(!path.isEmpty) }
            }
        }
    }
}

// MARK: - Engine hooks (S4b, in ShellSession)

@Suite(.serialized)
struct ShellSessionStopHookTests {
    /// M-1: a stop that arrives before its run is remembered; the run never starts.
    @Test func aStopBeforeTheRunStartsIsRemembered() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        await s.stop(runId: "early")
        let (r, out) = await s.exec("touch made.txt", runId: "early")
        #expect(r.stopped)
        #expect(r.exitCode == nil)
        #expect(out == "")
        #expect(!FileManager.default.fileExists(atPath: fx.home.appendingPathComponent("made.txt").path))
        // Only that run: the next one runs.
        let (next, _) = await s.exec("touch made.txt", runId: "later")
        #expect(next.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: fx.home.appendingPathComponent("made.txt").path))
        await s.terminate()
    }

    /// M-1: a stop at any moment around a background launch (before it starts,
    /// while the shell runs, just after it exited, after the job is registered)
    /// never leaves the job running.
    @Test func aStopAnywhereAroundABackgroundLaunchLeavesNoJob() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 1)
        for index in 0..<60 {
            let runId = "bg-\(index)"
            let delay = UInt64(index) * 1_000_000                           // 0–59 ms, 1 ms apart
            if index % 6 == 0 { await s.stop(runId: runId) }                 // stop first
            let run = Task { await s.exec("sleep 30", background: true, runId: runId) }
            try await Task.sleep(nanoseconds: delay)
            await s.stop(runId: runId)
            let (result, _) = await run.value
            if let pid = result.backgroundPid {
                #expect(await processGone(pid), "\(runId)")
            }
            #expect(s.backgroundJobs.list().isEmpty, "\(runId) stopped=\(result.stopped)")
        }
        await s.terminate()
    }

    /// M-1: a stop that lands after a background run's shell exited (so it can
    /// no longer end the run) but before the job is registered kills the job.
    @Test func aStopBetweenShellExitAndJobRegistrationKillsTheJob() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 1)
        let pidFile = fx.home.appendingPathComponent("bg.pid")
        // The stop lands once the job is provably running, still before it is registered.
        await s.setBackgroundExitHookForTesting { [s] runId in
            _ = await readPid(pidFile)
            await s.stop(runId: runId)
        }
        let (r, _) = await s.exec("sh -c 'echo $$ > bg.pid; exec sleep 30'", background: true, runId: "late")
        let pid = try #require(await readPid(pidFile))
        #expect(r.stopped)
        #expect(r.backgroundPid == nil)
        #expect(await processGone(pid))
        #expect(s.backgroundJobs.list().isEmpty)
        await s.setBackgroundExitHookForTesting(nil)
        await s.terminate()
    }

    /// I-1: the reported PATH lists carried entries whether or not they exist yet.
    @Test func nextCommandPathListsMissingCarriedEntries() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        #expect(await s.nextCommandPath() == ShellFixture.path)
        _ = await s.exec("export PATH=\"$HOME/a/bin:$HOME/b/bin:$PATH\"")
        let expected = "\(fx.home.path)/a/bin:\(fx.home.path)/b/bin:\(ShellFixture.path)"
        #expect(await s.nextCommandPath() == expected)
        let (_, out) = await s.exec("printf '%s' \"$PATH\"")
        #expect(out == ShellFixture.path)                                    // the launch still filters
        await s.terminate()
    }
}

// MARK: - Capabilities (device.register)

@Suite @MainActor
struct ShellCapabilityTests {
    @Test func touchIDLineIsDetectedOnlyWhenEnabled() {
        #expect(ShellCapabilities.sudoLocalEnablesTouchID("auth       sufficient     pam_tid.so\n"))
        #expect(ShellCapabilities.sudoLocalEnablesTouchID("# sudo_local\n  auth sufficient pam_tid.so # Touch ID\n"))
        #expect(ShellCapabilities.sudoLocalEnablesTouchID("auth\tsufficient\t/usr/lib/pam/pam_tid.so.2\n"))
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID("#auth       sufficient     pam_tid.so\n"))   // the template
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID("   # auth sufficient pam_tid.so\n"))
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID("account required pam_tid.so\n"))
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID("auth sufficient pam_smartcard.so\n"))
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID("auth sufficient pam_tid.solution\n"))
        #expect(!ShellCapabilities.sudoLocalEnablesTouchID(""))
    }

    @Test func capabilitiesFollowTheInjectedFile() {
        var asked: [String] = []
        let enabled = ShellCapabilities.current { path in asked.append(path); return "auth sufficient pam_tid.so\n" }
        #expect(enabled == ["shell", "shell.install_protection.v1", "shell.write_roots.v1", "shell.sudo_touch_id"])
        #expect(asked == ["/etc/pam.d/sudo_local"])
        #expect(ShellCapabilities.current { _ in nil } == ["shell", "shell.install_protection.v1", "shell.write_roots.v1"])
        #expect(ShellCapabilities.current { _ in "#auth sufficient pam_tid.so" }
                    == ["shell", "shell.install_protection.v1", "shell.write_roots.v1"])
    }

    @Test func deviceRegisterSendsTheShellCapabilities() async throws {
        try await withBridge { h in
            let manifest = DeviceBridgeManifest(deviceId: "test-device", platform: "macOS", deviceName: "Test Mac",
                                                appVersion: "dev", capabilities: [.screenCapture, .localWorkspace],
                                                supportedTools: [])
            let names = manifest.capabilityNames(shell: ShellCapabilities.current { _ in "auth sufficient pam_tid.so" })
            #expect(names == ["local_workspace", "screen_capture", "shell", "shell.install_protection.v1",
                              "shell.sudo_touch_id", "shell.write_roots.v1"])
            _ = try await h.client.registerDevice(manifest)
            let sent = try #require(h.backend.requests("device.register").first?.params["capabilities"] as? [String])
            #expect(sent.contains("shell"))
            #expect(sent.contains("shell.sudo_touch_id") == ShellCapabilities.current().contains("shell.sudo_touch_id"))
        }
    }
}

// MARK: - Fake engine

/// A `ShellEngineSession` whose drawer stream and model text differ (the
/// redaction-split case the bridge must never confuse).
final class LeakyStreamEngine: ShellEngineSession, @unchecked Sendable {
    let sessionId = "leaky"
    let backgroundJobs = BackgroundJobs()
    private let stream: String
    private let model: String
    private let lock = NSLock()
    private var request: ShellRunRequest?

    init(stream: String, model: String) {
        self.stream = stream
        self.model = model
    }

    var lastRequest: ShellRunRequest? { lock.withLock { request } }

    func run(_ r: ShellRunRequest, onOutput: @escaping @Sendable (String) -> Void) async -> ShellRunResult {
        lock.withLock { request = r }
        onOutput(stream)
        return ShellRunResult(exitCode: 0, durationMs: 5, cwd: "/engine", timedOut: false, stopped: false,
                              refused: nil, truncatedBytes: 0, modelOutput: model, modelOutputTruncatedBytes: 7)
    }

    func stop(runId: String) async {}
    func terminate() async {}
    func nextCommandPath() async -> String { "/engine/bin:/usr/bin" }
    func adoptWorkingDirectory(_ directory: String) async -> Bool { false }
}
#endif
