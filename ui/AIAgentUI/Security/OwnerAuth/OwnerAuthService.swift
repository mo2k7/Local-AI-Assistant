import Foundation

enum OwnerAuthAvailability: Equatable, Sendable {
    case unknown, backendTooOld, asserted(registered: Bool), needsRegistration, noSecureEnclave
    case ready(keyFP: String), foreignKey(backendFP: String, local: String?), storeDamaged, unsupportedDevice
}
enum OwnerAuthFailureKind: Equatable, Sendable {
    case noSecureEnclave, foreignKey, storeDamaged, notConnected, presence, backend(String)
}
enum OwnerAuthOutcome: Equatable, Sendable { case signed, asserted, cancelled, failed(OwnerAuthFailureKind) }
enum OwnerAuthCopy {
    static let reasonApprove = "Confirm this exact change in AI Agent."
    static let reasonSetUp = "Set up owner confirmation in AI Agent."
}
@MainActor protocol OwnerAuthIPC: AnyObject {
    func ownerAuthStatus() async throws -> OwnerAuthStatusPayload
    func ownerAuthChallenge(method: String) async throws -> OwnerAuthChallengePayload
}

/// An independently testable signing engine, deliberately not installed in app call sites.
/// Enrollment requires the backend's P4/P8 launch-secret path and hardware proof first.
@MainActor final class OwnerAuthService {
    private(set) var availability: OwnerAuthAvailability = .unknown
    private(set) var lastResetAtMs: Int64?
    private let keys: (any OwnerKeyStoring)?
    private let makePresence: @MainActor () -> any OwnerPresenceChecking
    private let vault: OwnerProofVault
    private let now: () -> Date
    private weak var ipc: (any OwnerAuthIPC)?
    private var features: Set<String> = []
    private var connection = UUID()
    private var operation: UUID?
    private var presence: (any OwnerPresenceChecking)?
    private var pending: CheckedContinuation<OwnerPresenceResult, Never>?
    private var activeContext: OwnerPresenceContext?
    init(keys: (any OwnerKeyStoring)?, makePresence: @escaping @MainActor () -> any OwnerPresenceChecking,
         vault: OwnerProofVault, now: @escaping () -> Date) {
        self.keys = keys; self.makePresence = makePresence; self.vault = vault; self.now = now
    }
    func attach(_ ipc: any OwnerAuthIPC) { self.ipc = ipc }
    func connectionAuthenticated(features: Set<String>) async {
        connectionLost(); self.features = features
        await refresh()
    }
    func connectionLost() {
        connection = UUID(); cancelInFlight(); features = []; vault.discardAll(); availability = .unknown
    }
    func handleChanged(_ payload: [String: Any]) async {
        cancelInFlight(); vault.discardAll(); await refresh()
    }
    func refresh() async {
        #if !os(macOS)
        availability = .unsupportedDevice; return
        #else
        guard features.isSuperset(of: OwnerAuthMethods.features) else { availability = .backendTooOld; return }
        guard let ipc else { availability = .unknown; return }
        let id = connection
        do {
            let status = try await ipc.ownerAuthStatus()
            guard connection == id else { return }
            guard status.mode == "signed" || status.mode == "asserted" else { availability = .storeDamaged; return }
            lastResetAtMs = status.lastResetAtMs
            guard status.state != "damaged" else { availability = .storeDamaged; return }
            guard let keys else { availability = .unsupportedDevice; return }
            if case .key(let staged) = await keys.load(staging: true) {
                guard connection == id else { return }
                if status.state == "registered", staged.fingerprint == status.keyFP { try await keys.promoteStaging() }
                else { await keys.discardStaging() }
            }
            let local = await keys.load(staging: false)
            guard connection == id else { return }
            if status.state == "registered" {
                guard let fp = status.keyFP, status.keyKind == "secure_enclave" else { availability = .storeDamaged; return }
                guard case .key(let key) = local, key.fingerprint == fp else {
                    let localFP: String?; if case .key(let key) = local { localFP = key.fingerprint } else { localFP = nil }
                    availability = .foreignKey(backendFP: fp, local: localFP); return
                }
                availability = status.mode == "asserted" ? .asserted(registered: true) : .ready(keyFP: fp)
            } else if status.state == "unregistered" {
                availability = status.mode == "asserted" ? .asserted(registered: false)
                    : (keys.factoryIsAvailable ? .needsRegistration : .noSecureEnclave)
            } else { availability = .storeDamaged }
        } catch { if connection == id { availability = .storeDamaged } }
        #endif
    }
    func authorize(_ request: OwnerAuthRequest, reason: String) async -> OwnerAuthOutcome {
        let id = UUID()
        return await withTaskCancellationHandler {
            await authorize(request, reason: reason, attempt: id)
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.operation == id else { return }
                self.cancelInFlight()
            }
        }
    }
    private func authorize(_ request: OwnerAuthRequest, reason: String, attempt id: UUID) async -> OwnerAuthOutcome {
        guard !Task.isCancelled else { return .cancelled }
        guard request.method != "owner_auth.register" else { return .failed(.backend("enrollment_unavailable")) }
        guard operation == nil else { return .failed(.backend("busy")) }
        // The existing app keeps its legacy path until an explicitly wired authorizer lands.
        guard case .ready(let fp) = availability else {
            switch availability {
            case .foreignKey: return .failed(.foreignKey)
            case .storeDamaged: return .failed(.storeDamaged)
            case .noSecureEnclave, .unsupportedDevice: return .failed(.noSecureEnclave)
            case .needsRegistration: return .failed(.backend("enrollment_unavailable"))
            default: return .failed(.notConnected)
            }
        }
        guard reason == OwnerAuthCopy.reasonApprove, let keys, let ipc else { return .failed(.presence) }
        operation = id
        let connectionID = connection
        defer { if operation == id { operation = nil; presence = nil; activeContext = nil } }
        guard case .key(let key) = await keys.load(staging: false), key.fingerprint == fp else { return .failed(.foreignKey) }
        guard operation == id, connection == connectionID else { return .cancelled }
        let checker = makePresence(); presence = checker
        let result: OwnerPresenceResult = await withCheckedContinuation { continuation in
            pending = continuation
            checker.begin(reason: OwnerAuthCopy.reasonApprove) { [weak self] result in
                guard let self, self.operation == id else {
                    if case .granted(let context) = result { context.invalidate() }; return
                }
                let reply = self.pending; self.pending = nil; reply?.resume(returning: result)
            }
        }
        guard case .granted(let context) = result else {
            if case .cancelled = result { return .cancelled }; return .failed(.presence)
        }
        activeContext = context
        defer { context.invalidate() }
        guard operation == id, connection == connectionID, !Task.isCancelled else { return .cancelled }
        do {
            let challenge = try await ipc.ownerAuthChallenge(method: request.method)
            guard operation == id, connection == connectionID, !Task.isCancelled else { return .cancelled }
            guard challenge.keyFP == fp else {
                availability = .foreignKey(backendFP: challenge.keyFP ?? "", local: fp)
                vault.discardAll()
                return .failed(.foreignKey)
            }
            let ms = Int64(now().timeIntervalSince1970 * 1000)
            let nonceBytes = Array(challenge.nonce.utf8)
            guard challenge.method == request.method, challenge.ttlMs == 60_000,
                  challenge.expiresAtMs > ms, challenge.issuedAtMs >= ms - 30_000,
                  challenge.issuedAtMs <= ms + 30_000,
                  challenge.expiresAtMs == challenge.issuedAtMs + 60_000, nonceBytes.count == 47,
                  challenge.nonce.hasPrefix("oan-"), nonceBytes.dropFirst(4).allSatisfy({
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                  }) else { return .failed(.backend("invalid_challenge")) }
            let payload = try OwnerAuthCanonical.payload(method: request.method, paramsSHA256: request.paramsSHA256,
                nonce: challenge.nonce, issuedAtMs: ms)
            let signature = try await Task.detached(priority: .userInitiated) { try key.sign(payload, context: context) }.value
            context.invalidate()
            guard operation == id, connection == connectionID, !Task.isCancelled else { return .cancelled }
            vault.deposit(method: request.method, paramsSHA256: request.paramsSHA256,
                envelope: OwnerAuthEnvelope(nonce: challenge.nonce, issuedAtMs: ms, keyFP: fp, signatureDER: signature),
                expiresAt: Date(timeIntervalSince1970: Double(challenge.expiresAtMs) / 1000))
            return .signed
        } catch { return .failed(.backend("signing_failed")) }
    }
    func cancelInFlight() {
        operation = nil; presence?.cancel(); presence = nil; activeContext?.invalidate(); activeContext = nil
        let reply = pending; pending = nil; reply?.resume(returning: .cancelled)
    }
}
