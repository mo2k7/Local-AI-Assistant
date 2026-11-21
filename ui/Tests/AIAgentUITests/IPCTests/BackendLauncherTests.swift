import Darwin
import Foundation
import Testing
@testable import AIAgentApp

@Test
func installedBackendResolvesOnlyTheRuntimeForItsPackagedLock() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let resources = root.appendingPathComponent("Contents/Resources")
    let backend = resources.appendingPathComponent("Backend")
    let support = root.appendingPathComponent("Application Support")
    let runtimeID = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let python = support.appendingPathComponent("AIAgent/InstalledRuntimes")
        .appendingPathComponent(runtimeID).appendingPathComponent(".venv/bin/python")

    for name in ["pyproject.toml", "agent_host/main.py", "schemas/files.json",
                 "scripts/ensure-backend-tls.sh"] {
        let file = backend.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
    }
    try Data("abc".utf8).write(to: backend.appendingPathComponent("poetry.lock"))
    let marker = backend.appendingPathComponent("runtime-id")
    try Data((runtimeID + "\n").utf8).write(to: marker)
    // Even a complete source tree cannot substitute another installed interpreter.
    #expect(throws: BackendError.self) {
        try InstalledBackend.resolve(resources: resources, applicationSupport: support)
    }
    try fm.createDirectory(at: python.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: python)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: python.path)
    let (interpreter, source) = try InstalledBackend.resolve(resources: resources, applicationSupport: support)
    #expect(interpreter == python.path)
    #expect(source == backend.path)

    try Data("../other-runtime\n".utf8).write(to: marker)
    #expect(throws: BackendError.self) {
        try InstalledBackend.resolve(resources: resources, applicationSupport: support)
    }
    try Data((runtimeID + "\n").utf8).write(to: marker)
    try fm.removeItem(at: backend.appendingPathComponent("agent_host/main.py"))
    #expect(throws: BackendError.self) {
        try InstalledBackend.resolve(resources: resources, applicationSupport: support)
    }
}

@Test
func backendLauncherParsesMagicDNSIdentityFromStatusJSON() throws {
    let statusJSON = """
    {
      "TailscaleIPs": ["100.85.139.105"],
      "Self": {
        "DNSName": "muhammads-macbook-pro.tail8a4dee.ts.net.",
        "TailscaleIPs": ["100.85.139.105", "fd7a:115c:a1e0::b001:8b9c"]
      }
    }
    """

    let identity = BackendLauncher.parseTailscaleIdentity(fromStatusData: Data(statusJSON.utf8))
    #expect(identity == TailscaleIdentity(
        dnsName: "muhammads-macbook-pro.tail8a4dee.ts.net",
        ipAddress: "100.85.139.105"
    ))
}

@Test
func childProcessCaptureDrainsLargeStdoutAndStderr() async throws {
    let payloadSize = 250_000
    let script = """
    import sys
    sys.stdout.write("A" * \(payloadSize))
    sys.stderr.write("B" * \(payloadSize))
    """

    let result = try await ChildProcessCapture.run(
        executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
        arguments: ["-c", script],
        currentDirectoryURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: ProcessInfo.processInfo.environment
    )

    #expect(result.terminationStatus == 0)
    #expect(result.stdout.count == payloadSize)
    #expect(result.stderr.count == payloadSize)
}

