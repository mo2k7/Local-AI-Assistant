#if os(macOS)
import AgentVM
import CryptoKit
import Foundation
import HelperCore
import LocalAuthentication
import ServiceManagement

/// Runs the agent's `mac` host commands (Full Access) through the privileged helper.
protocol HostCommandRunning: AnyObject {
    @MainActor func run(runId: String, argv: [String], asRoot: Bool, cwd: String?, stdin: Data) async -> BridgeReply
    @MainActor func stop(vmRunId: String) async
}

/// The app side of the Full Access helper (agent environment, Phase G).
///
/// - The owner turns it on in Settings: `SMAppService.daemon` registers the LaunchDaemon in
///   the app bundle, and macOS asks for approval in System Settings › Login Items.
/// - The helper serves only this app (code-signing requirement, same team), and this app
///   talks only to the helper (the same check the other way).
/// - Host commands need Full Access for this app process: a token signed with a Secure
///   Enclave key, which needs the owner's Touch ID or login password, once per app launch
///   (and again after Full is turned off or ⌘⌥Esc). The helper pins that key's public half.
@MainActor
final class FullAccessHelper: HostCommandRunning {
    static let shared = FullAccessHelper()

    enum Registration: Equatable {
        case off, needsApproval, on, unavailable(String)
    }

    private let registration: any HelperRegistering
    private let connect: @MainActor () -> (any HelperLink)?
    private let signer: any OwnerTokenSigning
    private var link: (any HelperLink)?
    private var helperRuns: [String: Set<String>] = [:]
    private var serial = 0

    init(registration: any HelperRegistering = SMAppServiceRegistration(),
         connect: @escaping @MainActor () -> (any HelperLink)? = { XPCHelperLink.make() },
         signer: any OwnerTokenSigning = SecureEnclaveTokenSigner()) {
        self.registration = registration
        self.connect = connect
        self.signer = signer
    }

    // MARK: Settings

    var status: Registration { registration.status }

    /// Registers the helper; macOS then asks the owner to allow it in Login Items.
    func enable() throws {
        try registration.register()
    }

    func disable() async throws {
        await revoke()
        link = nil
        try await registration.unregister()
    }

    func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: Full Access

    /// `access.changed` to anything but Full (any workspace) voids the helper's token: the
    /// next host command asks for Touch ID again.
    static func observe(_ event: IPCSystemEvent) {
        guard voidsFull(event) else { return }
        Task { await shared.revoke() }
    }

    nonisolated static func voidsFull(_ event: IPCSystemEvent) -> Bool {
        event.domain == "access" && event.action == "changed" && event.payload["mode"] as? String != "full"
    }

    /// Leaving Full, ⌘⌥Esc: every token so far is void; the next command asks again.
    func revoke() async {
        guard let link = link ?? (registration.status == .on ? connect() : nil) else { return }
        await link.revoke()
    }

    func run(runId: String, argv: [String], asRoot: Bool, cwd: String?, stdin: Data) async -> BridgeReply {
        switch registration.status {
        case .on: break
        case .needsApproval:
            return .refused("mac: the Full Access helper is waiting for your approval in System Settings › "
                            + "General › Login Items", code: 127)
        case .off, .unavailable:
            return .refused("mac: running Mac commands needs the Full Access helper; turn it on in Settings", code: 127)
        }
        guard let link = link ?? connect() else {
            return .refused("mac: the Full Access helper isn't reachable (the app isn't signed with a team)", code: 127)
        }
        self.link = link
        if let why = await ensureFull(link) { return .refused("mac: \(why)") }
        serial += 1
        let helperRunId = "\(Self.safe(runId))-\(serial)"
        helperRuns[runId, default: []].insert(helperRunId)
        defer {
            helperRuns[runId]?.remove(helperRunId)
            if helperRuns[runId]?.isEmpty == true { helperRuns[runId] = nil }
        }
        let request = HostRunRequest(runId: helperRunId, argv: argv,
                                     cwd: cwd ?? FileManager.default.homeDirectoryForCurrentUser.path,
                                     asRoot: asRoot, stdin: stdin, timeoutS: HostRunRequest.maxTimeout)
        guard let reply = await link.run(request) else {
            self.link = nil
            return .refused("mac: the Full Access helper stopped answering", code: 127)
        }
        if let error = reply.error { return .refused("mac: \(error)") }
        let code = reply.exitCode ?? (reply.signal.map { 128 + $0 } ?? 1)
        return BridgeReply(stdout: reply.stdout, stderr: reply.stderr, code: code)
    }

    /// The VM command a `mac` call came from ended: its host commands end too.
    func stop(vmRunId: String) async {
        guard let ids = helperRuns.removeValue(forKey: vmRunId), let link else { return }
        for id in ids { await link.stop(runId: id) }
    }

    /// Enrolls the owner key once, then starts Full for this process with Touch ID.
    private func ensureFull(_ link: any HelperLink) async -> String? {
        guard let status = await link.status() else { return "the Full Access helper isn't answering" }
        if status.full { return nil }
        do {
            if !status.enrolled, let why = await link.enroll(try signer.publicKeySPKI()) { return why }
            var nonce = [UInt8](repeating: 0, count: 24)
            guard SecRandomCopyBytes(kSecRandomDefault, nonce.count, &nonce) == errSecSuccess else {
                return "no randomness for the Full Access token"
            }
            let token = FullToken(issuedAtMs: Int64(Date().timeIntervalSince1970 * 1000), epoch: status.epoch,
                                  appPID: getpid(), nonce: nonce.map { String(format: "%02x", $0) }.joined())
            let bytes = try token.encoded()
            let signature = try await signer.sign(bytes, reason: "let the agent run commands on your Mac with Full Access")
            return await link.beginFull(token: bytes, signature: signature)
        } catch OwnerTokenError.cancelled {
            return "you didn't confirm Full Access with Touch ID, so nothing ran"
        } catch {
            return "Full Access couldn't be confirmed (\(error.localizedDescription))"
        }
    }

