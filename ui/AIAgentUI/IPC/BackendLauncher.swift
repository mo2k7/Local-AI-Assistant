#if os(macOS)
//
//  BackendLauncher.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Python backend process management
//

import CryptoKit
import Darwin
import Foundation
import Security

/// Xcode installations pair sealed backend sources with a dependency environment
/// provisioned for that specific lock file. Development builds use checkout discovery.
enum InstalledBackend {
    static var isPackaged: Bool {
        Bundle.main.object(forInfoDictionaryKey: "AIAgentBundledBackend") as? Bool == true
    }

    static func resolve(resources: URL?, applicationSupport: URL) throws -> (String, String) {
        guard let root = resources?.appendingPathComponent("Backend", isDirectory: true),
              let lock = try? Data(contentsOf: root.appendingPathComponent("poetry.lock")),
              !lock.isEmpty,
              let marker = try? Data(contentsOf: root.appendingPathComponent("runtime-id")) else {
            throw BackendError.incompleteInstallation
        }
        let runtimeID = SHA256.hash(data: lock).map { String(format: "%02x", $0) }.joined()
        guard marker == Data((runtimeID + "\n").utf8) else {
            throw BackendError.incompleteInstallation
        }
        let fileManager = FileManager.default
        let files = ["pyproject.toml", "agent_host/main.py", "schemas/files.json",
                     "scripts/ensure-backend-tls.sh"]
        for name in files {
            let file = root.appendingPathComponent(name)
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  fileManager.isReadableFile(atPath: file.path) else {
                throw BackendError.incompleteInstallation
            }
        }
        let python = applicationSupport
            .appendingPathComponent("AIAgent/InstalledRuntimes", isDirectory: true)
            .appendingPathComponent(runtimeID, isDirectory: true)
            .appendingPathComponent(".venv/bin/python")
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: python.path, isDirectory: &isDirectory),
              !isDirectory.boolValue, fileManager.isExecutableFile(atPath: python.path) else {
            throw BackendError.incompleteInstallation
        }
        return (python.path, root.path)
    }
}

struct BackendReadyContext: Sendable {
    let endpointURL: String
    let authToken: String
}

struct TailscaleIdentity: Sendable, Equatable {
    let dnsName: String?
    let ipAddress: String?
}

struct CapturedProcessResult: Sendable {
    let terminationStatus: Int32
    let stdout: String
    let stderr: String
}

enum ChildProcessCapture {
    static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL,
        environment: [String: String]
    ) async throws -> CapturedProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments
                process.currentDirectoryURL = currentDirectoryURL
                process.environment = environment

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.closeFile()
                    stdoutPipe.fileHandleForWriting.closeFile()
                    stderrPipe.fileHandleForReading.closeFile()
                    stderrPipe.fileHandleForWriting.closeFile()
                    continuation.resume(throwing: error)
                    return
                }

                let group = DispatchGroup()
                let stdoutData = DataCaptureBox()
                let stderrData = DataCaptureBox()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stdoutData.store(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stderrData.store(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                process.waitUntilExit()
                stdoutPipe.fileHandleForWriting.closeFile()
                stderrPipe.fileHandleForWriting.closeFile()
                group.wait()
                stdoutPipe.fileHandleForReading.closeFile()
                stderrPipe.fileHandleForReading.closeFile()

                continuation.resume(
                    returning: CapturedProcessResult(
                        terminationStatus: process.terminationStatus,
                        stdout: String(data: stdoutData.load(), encoding: .utf8) ?? "",
                        stderr: String(data: stderrData.load(), encoding: .utf8) ?? ""
                    )
                )
            }
        }
    }
}

private final class DataCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func store(_ newValue: Data) {
        lock.lock()
        data = newValue
        lock.unlock()
    }

    func load() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// Manages the lifecycle of the Python backend process
/// Spawns, monitors, and terminates the backend server
@MainActor
final class BackendLauncher {
    
    // MARK: - Properties
    
    /// Backend launch state
    enum State: Equatable, Sendable {
        case notStarted
        case starting
        case running(pid: Int32)
        case failed(String)
        case terminated
    }
    
    /// Current state
    private(set) var state: State = .notStarted
    
    /// The running process (wrapped in unchecked for Sendable isolation)
    private var processRef: ProcessRef?
    
    /// WebSocket endpoint URL for the backend
    private(set) var endpointURL: String?

    /// Per-process IPC auth token required by backend auth.hello.
    private(set) var authToken: String?

    /// Pairing credentials come only from the backend's sealed store via owner-only RPC.
    /// This temporary unavailable accessor is removed when the pairing Settings model is wired.
    var pairingAuthToken: String? { nil }

    /// Cached Tailscale identity.  `detectTailscaleIdentity()` shells out
    /// to `tailscale status --json` (blocking `process.run()` +
    /// `waitUntilExit()`); computing it on every Settings render froze the
    /// main thread (H-4).  We resolve it ONCE on a background task at
    /// launch (`primeTailscaleIdentity()`) and the view body reads only
    /// this cached value.
    private var cachedTailscaleIdentity: TailscaleIdentity?

    /// Detected Tailscale identity for remote pairing.  Reads the cached
    /// value only — never shells out from the render path.  Call
    /// `primeTailscaleIdentity()` to populate it off the main thread.
    var tailscaleIdentity: TailscaleIdentity? { cachedTailscaleIdentity }

