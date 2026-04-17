// GrantStoreTests.swift
// Tests for AIAgentCore/Security/GrantStore.swift

import XCTest
@testable import AIAgentCore

final class GrantStoreTests: XCTestCase {

    private var userDefaults: UserDefaultsBackendMock!
    private var keychain: KeychainBackendMock!
    private var nowBox: NowBox!
    private var store: GrantStore!

    override func setUp() {
        super.setUp()
        userDefaults = UserDefaultsBackendMock()
        keychain = KeychainBackendMock()
        nowBox = NowBox()
        store = GrantStore(
            userDefaults: userDefaults,
            keychain: keychain,
            clock: { [box = nowBox!] in box.value }
        )
    }

    override func tearDown() {
        userDefaults = nil
        keychain = nil
        nowBox = nil
        store = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeReason(
        tool: String = "read_document",
        action: String = "Read",
        resource: ResourceIdentifier = .folder("/Users/me/Documents"),
        scope: GrantScope = .session,
        tier: SecurityTier = .t2,
        sessionID: UUID = UUID()
    ) -> PermissionReason {
        // swiftlint:disable:next force_try
        return try! PermissionReason(
            tool: tool,
            action: action,
            resource: resource,
            purpose: String(repeating: "p", count: 40),
            consequence: String(repeating: "c", count: 20),
            scope: scope,
            tier: tier,
            sessionID: sessionID
        )
    }

    // MARK: - Creation routing

    func test_createGrant_sessionScope_storedInUserDefaults() {
        let sessionID = UUID()
        let reason = makeReason(scope: .session, sessionID: sessionID)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)

        XCTAssertEqual(grant.scope, .session)
        // Should live in the UserDefaults mock, not Keychain.
        let expectedKey = "com.aiagent.grant.session." + grant.id.uuidString
        XCTAssertNotNil(userDefaults.data(forKey: expectedKey))
        let keychainKeys = try? keychain.allKeys(withPrefix: "com.aiagent.grant.persistent.")
        XCTAssertEqual(keychainKeys ?? [], [])
    }