    static func safe(_ id: String) -> String {
        String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            .prefix(96).map(Character.init))
    }
}

// MARK: Registration (SMAppService)

protocol HelperRegistering: Sendable {
    var status: FullAccessHelper.Registration { get }
    func register() throws
    func unregister() async throws
}

struct SMAppServiceRegistration: HelperRegistering {
    private var service: SMAppService { SMAppService.daemon(plistName: HelperIdentity.plistName) }

    var status: FullAccessHelper.Registration {
        switch service.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notRegistered: return .off
        case .notFound: return .unavailable("the helper isn't in this app bundle")
        @unknown default: return .unavailable("unknown helper state")
        }
    }

    func register() throws { try service.register() }
    func unregister() async throws { try await service.unregister() }
}

// MARK: The XPC link

protocol HelperLink: AnyObject, Sendable {
    func status() async -> HelperState.Status?
    func enroll(_ spki: Data) async -> String?
    func beginFull(token: Data, signature: Data) async -> String?
    func revoke() async
    func run(_ request: HostRunRequest) async -> HostRunReply?
    func stop(runId: String) async
}

final class XPCHelperLink: HelperLink, @unchecked Sendable {
    private let connection: NSXPCConnection

    /// Nil when this app has no team to pin the helper to (an ad-hoc build).
    static func make() -> XPCHelperLink? {
        guard let requirement = HelperIdentity.requirement(identifier: HelperIdentity.helperIdentifier,
                                                           teamID: HelperIdentity.ownTeamID()) else { return nil }
        let connection = NSXPCConnection(machServiceName: HelperIdentity.machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: AIAgentHelperXPC.self)
        connection.setCodeSigningRequirement(requirement)
        connection.resume()
        return XPCHelperLink(connection: connection)
    }

    private init(connection: NSXPCConnection) {
        self.connection = connection
    }

    deinit { connection.invalidate() }

    /// One call: the reply, or `fallback` if the connection fails (never hangs on an error).
    private func call<T: Sendable>(_ fallback: T, _ body: (AIAgentHelperXPC, @escaping @Sendable (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            let once = Once(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.resume(fallback) }
            guard let helper = proxy as? AIAgentHelperXPC else { return once.resume(fallback) }
            body(helper) { once.resume($0) }
        }
    }

    func status() async -> HelperState.Status? {
        await call(nil) { helper, done in
            helper.status { done(try? JSONDecoder().decode(HelperState.Status.self, from: $0)) }
        }
    }

    func enroll(_ spki: Data) async -> String? {
        await call("the Full Access helper isn't answering") { helper, done in helper.enroll(ownerKey: spki, reply: done) }
    }

    func beginFull(token: Data, signature: Data) async -> String? {
        await call("the Full Access helper isn't answering") { helper, done in
            helper.beginFull(token: token, signature: signature, reply: done)
        }
    }

    func revoke() async {
        await call(()) { helper, done in helper.revoke { done(()) } }
    }

    func run(_ request: HostRunRequest) async -> HostRunReply? {
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        return await call(nil) { helper, done in
            helper.runHost(data) { done(try? JSONDecoder().decode(HostRunReply.self, from: $0)) }
        }
    }

    func stop(runId: String) async {
        await call(()) { helper, done in helper.stop(runId: runId) { done(()) } }
    }
}

/// Resumes a continuation exactly once (a reply and an error handler may both fire).
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        let pending = lock.withLock { () -> CheckedContinuation<T, Never>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

// MARK: The owner's token key

enum OwnerTokenError: Error { case cancelled, unavailable, keychain(OSStatus) }

protocol OwnerTokenSigning: Sendable {
    func publicKeySPKI() throws -> Data
    /// Asks for Touch ID (or the login password) and signs `data`.
    func sign(_ data: Data, reason: String) async throws -> Data
}

/// A Secure Enclave P-256 key that only signs after the owner's presence; its wrapped form
/// is kept in the keychain (useless off this Mac's Secure Enclave).
struct SecureEnclaveTokenSigner: OwnerTokenSigning {
    static let service = "com.aiagent.helper.owner-key"
    static let account = "full-access-token-key.v1"

    private func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                            [.privateKeyUsage, .userPresence], &error) else {
            throw error?.takeRetainedValue() ?? OwnerTokenError.unavailable
        }
        return control
    }

    private func storedBlob() -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    private func key(context: LAContext? = nil) throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard SecureEnclave.isAvailable else { throw OwnerTokenError.unavailable }
        if let blob = storedBlob() {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: accessControl(),
                                                           authenticationContext: context)
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                  kSecValueData as String: key.dataRepresentation]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw OwnerTokenError.keychain(status) }
        return key
    }

    func publicKeySPKI() throws -> Data {
        try key().publicKey.derRepresentation
    }

    func sign(_ data: Data, reason: String) async throws -> Data {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        let control = try accessControl()
        let granted: Bool = await withCheckedContinuation { continuation in
            context.evaluateAccessControl(control, operation: .useKeySign, localizedReason: reason) { ok, _ in
                continuation.resume(returning: ok)
            }
        }
        guard granted else { throw OwnerTokenError.cancelled }
        defer { context.invalidate() }
        return try key(context: context).signature(for: data).derRepresentation
    }
}
#endif