    /// Detected Tailscale MagicDNS hostname for remote pairing.
    var tailscaleDNSName: String? { tailscaleIdentity?.dnsName }

    /// Detected Tailscale IP address for remote pairing.
    var tailscaleIP: String? { tailscaleIdentity?.ipAddress }

    /// Resolve the Tailscale identity off the main thread and cache it.
    /// Safe to call multiple times; the detached work is cheap and the
    /// result is idempotent.  Invoked from `start()` so the cached value
    /// is ready before the user opens Settings.
    func primeTailscaleIdentity() {
        guard let provider = tailscaleIdentityProvider else { return }
        Task { [weak self] in
            let identity = await Task.detached(priority: .utility) {
                provider()
            }.value
            await MainActor.run {
                self?.cachedTailscaleIdentity = identity
            }
        }
    }

    /// Full Tailscale WebSocket endpoint URL for iOS pairing.
    var tailscaleEndpointURL: String? {
        if let dnsName = tailscaleDNSName {
            return "wss://\(dnsName):8765"
        }
        if let ip = tailscaleIP {
            return "wss://\(ip):8765"
        }
        return nil
    }

    /// Detect the Tailscale network interface IP (100.x.x.x CGNAT range).
    nonisolated static func detectTailscaleIdentity() -> TailscaleIdentity? {
        if let cliURL = tailscaleCLIExecutableURL(),
           let statusData = captureProcessOutput(
                executableURL: cliURL,
                arguments: ["status", "--json"]
           ),
           let identity = parseTailscaleIdentity(fromStatusData: statusData) {
            return identity
        }

        if let ipAddress = detectTailscaleIPFromInterfaces() {
            return TailscaleIdentity(dnsName: nil, ipAddress: ipAddress)
        }

        return nil
    }

    nonisolated static func parseTailscaleIdentity(fromStatusData data: Data) -> TailscaleIdentity? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let selfNode = root["Self"] as? [String: Any]
        let dnsName = normalizeTailscaleDNSName(selfNode?["DNSName"] as? String)
        let selfIPs = selfNode?["TailscaleIPs"] as? [String] ?? []
        let rootIPs = root["TailscaleIPs"] as? [String] ?? []
        let ipAddress = (selfIPs + rootIPs).first(where: isTailscaleIP)

        if dnsName == nil, ipAddress == nil {
            return nil
        }

