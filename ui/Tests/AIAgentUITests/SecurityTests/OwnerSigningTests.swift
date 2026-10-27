#if os(macOS)
import Foundation
import CryptoKit
import Security
import Testing
@testable import AIAgentApp

private struct TestOwnerKey: OwnerSigningKey {
    let key: P256.Signing.PrivateKey
    var publicKeySPKI: Data { key.publicKey.derRepresentation }
    var fingerprint: String { OwnerAuthCanonical.keyFingerprint(spkiDER: publicKeySPKI) }
    func sign(_ payload: Data, context: OwnerPresenceContext) throws -> Data {
        try context.noteSignature()
        return try key.signature(for: payload).derRepresentation
    }
}
private struct TestOwnerFactory: OwnerKeyFactory {
    var isAvailable = true
    func makeKey() throws -> (key: any OwnerSigningKey, blob: Data) {
        let key = P256.Signing.PrivateKey()
        return (TestOwnerKey(key: key), key.rawRepresentation)
    }
    func restore(blob: Data) throws -> any OwnerSigningKey {
        TestOwnerKey(key: try P256.Signing.PrivateKey(rawRepresentation: blob))
    }
}
@MainActor private final class TestOwnerPresence: OwnerPresenceChecking {
    var result: OwnerPresenceResult = .granted(OwnerPresenceContext())
    var contexts: [OwnerPresenceContext] = []
    var cancelCalls = 0
    var deferReply = false
    var reply: (@MainActor (OwnerPresenceResult) -> Void)?
    func begin(reason: String, completion: @escaping @MainActor (OwnerPresenceResult) -> Void) {
        if case .granted(let context) = result { contexts.append(context) }
        if deferReply { reply = completion } else { completion(result) }
    }
    func cancel() { cancelCalls += 1 }
}
@MainActor private final class TestOwnerIPC: OwnerAuthIPC {
    var status: OwnerAuthStatusPayload
    var challenge: OwnerAuthChallengePayload
    var challengeCalls = 0
    var presence: TestOwnerPresence?
    init(fp: String, now: Date) {
        status = .init(mode: "signed", state: "registered", keyFP: fp, keyKind: "secure_enclave",
                       registeredAtMs: 1, via: "tofu", generation: 1, lastResetAtMs: nil,
                       challengeTTLms: 60_000, methods: Array(OwnerAuthMethods.all), unchanged: nil)
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        challenge = .init(nonce: "oan-" + String(repeating: "A", count: 43), method: "tool.confirm",
                          issuedAtMs: ms, expiresAtMs: ms + 60_000, ttlMs: 60_000, keyFP: fp)
    }
    func ownerAuthStatus() async throws -> OwnerAuthStatusPayload { status }
    func ownerAuthChallenge(method: String) async throws -> OwnerAuthChallengePayload {
        #expect(presence?.contexts.isEmpty == false)
        challengeCalls += 1
        return challenge
    }
}
@Suite("Owner signing foundations") struct OwnerSigningTests {
    @Test func keyStoreCoordinatesStagingAndLockedFailure() async throws {
        let memory = InMemoryKeychain()
        let store = OwnerKeyStore(keychain: memory, factory: TestOwnerFactory())
        if case .none = await store.load(staging: false) {} else { Issue.record("Expected absent") }
        let key = try await store.create(staging: true)
        let item = try #require(memory.storedItems.first)
        #expect(item[kSecAttrService as String] as? String == "com.aiagent.owner-auth")
        #expect(item[kSecAttrAccount as String] as? String == "owner-signing-key.v1.next")
        #expect(item[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(item[kSecUseDataProtectionKeychain as String] == nil)
        try await store.promoteStaging()
        if case .key(let loaded) = await store.load(staging: false) { #expect(loaded.fingerprint == key.fingerprint) }
        else { Issue.record("Expected promoted key") }
        #expect(memory.itemCount == 1)
        memory.force(.copyMatching, status: errSecInteractionNotAllowed)
        if case .unusable = await store.load(staging: false) {} else { Issue.record("Locked key must not appear absent") }
    }
    @Test func unsupportedFactoryDoesNotCreate() async {
        let memory = InMemoryKeychain()
        let store = OwnerKeyStore(keychain: memory, factory: TestOwnerFactory(isAvailable: false))
        do { _ = try await store.create(staging: false); Issue.record("Expected refusal") } catch {}
        #expect(memory.calls.isEmpty)
    }
    @Test func presenceContextIsSingleUse() throws {
        let context = OwnerPresenceContext()
        try context.noteSignature()
        #expect(throws: (any Error).self) { try context.noteSignature() }
        context.invalidate(); context.invalidate()
        #expect(context.invalidated)
        #expect(context.signaturesMade == 1)
    }
    @MainActor @Test func vaultBindsMethodExactParamsAndConsumesOnce() throws {
        let vault = OwnerProofVault()
        let params = ["allow": AnyCodable(true)]
        let request = try OwnerAuthRequest(method: "tool.confirm", params: params)
        let envelope = OwnerAuthEnvelope(nonce: "nonce", issuedAtMs: 1, keyFP: "fp", signatureDER: Data([1]))
        vault.deposit(method: request.method, paramsSHA256: request.paramsSHA256, envelope: envelope, expiresAt: .distantFuture)
        #expect(vault.take(method: "files.undo", params: params) == nil)
        #expect(vault.take(method: request.method, params: ["allow": AnyCodable(false)]) == nil)
        #expect(vault.take(method: request.method, params: params) == envelope)
        #expect(vault.take(method: request.method, params: params) == nil)
    }
    @MainActor @Test func readySignsExactRequestAndInvalidates() async throws {
        let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
        let key = try await store.create(staging: false)
        let now = Date()
        let presence = TestOwnerPresence()
        let ipc = TestOwnerIPC(fp: key.fingerprint, now: now); ipc.presence = presence
        let vault = OwnerProofVault()
        let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: vault, now: { now })
        service.attach(ipc)
        await service.connectionAuthenticated(features: OwnerAuthMethods.features)
        #expect(service.availability == .ready(keyFP: key.fingerprint))
        let params = ["allow": AnyCodable(true)]
        let request = try OwnerAuthRequest(method: "tool.confirm", params: params)
        #expect(await service.authorize(request, reason: OwnerAuthCopy.reasonApprove) == .signed)
        // The service runs on the frozen `now`; the vault must be read on the same clock (the
        // real one let the proof "expire" when a loaded machine stalled this test).
        let proof = try #require(vault.take(method: request.method, params: params, now: now))
        let payload = try OwnerAuthCanonical.payload(method: request.method, paramsSHA256: request.paramsSHA256, nonce: proof.nonce, issuedAtMs: proof.issuedAtMs)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: key.publicKeySPKI)
        #expect(publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: proof.signatureDER), for: payload))
        #expect(presence.contexts.first?.invalidated == true)
        #expect(presence.contexts.first?.signaturesMade == 1)
        #expect(ipc.challengeCalls == 1)
        service.connectionLost()
        #expect(service.availability == .unknown)
    }
    @MainActor @Test func cancellationFetchesNoChallenge() async throws {
        let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
        let key = try await store.create(staging: false)
        let presence = TestOwnerPresence(); presence.result = .cancelled
        let ipc = TestOwnerIPC(fp: key.fingerprint, now: Date())
        let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: OwnerProofVault(), now: Date.init)
        service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
        #expect(await service.authorize(try OwnerAuthRequest(method: "tool.confirm", params: [:]), reason: OwnerAuthCopy.reasonApprove) == .cancelled)
        #expect(ipc.challengeCalls == 0)
    }
    @Test func corruptSPKIAndDuplicateCreateFailClosed() async throws {
        let memory = InMemoryKeychain()
        let store = OwnerKeyStore(keychain: memory, factory: TestOwnerFactory())
        _ = try await store.create(staging: false)
        do { _ = try await store.create(staging: false); Issue.record("Existing key overwritten") } catch {}
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: OwnerKeyStore.service, kSecAttrAccount as String: OwnerKeyStore.account]
        let raw = try #require(memory.storedItems.first?[kSecValueData as String] as? Data)
        var record = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        record["spki_b64"] = Data([1]).base64EncodedString()
        #expect(memory.update(q, attributesToUpdate: [kSecValueData as String: try JSONSerialization.data(withJSONObject: record)]) == errSecSuccess)
        if case .unusable("corrupt") = await store.load(staging: false) {} else { Issue.record("Corrupt key accepted") }
    }
    @MainActor @Test func foreignKeyRefusedEvenInAssertedMode() async throws {
        let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
        _ = try await store.create(staging: false)
        let presence = TestOwnerPresence()
        let ipc = TestOwnerIPC(fp: "foreign", now: Date())
        ipc.status = .init(mode: "asserted", state: "registered", keyFP: "foreign", keyKind: "secure_enclave",
            registeredAtMs: 1, via: "tofu", generation: 1, lastResetAtMs: nil, challengeTTLms: 60_000,
            methods: [], unchanged: nil)
        let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: OwnerProofVault(), now: Date.init)
        service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
        #expect(await service.authorize(try OwnerAuthRequest(method: "tool.confirm", params: [:]), reason: OwnerAuthCopy.reasonApprove) == .failed(.foreignKey))
        #expect(presence.contexts.isEmpty)
        #expect(ipc.challengeCalls == 0)
    }
    @MainActor @Test func challengeCannotChangeMethodOrFingerprint() async throws {
        for wrongMethod in [false, true] {
            let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
            let key = try await store.create(staging: false)
            let now = Date(); let ms = Int64(now.timeIntervalSince1970 * 1000)
            let presence = TestOwnerPresence()
            let ipc = TestOwnerIPC(fp: key.fingerprint, now: now); ipc.presence = presence
            ipc.challenge = .init(nonce: "oan-" + String(repeating: "A", count: 43),
                method: wrongMethod ? "files.undo" : "tool.confirm", issuedAtMs: ms,
                expiresAtMs: ms + 60_000, ttlMs: 60_000, keyFP: wrongMethod ? key.fingerprint : "foreign")
            let vault = OwnerProofVault()
            let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: vault, now: { now })
            service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
            let outcome = await service.authorize(try OwnerAuthRequest(method: "tool.confirm", params: [:]), reason: OwnerAuthCopy.reasonApprove)
            #expect(outcome != .signed)
            #expect(presence.contexts.first?.signaturesMade == 0)
            #expect(presence.contexts.first?.invalidated == true)
            #expect(vault.take(method: "tool.confirm", params: [:]) == nil)
        }
    }
    @MainActor @Test func vaultExpiryCapacityAndDisconnect() throws {
        let vault = OwnerProofVault()
        let now = Date()
        let envelope = OwnerAuthEnvelope(nonce: "nonce", issuedAtMs: 1, keyFP: "fp", signatureDER: Data([1]))
        for index in 0...OwnerProofVault.capacity {
            let params = ["index": AnyCodable(index)]
            vault.deposit(method: "tool.confirm", paramsSHA256: try OwnerAuthCanonical.paramsSHA256(params),
                          envelope: envelope, expiresAt: now.addingTimeInterval(1))
        }
        #expect(vault.take(method: "tool.confirm", params: ["index": AnyCodable(0)], now: now) == nil)
        #expect(vault.take(method: "tool.confirm", params: ["index": AnyCodable(1)], now: now.addingTimeInterval(2)) == nil)
        vault.deposit(method: "tool.confirm", paramsSHA256: try OwnerAuthCanonical.paramsSHA256([:]), envelope: envelope, expiresAt: .distantFuture)
        vault.discardAll()
        #expect(vault.take(method: "tool.confirm", params: [:]) == nil)
    }
    @MainActor @Test func disconnectCancelsPromptAndDropsLateReply() async throws {
        let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
        let key = try await store.create(staging: false)
        let presence = TestOwnerPresence(); presence.deferReply = true
        let ipc = TestOwnerIPC(fp: key.fingerprint, now: Date())
        let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: OwnerProofVault(), now: Date.init)
        service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
        let request = try OwnerAuthRequest(method: "tool.confirm", params: [:])
        let task = Task { await service.authorize(request, reason: OwnerAuthCopy.reasonApprove) }
        for _ in 0..<1000 { if presence.reply != nil { break }; await Task.yield() }
        #expect(presence.reply != nil)
        service.connectionLost()
        #expect(await task.value == .cancelled)
        let context = OwnerPresenceContext()
        presence.reply?(.granted(context))
        #expect(context.invalidated)
        #expect(ipc.challengeCalls == 0)
    }

    @MainActor @Test func cancellingTaskDismissesPendingPresence() async throws {
        let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
        let key = try await store.create(staging: false)
        let presence = TestOwnerPresence(); presence.deferReply = true
        let ipc = TestOwnerIPC(fp: key.fingerprint, now: Date())
        let service = OwnerAuthService(keys: store, makePresence: { presence }, vault: OwnerProofVault(), now: Date.init)
        service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
        let request = try OwnerAuthRequest(method: "tool.confirm", params: [:])
        let task = Task { await service.authorize(request, reason: OwnerAuthCopy.reasonApprove) }
        for _ in 0..<1000 { if presence.reply != nil { break }; await Task.yield() }
        #expect(presence.reply != nil)
        task.cancel()
        for _ in 0..<1000 { if presence.cancelCalls > 0 { break }; await Task.yield() }
        #expect(presence.cancelCalls > 0)
        service.cancelInFlight()
        #expect(await task.value == .cancelled)
    }

    @MainActor @Test func launchReconcilesOnlyBackendConfirmedStagedKey() async throws {
        for confirmed in [true, false] {
            let store = OwnerKeyStore(keychain: InMemoryKeychain(), factory: TestOwnerFactory())
            let active = try await store.create(staging: false)
            let staged = try await store.create(staging: true)
            let expected = confirmed ? staged.fingerprint : active.fingerprint
            let ipc = TestOwnerIPC(fp: expected, now: Date())
            let service = OwnerAuthService(keys: store, makePresence: { TestOwnerPresence() }, vault: OwnerProofVault(), now: Date.init)
            service.attach(ipc); await service.connectionAuthenticated(features: OwnerAuthMethods.features)
            #expect(service.availability == .ready(keyFP: expected))
            if case .none = await store.load(staging: true) {} else { Issue.record("Staging not reconciled") }
            if case .key(let key) = await store.load(staging: false) { #expect(key.fingerprint == expected) }
            else { Issue.record("Active key lost") }
        }
    }
    @MainActor @Test func enrollmentRemainsUnavailableAndNeverPrompts() async throws {
        let presence = TestOwnerPresence()
        let service = OwnerAuthService(keys: nil, makePresence: { presence }, vault: OwnerProofVault(), now: Date.init)
        #expect(await service.authorize(try OwnerAuthRequest(method: "owner_auth.register", params: [:]), reason: OwnerAuthCopy.reasonApprove) == .failed(.backend("enrollment_unavailable")))
        #expect(presence.contexts.isEmpty)
    }

}
#endif