@Test
func processRefForceKillsUnresponsiveChild() async throws {
    let ref = ProcessRef()
    let result = await ref.startProcess(
        pythonPath: "/bin/zsh",
        projectPath: FileManager.default.currentDirectoryPath,
        // A plain (non-login) shell: a login shell sources the owner's profile, which is
        // slow and machine-dependent; the trap loop is all this test needs.
        arguments: ["-c", "trap '' TERM INT; while true; do sleep 1; done"],
        extraEnvironment: [:]
    )

    let pid: Int32
    switch result {
    case .success(let startedPid):
        pid = startedPid
    case .failure(let error):
        throw error
    }

    ref.requestTermination(gracePeriod: 0.1)

    // Up to 5 s for the force-kill to be observable (the full suite runs under heavy load).
    var childExited = false
    for _ in 0..<100 {
        if Darwin.kill(pid, 0) != 0 {
            childExited = true
            break
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    #expect(childExited)
}

@Suite(.serialized)
@MainActor
struct BackendStartupRegressionTests {
    private func fakeBackend(_ script: String) throws -> (String, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("backend")
        try ("#!/bin/sh\n" + script).write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return (executable.path, root.path)
    }

    @Test(arguments: [
        "ws://0.0.0.0:8765", "ws://192.0.2.10:8765", "wss://remote.example:8765",
        "ws://[::]:8765", "ws://127.0.0.1.example.test:8765", "ws://127:8765",
        "ws://127.0.0.1:8765/other", "ws://127.0.0.1:8765?token=PRIVATE_URL_CREDENTIAL",
        "ws://user:PRIVATE_URL_CREDENTIAL@127.0.0.1:8765", "http://127.0.0.1:8765",
        "ws://127.0.0.1:0", "ws://127.0.0.1:65536",
        "ws://127.0.0.1:8765#PRIVATE_URL_CREDENTIAL", "ws://[::ffff:127.0.0.1]:8765",
    ])
    func invalidLocalEndpointIsRejectedBeforeAnyLaunchSetup(endpoint: String) async {
        let launcher = BackendLauncher(
            environmentResolver: { throw BackendError.pythonNotFound },
            authTokenProvider: { throw BackendError.launchFailed("fixture credential provider reached") }
        )
        defer { launcher.terminate() }
        do {
            try await launcher.start(customEndpointURL: endpoint)
            Issue.record("Invalid/nonlocal launch endpoint must be refused")
        } catch {
            #expect(error.localizedDescription.contains("loopback"))
            #expect(!error.localizedDescription.contains("PRIVATE_URL_CREDENTIAL"))
            #expect(!error.localizedDescription.contains("credential provider reached"))
        }
        #expect(launcher.state.isFailed)
        #expect(!launcher.isRunning)
        #expect(launcher.authToken == nil)
    }

    @Test(arguments: [
        "ws://127.0.0.1:43210", "ws://127.0.0.1:43210/", "ws://LOCALHOST",
        "ws://[::1]:43211", "ws://[::1]",
    ])
    func localEndpointUsesTheSameHostAndPortInTheChildAndClient(endpoint: String) async throws {
        let expected = [
            "ws://127.0.0.1:43210": ("127.0.0.1", "43210", "ws://127.0.0.1:43210"),
            "ws://127.0.0.1:43210/": ("127.0.0.1", "43210", "ws://127.0.0.1:43210"),
            "ws://LOCALHOST": ("127.0.0.1", "8765", "ws://127.0.0.1:8765"),
            "ws://[::1]:43211": ("::1", "43211", "ws://[::1]:43211"),
            "ws://[::1]": ("::1", "8765", "ws://[::1]:8765"),
        ]
        let wanted = try #require(expected[endpoint])
        let (python, root) = try fakeBackend("""
        [ -n "$AI_AGENT_TLS_CERT" ] && { echo 'ERROR: plain loopback requested TLS' >&2; exit 3; }
        printf '%s\\n' "$@" > received-argv
        printf 'IPC Server started on ws://127.0.0.1:8765\\n' >&2; exec sleep 30
        """)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(environmentResolver: { (python, root) },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" })
        defer { launcher.terminate() }
        try await launcher.start(customEndpointURL: endpoint)
        let args = try String(contentsOfFile: root + "/received-argv", encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let hostIndex = try #require(args.firstIndex(of: "--host"))
        let portIndex = try #require(args.firstIndex(of: "--port"))
        #expect(args[hostIndex + 1] == wanted.0)
        #expect(args[portIndex + 1] == wanted.1)
        #expect(launcher.endpointURL == wanted.2)
    }

    @Test
    func localSecureEndpointPassesProvisionedTLSPathsToChild() async throws {
        let (python, root) = try fakeBackend("""
        [ "$AI_AGENT_REQUIRE_TLS" = 1 ] || { echo 'ERROR: TLS not required' >&2; exit 3; }
        [ "$AI_AGENT_TLS_CERT" = "$PWD/cert-fixture.pem" ] || { echo 'ERROR: wrong TLS cert' >&2; exit 4; }
        [ "$AI_AGENT_TLS_KEY" = "$PWD/key-fixture.pem" ] || { echo 'ERROR: wrong TLS key' >&2; exit 5; }
        printf '%s\\n' "$@" > received-argv
        printf 'IPC Server started on wss://127.0.0.1:43212\\n' >&2; exec sleep 30
        """)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let scripts = URL(fileURLWithPath: root).appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try """
        echo TLS_CERT_PATH="$PWD/cert-fixture.pem"
        echo TLS_KEY_PATH="$PWD/key-fixture.pem"
        """.write(to: scripts.appendingPathComponent("ensure-backend-tls.sh"),
                  atomically: true, encoding: .utf8)

        let launcher = BackendLauncher(environmentResolver: { (python, root) },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" })
        defer { launcher.terminate() }
        try await launcher.start(customEndpointURL: "wss://127.0.0.1:43212")
        let args = try String(contentsOfFile: root + "/received-argv", encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let hostIndex = try #require(args.firstIndex(of: "--host"))
        let portIndex = try #require(args.firstIndex(of: "--port"))
        #expect(args[hostIndex + 1] == "127.0.0.1")
        #expect(args[portIndex + 1] == "43212")
        #expect(launcher.endpointURL == "wss://127.0.0.1:43212")
        #expect(launcher.isRunning)
    }

    @Test func hostIdentityComesFromTheInjectedProvider() async {
        let fixture = TailscaleIdentity(dnsName: "fixture.test", ipAddress: "100.64.0.1")
        let launcher = BackendLauncher(tailscaleIdentityProvider: { fixture })
        #expect(launcher.tailscaleIdentity == nil)
        launcher.primeTailscaleIdentity()
        #expect(await eventually(2) { launcher.tailscaleIdentity == fixture })
    }

    @Test
    func recognizesFragmentedReadyMessageOnStderr() async throws {
        let (python, root) = try fakeBackend("printf 'IPC Server ' >&2; sleep 0.05; printf 'started on ws://127.0.0.1:8765\\n' >&2; exec sleep 30")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(environmentResolver: { (python, root) }, authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" })
        defer { launcher.terminate() }
        var ready = false
        launcher.onServerReady = { context in ready = context.authToken == "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }
        try await launcher.start()
        #expect(ready)
        #expect(launcher.isRunning)
    }

    @Test
    func reportsFailureReasonWithoutWaitingForTimeout() async throws {
        let (python, root) = try fakeBackend("printf 'ERROR: Invalid API credential\\n' >&2; exit 1")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(environmentResolver: { (python, root) }, authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" })
        defer { launcher.terminate() }
        let start = ContinuousClock.now
        do {
            try await launcher.start()
            Issue.record("Expected startup failure")
        } catch {
            #expect(error.localizedDescription.contains("Invalid API credential"))
            #expect(ContinuousClock.now - start < .seconds(8))
        }
        #expect(launcher.state.isFailed)
    }

    @Test
    func setupFailureAllowsRetry() async throws {
        let launcher = BackendLauncher(
            environmentResolver: { throw BackendError.pythonNotFound },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }
        )
        for _ in 0..<2 {
            do {
                try await launcher.start()
                Issue.record("Retry must attempt setup and report the missing interpreter")
            } catch {
                #expect(error.localizedDescription.contains("Python interpreter"))
            }
            #expect(launcher.state.isFailed)
        }
    }
}

@Test
func processRefDrainsFinalDiagnosticsAndRedactsSplitSecrets() async throws {
    let ref = ProcessRef()
    let secret = "example-private-credential"
    let script = """
    import sys, time
    sys.stderr.write('x' * 20000 + '\\n')
    sys.stderr.flush()
    sys.stderr.buffer.write(b'ERROR: caf\\xc3')
    sys.stderr.flush()
    time.sleep(0.02)
    sys.stderr.buffer.write(b'\\xa9 example-private-')
    sys.stderr.flush()
    time.sleep(0.02)
    sys.stderr.write('credential')
    sys.exit(1)
    """
    let status: Int32 = await withCheckedContinuation { continuation in
        ref.onTermination = { status in continuation.resume(returning: status) }
        Task {
            let result = await ref.startProcess(
                pythonPath: "/usr/bin/python3",
                projectPath: FileManager.default.currentDirectoryPath,
                arguments: ["-c", script],
                extraEnvironment: ["GOOGLE_API_KEY": secret]
            )
            if case .failure = result { continuation.resume(returning: -1) }
        }
    }
    #expect(status == 1)
    #expect(ref.diagnosticOutput.count <= 4096)
    #expect(ref.diagnosticOutput.contains("ERROR: café [REDACTED]"))
    #expect(!ref.diagnosticOutput.contains(secret))
}

private actor StartupEnvironmentSequence {
    var attempts = 0
    let path: (String, String)
    init(path: (String, String)) { self.path = path }
    func resolve() throws -> (String, String) {
        attempts += 1
        if attempts == 1 { throw BackendError.pythonNotFound }
        return path
    }
}

extension BackendStartupRegressionTests {
    @Test
    func retryStartsSuccessfullyAfterSetupIsRepaired() async throws {
        let (python, root) = try fakeBackend("printf 'IPC Server started on ws://127.0.0.1:8765\\n'; exec sleep 30")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let environments = StartupEnvironmentSequence(path: (python, root))
        let launcher = BackendLauncher(
            environmentResolver: { try await environments.resolve() },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }
        )
        defer { launcher.terminate() }
        do { try await launcher.start() } catch { /* First setup attempt fails. */ }
        #expect(launcher.state.isFailed)
        try await launcher.start()
        #expect(launcher.isRunning)
        #expect(await environments.attempts == 2)
    }

    @Test
    func terminateWhileResolvingEnvironmentPreventsLateLaunch() async throws {
        let launcher = BackendLauncher(
            environmentResolver: {
                try await Task.sleep(for: .milliseconds(100))
                return ("/bin/sh", FileManager.default.currentDirectoryPath)
            },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }
        )
        let start = Task { try await launcher.start() }
        // Yield until setup has started, then stop while the resolver awaits.
        while launcher.state == .notStarted { await Task.yield() }
        launcher.terminate()
        do {
            try await start.value
            Issue.record("Stopped startup must not launch a child")
        } catch { }
        #expect(launcher.state == .terminated)
        #expect(!launcher.isRunning)
    }
}

@Test @MainActor
func connectingDoesNotOverwriteKeySavedInSettings() throws {
    let suite = "test.credentials." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("replacement-key", forKey: "gemini_api_key")
    AppState.persistEnvironmentAPIKeyIfNeeded(
        environment: ["GOOGLE_API_KEY": "old-launch-environment-key"], defaults: defaults
    )
    #expect(defaults.string(forKey: "gemini_api_key") == "replacement-key")
}

// MARK: - API key handoff and startup error wording
// (Bool assertions are bare / negated on purpose: `#expect(x == false)` passes
// vacuously with the pinned swift-testing.)

extension BackendStartupRegressionTests {
    @Test
    func independentLaunchCredentialsAreFreshAndBounded() throws {
        let first = try BackendLauncher.generateLocalAuthToken()
        let second = try BackendLauncher.generateLocalAuthToken()
        #expect(first != second)
        #expect(first.utf8.count == 43)
        #expect(first.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        let envelope = try BackendLauncher.encodeLaunchSecrets(ipcToken: first, apiKey: "fixture-key")
        let json = try #require(JSONSerialization.jsonObject(with: Data(envelope.utf8)) as? [String: Any])
        #expect(json["ipc_token"] as? String == first)
        #expect(envelope.utf8.count < 4096)
        #expect(throws: (any Error).self) {
            try BackendLauncher.encodeLaunchSecrets(ipcToken: "short", apiKey: "fixture-key")
        }
        #expect(throws: (any Error).self) {
            try BackendLauncher.encodeLaunchSecrets(ipcToken: first, apiKey: String(repeating: "x", count: 5000))
        }
    }

    @Test
    func passesAPIKeyOnStdinNeverInTheEnvironment() async throws {
        // Any same-user process can read a child's environment (`ps eww`), so
        // the key must arrive on stdin with only a flag in the environment.
        let (python, root) = try fakeBackend("""
        [ -n "$GOOGLE_API_KEY" ] && { echo 'ERROR: key leaked into env' >&2; exit 3; }
        [ -n "$GEMINI_API_KEY" ] && { echo 'ERROR: key leaked into env' >&2; exit 3; }
        [ "$AI_AGENT_LAUNCH_SECRETS_STDIN" = 1 ] || { echo 'ERROR: missing stdin flag' >&2; exit 4; }
        [ -n "$AI_AGENT_IPC_AUTH_TOKEN" ] && { echo 'ERROR: local token leaked into env' >&2; exit 3; }
        IFS= read -r envelope
        case "$envelope" in
          *'"api_key":"stdin-handoff-key-1234567890"'*) ;;
          *) echo 'ERROR: wrong key on stdin' >&2; exit 5 ;;
        esac
        case "$envelope" in
          *'"ipc_token":"fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"'*) ;;
          *) echo 'ERROR: wrong local token on stdin' >&2; exit 6 ;;
        esac
        printf 'IPC Server started on ws://127.0.0.1:8765\\n' >&2; exec sleep 30
        """)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(
            environmentResolver: { (python, root) },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" },
            apiKeyProvider: { "stdin-handoff-key-1234567890" }
        )
        defer { launcher.terminate() }
        try await launcher.start()
        #expect(launcher.isRunning)
    }

    @Test
    func localTokenUsesStdinEvenWithoutAStoredAPIKeyAndIsRedactedIndividually() async throws {
        let token = "fixture-local-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
        let (python, root) = try fakeBackend("""
        [ -n "$AI_AGENT_IPC_AUTH_TOKEN" ] && { echo 'ERROR: local token leaked into env' >&2; exit 3; }
        [ "$AI_AGENT_LAUNCH_SECRETS_STDIN" = 1 ] || { echo 'ERROR: missing launch flag' >&2; exit 4; }
        IFS= read -r envelope
        printf '%s' "$envelope" > received.json
        printf '%s\\n' '\(token)' >&2
        printf 'IPC Server started on ws://127.0.0.1:8765\\n' >&2; exec sleep 30
        """)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(
            environmentResolver: { (python, root) }, authTokenProvider: { token }, apiKeyProvider: { nil })
        defer { launcher.terminate() }
        var errors = ""
        launcher.onErrorOutput = { errors += $0 }
        try await launcher.start()
        let raw = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("received.json"))
        let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["ipc_token"] as? String == token)
        #expect(object["api_key"] == nil)
        #expect(!errors.contains(token))
        #expect(errors.contains("[REDACTED]"))
        #expect(launcher.authToken == token)
    }

    @Test
    func noStoredKeyLeavesBackendOnItsOwnConfig() async throws {
        let (python, root) = try fakeBackend("""
        [ -n "$AI_AGENT_API_KEY_STDIN" ] && { echo 'ERROR: flag set without a key' >&2; exit 4; }
        printf 'IPC Server started on ws://127.0.0.1:8765\\n' >&2; exec sleep 30
        """)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let launcher = BackendLauncher(
            environmentResolver: { (python, root) },
            authTokenProvider: { "fixture-token-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" },
            apiKeyProvider: { nil }
        )
        defer { launcher.terminate() }
        try await launcher.start()
        #expect(launcher.isRunning)
    }
}

@Test
func rejectedAPIKeyLeadsTheStartupErrorEvenWhenWrapped() throws {
    // The startup dialog shows only the first lines, so the actionable reason
    // must come first — not after "exited with code 1" and a stderr dump.
    let details = """
    2026-10-17 16:36:16,770 - __main__ - ERROR - Failed to initialize Gemini client: \
    Failed to list models: 401 UNAUTHENTICATED. {'error': {'code': 401, \
    'message': 'API key not valid. Please pass a valid API key.'}}
    """
    let direct = try #require(BackendError.processExited(1, details).errorDescription)
    let firstLine = String(direct.split(separator: "\n").first ?? "")
    #expect(firstLine.contains("API key"))
    #expect(firstLine.contains("Settings"))
    #expect(!direct.contains("AIza"))

    // waitForServerReady re-wraps the failure in launchFailed; that must not
    // push the reason down behind a "Failed to start backend:" prefix.
    let wrapped = try #require(BackendError.launchFailed(direct).errorDescription)
    #expect(wrapped.hasPrefix(firstLine))
}

@Test
func backendLogFilePersistsRedactedOutputPrivately() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("backend.log")
    let log = BackendLogFile(url: url, maxBytes: 64)
    log.append("first line", isError: false)
    log.append("ERROR: something [REDACTED]\n", isError: true)
    log.flush()
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(text.contains("ERROR: something [REDACTED]"))
    let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(perms == 0o600)
    // Rotation keeps the file bounded.
    log.append(String(repeating: "x", count: 200), isError: false)
    log.append("after rotation", isError: false)
    log.flush()
    let rotatedExists = FileManager.default.fileExists(atPath: url.path + ".1")
    #expect(rotatedExists)
}

// MARK: - Audit integrity startup diagnostics

extension BackendStartupRegressionTests {
    @Test(arguments: ["exit", "timeout", "wrapped", "doubleWrapped"])
    func auditIntegrityFailureLeadsStartupDiagnostics(shape: String) throws {
        let details = "Startup trace\nAuditLogError: Audit hash-chain mismatch at event #10175"
        let exited = try #require(BackendError.processExited(1, details).errorDescription)
        let message: String
        switch shape {
        case "timeout": message = try #require(BackendError.socketTimeout(details).errorDescription)
        case "wrapped": message = try #require(BackendError.launchFailed(exited).errorDescription)
        case "doubleWrapped":
            let wrapped = try #require(BackendError.launchFailed(exited).errorDescription)
            message = try #require(BackendError.launchFailed(wrapped).errorDescription)
        default: message = exited
        }
        let firstLine = String(message.split(separator: "\n").first ?? "")
        #expect(firstLine.hasPrefix("Audit history could not be verified."))
        #expect(firstLine.contains("Backend stopped"))
        #expect(firstLine.contains("original file preserved"))
        #expect(firstLine.contains("Recovery is required"))
        #expect(message.contains(details))
    }

    @Test
    func auditEventNumberCannotMasqueradeAsAPIKeyRejection() throws {
        let details = "AuditLogError: Audit hash-chain mismatch at event #40175"
        for error in [BackendError.processExited(1, details), .socketTimeout(details)] {
            let message = try #require(error.errorDescription)
            #expect(message.hasPrefix("Audit history could not be verified."))
            #expect(!message.contains(BackendError.apiKeyRejectedHint))
        }
    }

    @Test(arguments: ["Audit log initialized", "AuditLogError: unrelated failure",
                      "Audit hash-chain mismatch reported by another component"])
    func unrelatedAuditTextDoesNotBecomeIntegrityFailure(details: String) throws {
        let message = try #require(BackendError.processExited(1, details).errorDescription)
        #expect(message.hasPrefix("Backend exited with code 1"))
        #expect(!message.contains("Audit history could not be verified."))
    }
}