        return TailscaleIdentity(dnsName: dnsName, ipAddress: ipAddress)
    }

    nonisolated static func isTailscaleIP(_ input: String) -> Bool {
        let parts = input.split(separator: ".")
        guard parts.count == 4,
              let first = Int(parts[0]),
              let second = Int(parts[1]),
              (0...255).contains(first),
              (0...255).contains(second),
              first == 100,
              (64...127).contains(second) else {
            return false
        }
        return parts[2...3].allSatisfy { octet in
            guard let value = Int(octet) else { return false }
            return (0...255).contains(value)
        }
    }

    private nonisolated static func detectTailscaleIPFromInterfaces() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var tailscaleIP: String?
        var current: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = current {
            let interface = addr.pointee
            let family = interface.ifa_addr.pointee.sa_family
            if family == UInt8(AF_INET) {  // IPv4
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(
                    interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                    &hostname, socklen_t(hostname.count),
                    nil, 0, NI_NUMERICHOST
                )
                let ip = hostname.withUnsafeBufferPointer { buffer in
                    let scalars = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    return String(decoding: scalars, as: UTF8.self)
                }
                if isTailscaleIP(ip) {
                    tailscaleIP = ip
                    break
                }
            }
            current = interface.ifa_next
        }
        return tailscaleIP
    }

    private nonisolated static func normalizeTailscaleDNSName(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let normalized = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
        return normalized.hasSuffix(".ts.net") ? normalized : nil
    }

    private nonisolated static func tailscaleCLIExecutableURL(
        fileManager: FileManager = .default
    ) -> URL? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale",
        ]
        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private nonisolated static func captureProcessOutput(
        executableURL: URL,
        arguments: [String]
    ) -> Data? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return nil
        }
        return stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    }

    /// Whether the server ready callback has been fired
    private var serverReadyNotified: Bool = false
    private var launchID: UUID?
    
    /// State change callback
    var onStateChange: (@MainActor @Sendable (State) -> Void)?
    
    /// Server ready callback
    var onServerReady: (@MainActor @Sendable (BackendReadyContext) -> Void)?
    
    /// Log output callback
    var onLogOutput: (@MainActor @Sendable (String) -> Void)?
    
    /// Error output callback
    var onErrorOutput: (@MainActor @Sendable (String) -> Void)?
    
    // MARK: - Initialization
    
    private let environmentResolver: (@Sendable () async throws -> (String, String))?
    private let authTokenProvider: (@Sendable () throws -> String)?
    // The app supplies host discovery. Fixture launchers never consult the
    // owner's Tailscale process or network interfaces implicitly.
    private let tailscaleIdentityProvider: (@Sendable () -> TailscaleIdentity?)?

    /// Resolves the Gemini API key handed to the backend child process.
    /// nil = hand over no key (the backend falls back to its own config). The
    /// app passes the Keychain-backed `APIKeyStore` at its single construction
    /// site; there is deliberately NO Keychain default here, so a test can never
    /// reach the production `com.aiagent.credentials` item (and its prompt).
    private let apiKeyProvider: (@Sendable () async -> String?)?

    /// Where the (already-redacted) backend output is persisted. nil = memory
    /// only; the app passes `BackendLogFile.shared`, tests leave it nil.
    private let logFile: BackendLogFile?

    nonisolated init(
        environmentResolver: (@Sendable () async throws -> (String, String))? = nil,
        authTokenProvider: (@Sendable () throws -> String)? = nil,
        apiKeyProvider: (@Sendable () async -> String?)? = nil,
        tailscaleIdentityProvider: (@Sendable () -> TailscaleIdentity?)? = nil,
        logFile: BackendLogFile? = nil
    ) {
        self.environmentResolver = environmentResolver
        self.authTokenProvider = authTokenProvider
        self.apiKeyProvider = apiKeyProvider
        self.tailscaleIdentityProvider = tailscaleIdentityProvider
        self.logFile = logFile
    }
    
    deinit {
        processRef?.requestTermination()
    }
    
    // MARK: - Public Methods
    
    /// Starts the Python backend server
    /// - Parameter customEndpointURL: Optional custom WebSocket endpoint URL.
    func start(customEndpointURL: String? = nil) async throws {
        guard state == .notStarted || state == .terminated || state.isFailed else {
            return  // Already running or starting
        }
        
        let attemptID = UUID()
        launchID = attemptID
        updateState(.starting)
        serverReadyNotified = false
        do {
            try await launch(customEndpointURL: customEndpointURL, attemptID: attemptID)
        } catch {
            if launchID == attemptID {
                let ref = processRef
                processRef = nil
                endpointURL = nil
                authToken = nil
                serverReadyNotified = false
                ref?.requestTermination()
                updateState(.failed(error.localizedDescription))
            }
            throw error
        }
    }

    private func launch(customEndpointURL: String?, attemptID: UUID) async throws {
        // Reject a nonlocal/ambiguous launch address before credentials, host
        // discovery, environment lookup or TLS provisioning can have effects.
        // Automatic port selection uses blocking socket APIs off the main actor.
        let endpoint = try await Task.detached(priority: .userInitiated) {
            try Self.resolveEndpointURL(customEndpointURL)
        }.value
        try Task.checkCancellation()
        guard launchID == attemptID else { throw CancellationError() }
        let generatedAuthToken = try authTokenProvider?() ?? Self.generateLocalAuthToken()

        // Resolve the Tailscale identity off the main thread so opening
        // Settings later never blocks on `tailscale status --json` (H-4).
        primeTailscaleIdentity()

        // Find the Python executable and project path
        let pythonPath: String
        let projectPath: String
        if let environmentResolver {
            (pythonPath, projectPath) = try await environmentResolver()
        } else {
            (pythonPath, projectPath) = try await findPythonEnvironment()
        }

        try Task.checkCancellation()
        guard launchID == attemptID else { throw CancellationError() }
        let host = endpoint.host == "[::1]" ? "::1" : (endpoint.host ?? "127.0.0.1")
        let port = endpoint.port ?? 8765
        let args = [
            "-m", "agent_host.main",
            "--server",
            "--host", host,
            "--port", String(port),
        ]
        // Ignore inherited Python configuration, keep the signed sources read-only,
        // and preserve the stdout flushing used by the readiness handshake.
        let finalArgs = InstalledBackend.isPackaged ? ["-E", "-s", "-B", "-u"] + args : args
        
        // Create process reference with callbacks
        let ref = ProcessRef()
        self.processRef = ref
        
        // Store callbacks in ref for thread-safe access
        ref.onTermination = { [weak self, weak ref] status in
            Task { @MainActor in
                guard let self, let ref else { return }
                self.handleProcessTermination(for: ref, status: status)
            }
        }
        
        ref.onOutput = { [weak self, weak ref] string in
            Task { @MainActor in
                guard let self, let ref, self.processRef === ref else { return }
                self.logFile?.append(string, isError: false)
                self.onLogOutput?(string)
                self.handleReadyOutput(string, for: ref)
            }
        }
        
        ref.onError = { [weak self, weak ref] string in
            Task { @MainActor in
                guard let self, let ref, self.processRef === ref else { return }
                self.logFile?.append(string, isError: true)
                self.onErrorOutput?(string)
                // Python's logging.StreamHandler writes readiness to stderr.
                self.handleReadyOutput(string, for: ref)
            }
        }
        
        // Resolve the API key from the Keychain (migrating any legacy plaintext
        // copy), falling back to the process environment. Handed to the child
        // on STDIN — not as GOOGLE_API_KEY in its environment, which any
        // process of this user can read (`ps eww`). The backend takes it before
        // `load_dotenv()`, so it still beats `.env` (agent_host/secret_handoff.py).
        let resolvedAPIKey = await apiKeyProvider?()
        let apiKey = resolvedAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Start the process
        var extraEnv: [String: String] = [
            "AI_AGENT_LAUNCH_SECRETS_STDIN": "1",
            "AI_AGENT_ENV": ProcessInfo.processInfo.environment["AI_AGENT_ENV"] ?? "production",
            "AI_AGENT_IPC_HOST": "127.0.0.1",
        ]
        var removingEnvironment = ["GOOGLE_API_KEY", "GEMINI_API_KEY", "AI_AGENT_IPC_AUTH_TOKEN",
                                   "AI_AGENT_API_KEY_STDIN"]
        if InstalledBackend.isPackaged {
            removingEnvironment += ["PYTHONHOME", "PYTHONPATH", "__PYVENV_LAUNCHER__",
                                    "VIRTUAL_ENV", "AI_AGENT_PROJECT_ROOT"]
            extraEnv["PYTHONDONTWRITEBYTECODE"] = "1"
            extraEnv["PYTHONNOUSERSITE"] = "1"
            // Playwright revisions belong to the same installation as its Python package.
            let venv = URL(fileURLWithPath: pythonPath).deletingLastPathComponent().deletingLastPathComponent()
            extraEnv["PLAYWRIGHT_BROWSERS_PATH"] = venv.deletingLastPathComponent()
                .appendingPathComponent("browsers", isDirectory: true).path
        }
        let stdinSecret = try Self.encodeLaunchSecrets(ipcToken: generatedAuthToken, apiKey: apiKey)
        if Self.shouldEnableTLS(for: endpoint) {
            let tlsConfig = try await Self.loadPairingTLSConfig(projectPath: projectPath)
            extraEnv["AI_AGENT_TLS_CERT"] = tlsConfig.certPath
            extraEnv["AI_AGENT_TLS_KEY"] = tlsConfig.keyPath
            extraEnv["AI_AGENT_REQUIRE_TLS"] = "1"
        }

        try Task.checkCancellation()
        guard launchID == attemptID else { throw CancellationError() }
        // Publish context before the child can emit its first log line.
        self.endpointURL = endpoint.absoluteString
        self.authToken = generatedAuthToken
        let result = await ref.startProcess(
            pythonPath: pythonPath,
            projectPath: projectPath,
            arguments: finalArgs,
            extraEnvironment: extraEnv,
            // Never let an inherited key reach the child's environment.
            removingEnvironment: removingEnvironment,
            stdinSecret: stdinSecret,
            redactingSecrets: [generatedAuthToken, apiKey]
        )
        
        switch result {
        case .success(let pid):
            guard launchID == attemptID else {
                ref.requestTermination()
                throw CancellationError()
            }
            if processRef === ref { updateState(.running(pid: pid)) }

            // Wait for the WebSocket server to become ready.
            do {
                try await waitForServerReady(timeout: 10.0, attemptID: attemptID, diagnostics: ref)
            } catch {
                failLaunch(for: ref, message: error.localizedDescription)
                throw error
            }
            
        case .failure(let error):
            // The attempt-scoped catch owns state updates; an old launch must
            // never overwrite the state of a newer launch or an explicit stop.
            throw BackendError.launchFailed(error.localizedDescription)
        }
    }
    
    /// Terminates the backend server
    func terminate() {
        launchID = nil
        let ref = processRef
        processRef = nil
        endpointURL = nil
        authToken = nil
        serverReadyNotified = false
        updateState(.terminated)
        ref?.requestTermination()
    }
    
    /// Checks if the backend is running
    var isRunning: Bool {
        if case .running = state {
            return processRef?.isRunning ?? false
        }
        return false
    }
    
    // MARK: - Private Methods

    private func updateState(_ newState: State) {
        state = newState
        onStateChange?(newState)
    }

    private struct PairingTLSConfig: Sendable {
        let certPath: String
        let keyPath: String
    }

    private nonisolated static func shouldEnableTLS(for endpoint: URL) -> Bool {
        endpoint.scheme?.lowercased() == "wss"
    }

    nonisolated static func generateLocalAuthToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw BackendError.launchFailed("Could not generate a private launch credential.")
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func encodeLaunchSecrets(ipcToken: String, apiKey: String) throws -> String {
        guard (32...256).contains(ipcToken.utf8.count),
              ipcToken.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-").contains($0)
              }),
              apiKey.unicodeScalars.allSatisfy({ $0.value >= 32 }) else {
            throw BackendError.launchFailed("Invalid private launch credential.")
        }
        var envelope: [String: Any] = ["version": 1, "ipc_token": ipcToken]
        if !apiKey.isEmpty { envelope["api_key"] = apiKey }
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        guard data.count + 1 <= 4096, let text = String(data: data, encoding: .utf8) else {
            throw BackendError.launchFailed("Private launch handoff exceeds its size limit.")
        }
        return text
    }

    private nonisolated static func loadPairingTLSConfig(projectPath: String) async throws -> PairingTLSConfig {
        let scriptURL = URL(fileURLWithPath: projectPath)
            .appendingPathComponent("scripts/ensure-backend-tls.sh")
        let result = try await ChildProcessCapture.run(
            executableURL: URL(fileURLWithPath: "/bin/bash"),
            arguments: [scriptURL.path],
            currentDirectoryURL: URL(fileURLWithPath: projectPath),
            environment: ProcessInfo.processInfo.environment
        )

        let stderrText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.terminationStatus != 0 {
            let reason = stderrText.isEmpty ? "TLS provisioning script failed." : stderrText
            throw BackendError.launchFailed(reason)
        }

        var certPath: String?
        var keyPath: String?
        for rawLine in result.stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "TLS_CERT_PATH":
                certPath = parts[1]
            case "TLS_KEY_PATH":
                keyPath = parts[1]
            default:
                continue
            }
        }

        guard let certPath, !certPath.isEmpty, let keyPath, !keyPath.isEmpty else {
            throw BackendError.launchFailed("TLS provisioning script did not return cert/key paths.")
        }
        return PairingTLSConfig(certPath: certPath, keyPath: keyPath)
    }
    
    /// Finds the Python environment and project path
    private func handleProcessTermination(for ref: ProcessRef, status: Int32) {
        guard processRef === ref else { return }
        processRef = nil
        endpointURL = nil
        authToken = nil
        serverReadyNotified = false
        let details = ref.diagnosticOutput
        updateState(.failed(BackendError.processExited(status, details).localizedDescription))
    }

    private func failLaunch(for ref: ProcessRef, message: String) {
        guard processRef === ref else { return }
        processRef = nil
        endpointURL = nil
        authToken = nil
        serverReadyNotified = false
        ref.requestTermination()
        updateState(.failed(message))
    }

    /// UserDefaults key for the last-known-good project root.  Persisted
    /// on a successful lookup so later launches (e.g. double-clicking the
    /// built .app from Finder) can still find the repo even without the
    /// Xcode scheme's `AI_AGENT_PROJECT_ROOT` env var.
    private nonisolated static let persistedProjectRootKey = "AIAgent.backend.projectRoot"

    private nonisolated func findPythonEnvironment() async throws -> (pythonPath: String, projectPath: String) {
        let fileManager = FileManager.default

        if InstalledBackend.isPackaged {
            let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: false)
            return try InstalledBackend.resolve(resources: Bundle.main.resourceURL,
                                                applicationSupport: support)
        }

        // 1. Scheme / environment override (Xcode Run path).
        if let configuredRoot = ProcessInfo.processInfo.environment["AI_AGENT_PROJECT_ROOT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredRoot.isEmpty {
            let rootURL = URL(fileURLWithPath: configuredRoot).standardizedFileURL
            if fileManager.fileExists(atPath: rootURL.appendingPathComponent("pyproject.toml").path) {
                let pythonPath = try await resolvePythonPath(root: rootURL, fileManager: fileManager)
                Self.persistProjectRoot(rootURL.path)
                return (pythonPath, rootURL.path)
            }
            // Env var pointed somewhere invalid — fall through to the other
            // lookup strategies instead of failing immediately.
        }

        // 2. Walk up from the bundle executable (works for dev builds run
        //    out of the source tree; fails for DerivedData / installed .app).
        let executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
        var searchPath = executableURL.deletingLastPathComponent()
        var attempts = 0
        while attempts < 10 {
            let pyprojectPath = searchPath.appendingPathComponent("pyproject.toml")
            if fileManager.fileExists(atPath: pyprojectPath.path) {
                let pythonPath = try await resolvePythonPath(root: searchPath, fileManager: fileManager)
                Self.persistProjectRoot(searchPath.path)
                return (pythonPath, searchPath.path)
            }
            searchPath = searchPath.deletingLastPathComponent()
            attempts += 1
        }

        // 3. Fall back to the last-known-good root persisted from a prior
        //    successful launch.  This is the path that lets a user run the
        //    built .app from Finder after at least one Xcode launch.
        if let persisted = Self.loadPersistedProjectRoot() {
            let rootURL = URL(fileURLWithPath: persisted).standardizedFileURL
            if fileManager.fileExists(atPath: rootURL.appendingPathComponent("pyproject.toml").path) {
                let pythonPath = try await resolvePythonPath(root: rootURL, fileManager: fileManager)
                return (pythonPath, rootURL.path)
            }
            // Persisted root has moved/disappeared; clear it so we don't
            // retry the same dead path on every launch.
            Self.clearPersistedProjectRoot()
        }

        throw BackendError.projectNotFound
    }

    private nonisolated static func persistProjectRoot(_ path: String) {
        UserDefaults.standard.set(path, forKey: persistedProjectRootKey)
    }

    private nonisolated static func loadPersistedProjectRoot() -> String? {
        guard let path = UserDefaults.standard.string(forKey: persistedProjectRootKey),
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return path
    }

    private nonisolated static func clearPersistedProjectRoot() {
        UserDefaults.standard.removeObject(forKey: persistedProjectRootKey)
    }

    private nonisolated func resolvePythonPath(
        root: URL,
        fileManager: FileManager
    ) async throws -> String {
        let venvPython = root.appendingPathComponent(".venv/bin/python").path
        let venvPython3 = root.appendingPathComponent(".venv/bin/python3").path
        if fileManager.fileExists(atPath: venvPython) {
            return venvPython
        }
        if fileManager.fileExists(atPath: venvPython3) {
            return venvPython3
        }
        // Poetry path — let launchFailed messages propagate verbatim so
        // the user sees the real remediation (e.g. "install poetry")
        // instead of a double-wrapped "Failed to start backend: …".
        if let poetry = try await findPoetryPython(in: root.path) {
            return poetry
        }
        throw BackendError.pythonNotFound
    }

    /// Common macOS locations where `poetry` is installed.  When the
    /// app is launched from Finder/Xcode/launchd it inherits a minimal
    /// PATH (`/usr/bin:/bin:/usr/sbin:/sbin`) that excludes all of these.
    private nonisolated static let poetrySearchDirectories: [String] = {
        let home = NSHomeDirectory()
        return [
            "/opt/homebrew/bin",                           // Homebrew (Apple Silicon)
            "/usr/local/bin",                              // Homebrew (Intel)
            "\(home)/.local/bin",                          // pipx / official installer
            "\(home)/.local/share/pypoetry/venv/bin",      // official installer alt path
            "\(home)/.pyenv/shims",                        // pyenv
            "\(home)/.asdf/shims",                         // asdf
        ]
    }()

    /// Resolves `poetry` to an absolute path by checking known install
    /// locations directly.  Returns nil if no executable is found.
    private nonisolated static func resolvePoetryExecutable(fileManager: FileManager) -> String? {
        for directory in poetrySearchDirectories {
            let candidate = "\(directory)/poetry"
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Returns the process environment augmented with the known poetry/
    /// Homebrew install locations on PATH so `env poetry …` can find the
    /// binary even when the app was launched from a GUI context.
    private nonisolated static func augmentedShellEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let existing = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let existingComponents = Set(existing.split(separator: ":").map(String.init))
        let additions = poetrySearchDirectories.filter { !existingComponents.contains($0) }
        if !additions.isEmpty {
            environment["PATH"] = (additions + [existing]).joined(separator: ":")
        }
        return environment
    }

    /// Finds Poetry-managed Python environment
    private nonisolated func findPoetryPython(in projectPath: String) async throws -> String? {
        let fileManager = FileManager.default
        let environment = Self.augmentedShellEnvironment()

        // Prefer calling poetry by absolute path — more reliable than
        // relying on `/usr/bin/env` walking the PATH we just augmented.
        let executableURL: URL
        let arguments: [String]
        if let direct = Self.resolvePoetryExecutable(fileManager: fileManager) {
            executableURL = URL(fileURLWithPath: direct)
            arguments = ["env", "info", "-p"]
        } else {
            executableURL = URL(fileURLWithPath: "/usr/bin/env")
            arguments = ["poetry", "env", "info", "-p"]
        }

        let result: CapturedProcessResult
        do {
            result = try await ChildProcessCapture.run(
                executableURL: executableURL,
                arguments: arguments,
                currentDirectoryURL: URL(fileURLWithPath: projectPath),
                environment: environment
            )
        } catch {
            // Process.run() itself threw — almost always because the
            // executable doesn't exist.  Surface a user-actionable hint.
            throw BackendError.launchFailed(
                "`poetry` was not found.  Install it with `brew install poetry` " +
                "or `pipx install poetry`, then relaunch AI Agent."
            )
        }

        let stderrText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.terminationStatus != 0 {
            // `env: poetry: No such file or directory` — poetry isn't
            // installed (common when the app is launched from Finder/
            // Xcode, since launchd's inherited PATH is minimal).
            let isMissingExecutable =
                stderrText.contains("env: poetry") ||
                stderrText.contains("command not found") ||
                stderrText.lowercased().contains("no such file")
            if isMissingExecutable {
                throw BackendError.launchFailed(
                    "`poetry` is not installed.  Install it with " +
                    "`brew install poetry` or `pipx install poetry`, " +
                    "then run `poetry install` in the project folder."
                )
            }
            let reason = stderrText.isEmpty ? "unknown poetry error" : stderrText
            throw BackendError.launchFailed(reason)
        }

        let envPath = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !envPath.isEmpty {
            return envPath + "/bin/python"
        }

        return nil
    }
    
    private func handleReadyOutput(_ string: String, for ref: ProcessRef) {
        guard processRef === ref, string.contains("IPC Server started"),
              let endpointURL else { return }
        do {
            try notifyServerReady(endpointURL)
        } catch {
            failLaunch(for: ref, message: error.localizedDescription)
        }
    }

    private func waitForServerReady(
        timeout: TimeInterval,
        attemptID: UUID,
        diagnostics: ProcessRef?
    ) async throws {
        let startTime = Date()

        while Date().timeIntervalSince(startTime) < timeout {
            try Task.checkCancellation()
            guard launchID == attemptID else { throw CancellationError() }
            if case .failed(let message) = state {
                throw BackendError.launchFailed(message)
            }
            if serverReadyNotified {
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)  // 100ms
        }

        throw BackendError.socketTimeout(diagnostics?.diagnosticOutput ?? "")
    }

    private func notifyServerReady(_ endpointURL: String) throws {
        guard !serverReadyNotified else { return }
        guard let authToken, !authToken.isEmpty else {
            throw BackendError.launchFailed("Missing backend auth token during startup")
        }
        serverReadyNotified = true
        onServerReady?(.init(endpointURL: endpointURL, authToken: authToken))
    }

    private nonisolated static func resolveEndpointURL(_ rawURL: String?) throws -> URL {
        if let rawURL = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            let invalid = BackendError.launchFailed(
                "Use a loopback WebSocket address with no credentials, path, query or fragment.")
            guard var parts = URLComponents(string: rawURL),
                  let scheme = parts.scheme?.lowercased(),
                  ["ws", "wss"].contains(scheme),
                  let rawHost = parts.host?.lowercased(),
                  parts.user == nil, parts.password == nil,
                  parts.path.isEmpty || parts.path == "/",
                  parts.query == nil, parts.fragment == nil else { throw invalid }
            let host = rawHost == "[::1]" ? "::1" : rawHost
            let port = parts.port ?? 8765
            guard ["127.0.0.1", "localhost", "::1"].contains(host),
                  (1...65535).contains(port) else { throw invalid }
            parts.scheme = scheme
            parts.host = host == "::1" ? "[::1]" : "127.0.0.1"
            parts.port = port
            parts.path = ""
            guard let endpoint = parts.url else { throw invalid }
            return endpoint
        }

        let port = findAvailableLoopbackPort()
        return URL(string: "ws://127.0.0.1:\(port)")!
    }

    private nonisolated static func findAvailableLoopbackPort() -> Int {
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return 8765 }
        defer { Darwin.close(socketFD) }

        var value: Int32 = 1
        _ = withUnsafePointer(to: &value) {
            setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, $0, socklen_t(MemoryLayout<Int32>.size))
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        guard bindResult == 0 else { return 8765 }

        var boundAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.stride)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(socketFD, $0, &length)
            }
        }
        guard nameResult == 0 else { return 8765 }
        return Int(UInt16(bigEndian: boundAddress.sin_port))
    }
}

