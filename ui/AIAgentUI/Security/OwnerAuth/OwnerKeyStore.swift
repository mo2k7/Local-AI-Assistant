import Foundation
import CryptoKit
#if os(macOS)
import Security
import LocalAuthentication
#endif

protocol OwnerSigningKey: Sendable {
    var publicKeySPKI: Data { get }
    var fingerprint: String { get }
    func sign(_ payload: Data, context: OwnerPresenceContext) throws -> Data
}
protocol OwnerKeyFactory: Sendable {
    var isAvailable: Bool { get }
    func makeKey() throws -> (key: any OwnerSigningKey, blob: Data)
    func restore(blob: Data) throws -> any OwnerSigningKey
}
enum OwnerLocalKey: Sendable { case none, key(any OwnerSigningKey), unusable(String) }
protocol OwnerKeyStoring: AnyObject, Sendable {
    var factoryIsAvailable: Bool { get }
    func load(staging: Bool) async -> OwnerLocalKey
    func create(staging: Bool) async throws -> any OwnerSigningKey
    func promoteStaging() async throws
    func discardStaging() async
}
#if os(macOS)
enum OwnerKeyAccess {
    static func control() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [.privateKeyUsage, .userPresence], &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "OwnerKeyAccess", code: 1)
        }
        return control
    }
}
/// Unwired until the signed app's Secure Enclave/presence hardware gate passes.
struct SecureEnclaveKeyFactory: OwnerKeyFactory {
    var isAvailable: Bool { SecureEnclave.isAvailable }
    func makeKey() throws -> (key: any OwnerSigningKey, blob: Data) {
        guard isAvailable else { throw OwnerKeyStore.Failure.unsupported }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false,
            accessControl: OwnerKeyAccess.control())
        return (SecureOwnerKey(blob: key.dataRepresentation, publicKeySPKI: key.publicKey.derRepresentation), key.dataRepresentation)
    }
    func restore(blob: Data) throws -> any OwnerSigningKey {
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        return SecureOwnerKey(blob: blob, publicKeySPKI: key.publicKey.derRepresentation)
    }
    private struct SecureOwnerKey: OwnerSigningKey {
        let blob: Data
        let publicKeySPKI: Data
        var fingerprint: String { OwnerAuthCanonical.keyFingerprint(spkiDER: publicKeySPKI) }
        func sign(_ payload: Data, context: OwnerPresenceContext) throws -> Data {
            guard let la = context.laContext else { throw OwnerPresenceContext.Failure.consumed }
            try context.noteSignature()
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: la)
            return try key.signature(for: payload).derRepresentation
        }
    }
}
/// All synchronous Keychain work is serialized on an actor, away from the UI actor.
actor OwnerKeyStore: OwnerKeyStoring {
    static let service = "com.aiagent.owner-auth"
    static let account = "owner-signing-key.v1"
    static let stagingAccount = "owner-signing-key.v1.next"
    static let label = "AI Agent owner confirmation key"
    nonisolated let factoryIsAvailable: Bool
    private let keychain: any KeychainItemOperations
    private let factory: any OwnerKeyFactory
    enum Failure: Error { case unsupported, keychain(OSStatus), corrupt, missing }
    private struct Record: Codable {
        let v: Int; let kind: String; let blob_b64: String; let spki_b64: String; let created_at_ms: Int64
    }
    init(keychain: any KeychainItemOperations, factory: any OwnerKeyFactory) {
        self.keychain = keychain; self.factory = factory; factoryIsAvailable = factory.isAvailable
    }
    private func query(staging: Bool) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: staging ? Self.stagingAccount : Self.account,
         kSecAttrSynchronizable as String: false, kSecUseAuthenticationContext as String: context]
    }
    private func read(staging: Bool) throws -> Data? {
        var q = query(staging: staging); q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        // Never trigger a Keychain ACL prompt from a status/load operation.
        var result: AnyObject?
        let status = keychain.copyMatching(q, result: &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data else { throw Failure.corrupt }
        return data
    }
    private func write(_ data: Data, staging: Bool) throws {
        var attributes = query(staging: staging)
        attributes[kSecAttrLabel as String] = Self.label
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = data
        let status = keychain.add(attributes)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard try read(staging: staging) == data else { throw Failure.corrupt }
    }
    func load(staging: Bool = false) async -> OwnerLocalKey {
        do {
            guard let data = try read(staging: staging) else { return .none }
            guard data.count <= 16_384, let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.v == 1, record.kind == "secure_enclave",
                  let blob = Data(base64Encoded: record.blob_b64), let spki = Data(base64Encoded: record.spki_b64) else { return .unusable("corrupt") }
            let key: any OwnerSigningKey
            do { key = try factory.restore(blob: blob) } catch { return .unusable("unusable") }
            guard key.publicKeySPKI == spki else { return .unusable("corrupt") }
            return .key(key)
        } catch { return .unusable("unavailable") }
    }
    func create(staging: Bool) async throws -> any OwnerSigningKey {
        guard factoryIsAvailable else { throw Failure.unsupported }
        // Add-only: a damaged/locked or existing owner key is never overwritten.
        guard try read(staging: staging) == nil else { throw Failure.keychain(errSecDuplicateItem) }
        let (key, blob) = try factory.makeKey()
        let record = Record(v: 1, kind: "secure_enclave", blob_b64: blob.base64EncodedString(),
            spki_b64: key.publicKeySPKI.base64EncodedString(), created_at_ms: Int64(Date().timeIntervalSince1970 * 1000))
        try write(JSONEncoder().encode(record), staging: staging)
        return key
    }
    /// Recovery seam only. Rotation was removed by binding review L24.
    func promoteStaging() async throws {
        guard let staged = try read(staging: true) else { throw Failure.missing }
        guard case .key = await load(staging: true) else { throw Failure.corrupt }
        // Preserve the current item unless the replacement is fully validated.
        if try read(staging: false) != nil {
            let status = keychain.update(query(staging: false), attributesToUpdate: [kSecValueData as String: staged])
            guard status == errSecSuccess else { throw Failure.keychain(status) }
            guard try read(staging: false) == staged else { throw Failure.corrupt }
        } else { try write(staged, staging: false) }
        try erase(staging: true)
    }
    private func erase(staging: Bool) throws {
        let status = keychain.delete(query(staging: staging))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }
    func discardStaging() async { try? erase(staging: true) }
}
#endif