    func test_createGrant_singleScope_storedInUserDefaults() {
        let reason = makeReason(scope: .single, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        let key = "com.aiagent.grant.session." + grant.id.uuidString
        XCTAssertNotNil(userDefaults.data(forKey: key))
    }

    func test_createGrant_rememberScope_storedInKeychain() throws {
        let reason = makeReason(scope: .remember, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)

        XCTAssertEqual(grant.scope, .remember)
        let expectedKey = "com.aiagent.grant.persistent." + grant.id.uuidString
        let data = try keychain.load(forKey: expectedKey)
        XCTAssertNotNil(data, "remember-scoped grant must live in Keychain")
        XCTAssertNil(userDefaults.data(forKey: "com.aiagent.grant.session." + grant.id.uuidString))
    }

    func test_createGrant_resourceScope_storedInKeychain() throws {
        let reason = makeReason(scope: .resource, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .inlinePicker)
        let key = "com.aiagent.grant.persistent." + grant.id.uuidString
        let data = try keychain.load(forKey: key)
        XCTAssertNotNil(data)
    }

    func test_createGrant_t3_forcedToSingleScope() {
        // T3 should be forced to .single even if LLM asked for .remember.
        let reason = makeReason(scope: .remember, tier: .t3)
        XCTAssertEqual(reason.scope, .single, "PermissionReason should have already enforced")
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        XCTAssertEqual(grant.scope, .single)
        // Lives in UserDefaults since it's .single.
        let key = "com.aiagent.grant.session." + grant.id.uuidString
        XCTAssertNotNil(userDefaults.data(forKey: key))
    }

    // MARK: - findMatching

    func test_findMatching_returnsSessionGrantBeforePersistent() {
        let sessionID = UUID()
        let resource = ResourceIdentifier.folder("/Users/me/Documents")
        let tool = "read_document"

        // Persistent grant first.
        let persistentReason = makeReason(
            tool: tool, resource: resource, scope: .remember, tier: .t2, sessionID: UUID()
        )
        let persistent = store.createGrant(reason: persistentReason, source: .userConfirmed)

        // Session grant second — more recent.
        let sessionReason = makeReason(
            tool: tool, resource: resource, scope: .session, tier: .t2, sessionID: sessionID
        )
        let session = store.createGrant(reason: sessionReason, source: .userConfirmed)

        let hit = store.findMatching(tool: tool, resource: resource, sessionID: sessionID)
        XCTAssertEqual(hit?.id, session.id, "session grant should shadow persistent grant")
        XCTAssertNotEqual(hit?.id, persistent.id)
    }

    func test_findMatching_returnsNilWhenNoGrants() {
        let hit = store.findMatching(
            tool: "read_document",
            resource: .folder("/tmp"),
            sessionID: UUID()
        )
        XCTAssertNil(hit)
    }

    func test_findMatching_returnsNilWhenToolMismatch() {
        let resource = ResourceIdentifier.folder("/tmp")
        let reason = makeReason(tool: "read_document", resource: resource, scope: .remember, tier: .t2)
        _ = store.createGrant(reason: reason, source: .userConfirmed)

        let hit = store.findMatching(
            tool: "apply_ops", // different tool
            resource: resource,
            sessionID: UUID()
        )
        XCTAssertNil(hit)
    }

    func test_findMatching_returnsNilWhenResourceMismatch() {
        let reason = makeReason(
            tool: "read_document",
            resource: .folder("/tmp/A"),
            scope: .remember,
            tier: .t2
        )
        _ = store.createGrant(reason: reason, source: .userConfirmed)

        let hit = store.findMatching(
            tool: "read_document",
            resource: .folder("/tmp/B"),
            sessionID: UUID()
        )
        XCTAssertNil(hit)
    }

    func test_findMatching_returnsNilWhenExpiredByAge() {
        nowBox.value = Date(timeIntervalSince1970: 1_000_000)
        let reason = makeReason(
            tool: "read_document",
            resource: .folder("/tmp"),
            scope: .remember,
            tier: .t2
        )
        _ = store.createGrant(reason: reason, source: .userConfirmed)

        // Jump 100 days ahead — past the 90-day expiry window.
        nowBox.value = Date(timeIntervalSince1970: 1_000_000 + 100 * 24 * 60 * 60)

        let hit = store.findMatching(
            tool: "read_document",
            resource: .folder("/tmp"),
            sessionID: UUID()
        )
        XCTAssertNil(hit, "grant older than 90 days should be treated as expired")
    }

    func test_findMatching_returnsNilWhenExpiredByUseCount() throws {
        let reason = makeReason(
            tool: "read_document",
            resource: .folder("/tmp"),
            scope: .remember,
            tier: .t2
        )
        let grant = store.createGrant(reason: reason, source: .userConfirmed)

        // Mutate the persisted grant's useCount to exceed the ceiling.
        let key = "com.aiagent.grant.persistent." + grant.id.uuidString
        let data = try XCTUnwrap(keychain.load(forKey: key))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var decoded = try decoder.decode(Grant.self, from: data)
        decoded.useCount = Grant.useCountCeiling + 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let newData = try encoder.encode(decoded)
        try keychain.save(newData, forKey: key)

        let hit = store.findMatching(
            tool: "read_document",
            resource: .folder("/tmp"),
            sessionID: UUID()
        )
        XCTAssertNil(hit)
    }

    // MARK: - recordUse / revoke

    func test_recordUse_incrementsAndUpdatesLastUsed() throws {
        nowBox.value = Date(timeIntervalSince1970: 1_000_000)
        let reason = makeReason(
            tool: "read_document",
            resource: .folder("/tmp"),
            scope: .remember,
            tier: .t2
        )
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        XCTAssertEqual(grant.useCount, 0)
        XCTAssertNil(grant.lastUsed)

        nowBox.value = Date(timeIntervalSince1970: 1_000_100)
        store.recordUse(grantID: grant.id)

        // Reload and verify.
        let reloaded = try XCTUnwrap(reload(grantID: grant.id))
        XCTAssertEqual(reloaded.useCount, 1)
        XCTAssertEqual(reloaded.lastUsed, Date(timeIntervalSince1970: 1_000_100))

        // Second use.
        nowBox.value = Date(timeIntervalSince1970: 1_000_200)
        store.recordUse(grantID: grant.id)
        let reloaded2 = try XCTUnwrap(reload(grantID: grant.id))
        XCTAssertEqual(reloaded2.useCount, 2)
        XCTAssertEqual(reloaded2.lastUsed, Date(timeIntervalSince1970: 1_000_200))
    }

    func test_recordUse_unknownIdIsNoOp() {
        // Should not crash.
        store.recordUse(grantID: UUID())
    }

    func test_revoke_removesGrant() throws {
        let reason = makeReason(scope: .remember, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        XCTAssertNotNil(try keychain.load(forKey: "com.aiagent.grant.persistent." + grant.id.uuidString))

        store.revoke(grantID: grant.id)
        XCTAssertNil(try keychain.load(forKey: "com.aiagent.grant.persistent." + grant.id.uuidString))
    }

    func test_revoke_unknownIdIsNoOp() {
        store.revoke(grantID: UUID()) // should not crash
    }

    func test_revoke_sessionGrant_removesFromUserDefaults() {
        let reason = makeReason(scope: .session, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        let key = "com.aiagent.grant.session." + grant.id.uuidString
        XCTAssertNotNil(userDefaults.data(forKey: key))

        store.revoke(grantID: grant.id)
        XCTAssertNil(userDefaults.data(forKey: key))
    }

    // MARK: - Listing

    func test_grantsForResource_returnsMatching() {
        let resourceA = ResourceIdentifier.folder("/A")
        let resourceB = ResourceIdentifier.folder("/B")

        _ = store.createGrant(reason: makeReason(resource: resourceA, scope: .remember, tier: .t2), source: .userConfirmed)
        _ = store.createGrant(reason: makeReason(resource: resourceA, scope: .session, tier: .t2), source: .userConfirmed)
        _ = store.createGrant(reason: makeReason(resource: resourceB, scope: .remember, tier: .t2), source: .userConfirmed)

        let forA = store.grantsForResource(resourceA)
        XCTAssertEqual(forA.count, 2)
        for g in forA {
            XCTAssertEqual(g.reason.resource, resourceA)
        }
    }

    func test_activeGrants_filterBySession() {
        let sessionA = UUID()
        let sessionB = UUID()

        // Session-scoped to A
        let grantA = store.createGrant(
            reason: makeReason(scope: .session, tier: .t2, sessionID: sessionA),
            source: .userConfirmed
        )
        // Session-scoped to B
        _ = store.createGrant(
            reason: makeReason(scope: .session, tier: .t2, sessionID: sessionB),
            source: .userConfirmed
        )
        // Persistent (should always appear)
        let persistent = store.createGrant(
            reason: makeReason(scope: .remember, tier: .t2),
            source: .userConfirmed
        )

        let activeForA = store.activeGrants(for: sessionA).map { $0.id }
        XCTAssertTrue(activeForA.contains(grantA.id))
        XCTAssertTrue(activeForA.contains(persistent.id))
        XCTAssertEqual(activeForA.count, 2, "other session's .session grant must not leak")
    }

    func test_allPersistentGrants_returnsOnlyPersistent() {
        _ = store.createGrant(reason: makeReason(scope: .session, tier: .t2), source: .userConfirmed)
        let persistent = store.createGrant(
            reason: makeReason(scope: .remember, tier: .t2),
            source: .userConfirmed
        )
        let ids = store.allPersistentGrants().map { $0.id }
        XCTAssertEqual(ids, [persistent.id])
    }

    // MARK: - recorded use impacts expiry

    func test_recordUse_overCeilingCausesSubsequentMiss() throws {
        let resource = ResourceIdentifier.folder("/tmp")
        let reason = makeReason(
            tool: "read_document",
            resource: resource,
            scope: .remember,
            tier: .t2
        )
        let grant = store.createGrant(reason: reason, source: .userConfirmed)

        // Bump useCount just past ceiling by direct write.
        let key = "com.aiagent.grant.persistent." + grant.id.uuidString
        let data = try XCTUnwrap(keychain.load(forKey: key))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var decoded = try decoder.decode(Grant.self, from: data)
        decoded.useCount = Grant.useCountCeiling
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try keychain.save(try encoder.encode(decoded), forKey: key)

        // One more use puts it over the ceiling.
        store.recordUse(grantID: grant.id)
        let hit = store.findMatching(
            tool: "read_document",
            resource: resource,
            sessionID: UUID()
        )
        XCTAssertNil(hit)
    }

    // MARK: - createGrant(reason:scope:source:...) overload

    func test_createGrantOverload_downgradesT3ToSingle() {
        // Pass a reason with tier T3 and explicitly request .remember — the
        // overload must enforce .single per §5.6.
        let reason = makeReason(scope: .single, tier: .t3) // .single is required by T3 anyway
        let grant = store.createGrant(
            reason: reason,
            scope: .remember,
            source: .planModeApproval,
            policyVersion: "2"
        )
        XCTAssertEqual(grant.scope, .single, "T3 must force .single regardless of requested")
        XCTAssertEqual(grant.policyVersion, "2")
        XCTAssertEqual(grant.source, .planModeApproval)
    }

    func test_createGrantOverload_sessionScopeBindsSessionID() {
        let sessionID = UUID()
        let reason = makeReason(scope: .single, tier: .t2, sessionID: sessionID)
        let grant = store.createGrant(
            reason: reason,
            scope: .session, // explicit session scope via overload
            source: .userConfirmed
        )
        XCTAssertEqual(grant.scope, .session)
        XCTAssertEqual(grant.sessionID, sessionID)
    }

    func test_createGrant_planModeApproval_bindsPlanID() {
        let planID = UUID()
        let reason = makeReason(scope: .single, tier: .t3)
        let grant = store.createGrant(
            reason: reason,
            source: .planModeApproval,
            planID: planID
        )
        XCTAssertEqual(grant.planID, planID)
        XCTAssertEqual(grant.source, .planModeApproval)
    }

    // MARK: - Keychain + UserDefaults mock coverage

    func test_userDefaultsMock_resetClearsStorage() {
        let defaults = UserDefaultsBackendMock()
        defaults.set(Data([0x01]), forKey: "a")
        XCTAssertNotNil(defaults.data(forKey: "a"))
        defaults.reset()
        XCTAssertNil(defaults.data(forKey: "a"))
    }

    func test_userDefaultsMock_nilDataRemoves() {
        let defaults = UserDefaultsBackendMock()
        defaults.set(Data([0x01]), forKey: "a")
        defaults.set(nil, forKey: "a")
        XCTAssertNil(defaults.data(forKey: "a"))
    }

    func test_userDefaultsMock_removeObject() {
        let defaults = UserDefaultsBackendMock()
        defaults.set(Data([0x01]), forKey: "a")
        defaults.removeObject(forKey: "a")
        XCTAssertNil(defaults.data(forKey: "a"))
    }

    func test_userDefaultsMock_dictionaryRepresentationIncludesEntries() {
        let defaults = UserDefaultsBackendMock()
        defaults.set(Data([0x01]), forKey: "a")
        defaults.set(Data([0x02]), forKey: "b")
        let dict = defaults.dictionaryRepresentation()
        XCTAssertEqual(dict.count, 2)
    }

    func test_keychainMock_resetClears() throws {
        let kc = KeychainBackendMock()
        try kc.save(Data([0x01]), forKey: "a")
        XCTAssertNotNil(try kc.load(forKey: "a"))
        kc.reset()
        XCTAssertNil(try kc.load(forKey: "a"))
    }

    func test_keychainMock_delete() throws {
        let kc = KeychainBackendMock()
        try kc.save(Data([0x01]), forKey: "a")
        try kc.delete(forKey: "a")
        XCTAssertNil(try kc.load(forKey: "a"))
    }

    func test_keychainMock_allKeysWithPrefix() throws {
        let kc = KeychainBackendMock()
        try kc.save(Data([0x01]), forKey: "pre.a")
        try kc.save(Data([0x01]), forKey: "pre.b")
        try kc.save(Data([0x01]), forKey: "other.c")
        let keys = try kc.allKeys(withPrefix: "pre.").sorted()
        XCTAssertEqual(keys, ["pre.a", "pre.b"])
    }

    func test_realKeychainBackend_stubThrows() {
        let real = RealKeychainBackend()
        XCTAssertThrowsError(try real.save(Data(), forKey: "k"))
        XCTAssertThrowsError(try real.load(forKey: "k"))
        XCTAssertThrowsError(try real.delete(forKey: "k"))
        XCTAssertThrowsError(try real.allKeys(withPrefix: "k"))
    }

    // MARK: - Grant.expiryReason

    func test_grantExpiryReason_byAge() {
        nowBox.value = Date(timeIntervalSince1970: 0)
        let reason = makeReason(scope: .remember, tier: .t2)
        let grant = store.createGrant(reason: reason, source: .userConfirmed)
        XCTAssertNil(grant.expiryReason(now: Date(timeIntervalSince1970: 1)))
        let future = Date(timeIntervalSince1970: Grant.maxAge + 1)
        XCTAssertEqual(grant.expiryReason(now: future), .age)
        XCTAssertTrue(grant.isExpired(now: future))
    }

    func test_grantExpiryReason_byUseCount() {
        let reason = makeReason(scope: .remember, tier: .t2)
        var grant = store.createGrant(reason: reason, source: .userConfirmed)
        grant.useCount = Grant.useCountCeiling + 1
        XCTAssertEqual(grant.expiryReason(), .useCount)
        XCTAssertTrue(grant.isExpired())
    }

    // MARK: - helpers

    private func reload(grantID: UUID) -> Grant? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sessionKey = "com.aiagent.grant.session." + grantID.uuidString
        if let data = userDefaults.data(forKey: sessionKey),
           let g = try? decoder.decode(Grant.self, from: data) {
            return g
        }
        let keychainKey = "com.aiagent.grant.persistent." + grantID.uuidString
        let keychainData: Data? = try? keychain.load(forKey: keychainKey)
        if let data = keychainData,
           let g = try? decoder.decode(Grant.self, from: data) {
            return g
        }
        return nil
    }
}

/// Mutable box used by tests to control the store's clock without juggling a
/// captured `var`. The store captures a closure returning `box.value`.
final class NowBox: @unchecked Sendable {
    var value: Date = Date()
}