// MARK: - Process Reference Wrapper

/// Thread-safe wrapper for Process to handle cross-isolation access
final class ProcessRef: @unchecked Sendable {
    private var process: Process?
    private var terminationRequested = false
    private var errorTail = ""
    private let lock = NSLock()

    var onTermination: (@Sendable (Int32) -> Void)?
    var onOutput: (@Sendable (String) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    var diagnosticOutput: String {
        lock.lock()
        defer { lock.unlock() }
        return errorTail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drain both pipes concurrently. Frame lines before decoding, since reads may
    /// split readiness messages or UTF-8 scalars. Keep a bounded diagnostic tail.
    private func drain(
        _ handle: FileHandle,
        isError: Bool,
        secrets: [String],
        callback: (@Sendable (String) -> Void)?
    ) {
        defer { try? handle.close() }
        var pending = Data()
        func emit(_ data: Data) {
            var text = String(decoding: data, as: UTF8.self)
            for secret in secrets { text = text.replacingOccurrences(of: secret, with: "[REDACTED]") }
            if isError {
                lock.lock()
                errorTail = String((errorTail + text).suffix(4096))
                lock.unlock()
            }
            callback?(text)
        }
        while true {
            // read(upToCount:) can wait to fill its buffer on Darwin pipes.
            // availableData returns the bytes available now, so readiness
            // is delivered while the long-running backend is still alive.
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                let end = pending.index(after: newline)
                emit(Data(pending[..<end]))
                pending.removeSubrange(..<end)
            }
            if pending.count > 16384 {
                pending.removeFirst(pending.count - 16384)
            }
        }
        if !pending.isEmpty { emit(pending) }
    }

    func startProcess(
        pythonPath: String,
        projectPath: String,
        arguments: [String],
        extraEnvironment: [String: String],
        removingEnvironment: [String] = [],
        stdinSecret: String? = nil,
        redactingSecrets: [String] = []
    ) async -> Result<Int32, Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let child = Process()
                child.executableURL = URL(fileURLWithPath: pythonPath)
                child.arguments = arguments
                child.currentDirectoryURL = URL(fileURLWithPath: projectPath)
                var env = ProcessInfo.processInfo.environment
                env["PYTHONUNBUFFERED"] = "1"
                for name in removingEnvironment { env.removeValue(forKey: name) }
                env.merge(extraEnvironment) { _, new in new }
                child.environment = env
                var secrets = ["GOOGLE_API_KEY", "GEMINI_API_KEY", "AI_AGENT_IPC_AUTH_TOKEN"]
                    .compactMap { env[$0] }.filter { !$0.isEmpty }
                if let stdinSecret, !stdinSecret.isEmpty { secrets.append(stdinSecret) }
                secrets.append(contentsOf: redactingSecrets.filter { !$0.isEmpty })
                let stdout = Pipe()
                let stderr = Pipe()
                child.standardOutput = stdout
                child.standardError = stderr
                // The secret travels through a private pipe; with none, the
                // child gets /dev/null rather than inheriting the app's stdin.
                let stdinPipe: Pipe? = stdinSecret == nil ? nil : Pipe()
                child.standardInput = stdinPipe ?? FileHandle.nullDevice
                let drained = DispatchGroup()
                let outputCallback = onOutput
                let errorCallback = onError
                let terminationCallback = onTermination

                // Register before run() so even an immediately exiting child waits
                // for its final stderr bytes before reporting the failure.
                drained.enter()
                drained.enter()
                child.terminationHandler = { [weak self] process in
                    let status = process.terminationStatus
                    drained.notify(queue: .global(qos: .userInitiated)) {
                        guard let self else { return }
                        self.lock.lock()
                        self.process = nil
                        let notify = !self.terminationRequested
                        self.lock.unlock()
                        if notify { terminationCallback?(status) }
                    }
                }
                lock.lock()
                guard !terminationRequested else {
                    lock.unlock()
                    child.terminationHandler = nil
                    try? stdout.fileHandleForReading.close()
                    try? stdout.fileHandleForWriting.close()
                    try? stderr.fileHandleForReading.close()
                    try? stderr.fileHandleForWriting.close()
                    try? stdinPipe?.fileHandleForReading.close()
                    try? stdinPipe?.fileHandleForWriting.close()
                    continuation.resume(returning: .failure(CancellationError()))
                    return
                }
                do {
                    try child.run()
                    process = child
                    let pid = child.processIdentifier
                    lock.unlock()
                    try? stdout.fileHandleForWriting.close()
                    try? stderr.fileHandleForWriting.close()
                    var handoffFailed = false
                    if let stdinPipe, let stdinSecret {
                        // One bounded line, then EOF; never silently run without the credential.
                        try? stdinPipe.fileHandleForReading.close()
                        do {
                            try stdinPipe.fileHandleForWriting.write(contentsOf: Data((stdinSecret + "\n").utf8))
                        } catch { handoffFailed = true }
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                    DispatchQueue.global(qos: .utility).async { [self] in
                        drain(stdout.fileHandleForReading, isError: false, secrets: secrets, callback: outputCallback)
                        drained.leave()
                    }
                    DispatchQueue.global(qos: .utility).async { [self] in
                        drain(stderr.fileHandleForReading, isError: true, secrets: secrets, callback: errorCallback)
                        drained.leave()
                    }
                    if handoffFailed {
                        requestTermination()
                        continuation.resume(returning: .failure(BackendError.launchFailed("Private launch handoff failed.")))
                    } else {
                        continuation.resume(returning: .success(pid))
                    }
                } catch {
                    lock.unlock()
                    child.terminationHandler = nil
                    try? stdout.fileHandleForReading.close()
                    try? stdout.fileHandleForWriting.close()
                    try? stderr.fileHandleForReading.close()
                    try? stderr.fileHandleForWriting.close()
                    try? stdinPipe?.fileHandleForReading.close()
                    try? stdinPipe?.fileHandleForWriting.close()
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }

    func requestTermination(gracePeriod: TimeInterval = 2.0) {
        lock.lock()
        terminationRequested = true
        let child = process
        lock.unlock()
        guard let child else { return }
        // Reader tasks own the read handles and close them after EOF. Closing a
        // handle concurrently with a blocking read can crash Foundation.
        DispatchQueue.global(qos: .utility).async {
            guard child.isRunning else { return }
            child.terminate()
            let deadline = Date().addingTimeInterval(gracePeriod)
            while child.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        }
    }
}

// MARK: - Errors

enum BackendError: Error, LocalizedError, Sendable {
    case projectNotFound
    case incompleteInstallation
    case pythonNotFound
    case launchFailed(String)
    /// Readiness was never observed within the timeout. Carries the child's
    /// captured stderr tail: a backend that died on a config error can lose the
    /// race between its termination callback and this timeout, and without the
    /// tail the user is told only "did not start in time" while the real reason
    /// (an invalid API key, say) sits unread on the child's stderr.
    case socketTimeout(String)
    case processExited(Int32, String)

    var errorDescription: String? {
        switch self {
        case .projectNotFound:
            return "Could not find project root (pyproject.toml)"
        case .incompleteInstallation:
            return "The installed backend is missing or incomplete. Reinstall AIAgent on this Mac."
        case .pythonNotFound:
            return "Could not find Python interpreter"
        case .launchFailed(let reason):
            // Already actionable (re-wrapped from a state failure): keep the
            // reason first — the startup dialog only shows the opening lines.
            if reason.hasPrefix(Self.auditIntegrityHint)
                || reason.hasPrefix(Self.apiKeyRejectedHint) { return reason }
            return "Failed to start backend: \(reason)"
        case .socketTimeout(let details):
            return Self.compose(headline: "Backend server did not start in time", details: details)
        case .processExited(let status, let details):
            return Self.compose(headline: "Backend exited with code \(status)", details: details)
        }
    }

    static let apiKeyRejectedHint =
        "Google rejected the Gemini API key. Open Settings to enter a working key."

    static let auditIntegrityHint =
        "Audit history could not be verified. Backend stopped; original file preserved. Recovery is required."

    /// Actionable reason first, then the headline, then the raw stderr tail.
    private static func compose(headline: String, details: String) -> String {
        var parts: [String] = []
        if details.contains("Audit hash-chain mismatch at event #") {
            parts.append(auditIntegrityHint)
        } else if isAPIKeyRejection(details) {
            parts.append(apiKeyRejectedHint)
        }
        parts.append(headline)
        if !details.isEmpty { parts.append(details) }
        return parts.joined(separator: "\n\n")
    }

    private static func isAPIKeyRejection(_ details: String) -> Bool {
        details.contains("401")
            || details.contains("UNAUTHENTICATED")
            || details.contains("API_KEY_INVALID")
            || details.contains("ACCESS_TOKEN_TYPE_UNSUPPORTED")
            || details.contains("API key not valid")
    }
}

// MARK: - State Extensions

extension BackendLauncher.State {
    var isFailed: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
    
    var errorMessage: String? {
        if case .failed(let message) = self {
            return message
        }
        return nil
    }
}
#endif
