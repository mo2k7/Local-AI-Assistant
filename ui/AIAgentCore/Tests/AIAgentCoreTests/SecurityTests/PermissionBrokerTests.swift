// PermissionBrokerTests.swift
// Tests for AIAgentCore/Security/PermissionBroker.swift
//
// Target: 100% branch coverage of the authorize flow — T0 auto-approve,
// cached-grant short circuit, T1+ attestation requirement, user allow/deny,
// T3 scope downgrade, and timeout propagation.

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class PermissionBrokerTests: XCTestCase {

    private var userDefaults: UserDefaultsBackendMock!
    private var keychain: KeychainBackendMock!
    private var grantStore: GrantStore!
    private var auditSink: InMemoryAuditSink!
    private var progressSink: CapturingProgressSink!

    override func setUp() {
        super.setUp()
        userDefaults = UserDefaultsBackendMock()
        keychain = KeychainBackendMock()
        grantStore = GrantStore(userDefaults: userDefaults, keychain: keychain)
        auditSink = InMemoryAuditSink()
        progressSink = CapturingProgressSink()
    }

    override func tearDown() {
        userDefaults = nil
        keychain = nil
        grantStore = nil
        auditSink = nil
        progressSink = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// Stub tier resolver with a fixed override. Tests that care about the
    /// "first-use-in-session" modifier (§7.4 rule 6) can pass their own
    /// `sessionTracker` seeded with the relevant (tool, sessionID) pairs.
    private func fixedResolver(
        tier: SecurityTier,
        tool: String = "apply_ops",
        resource: ResourceIdentifier? = .folder("/Users/me/Documents"),
        sessionTracker: SessionUsageTracker = SessionUsageTracker()
    ) -> TierResolver {
        let schemaLoader = StubSchemaLoader(tier: tier)
        return TierResolver(
            grantStore: grantStore,
            schemaLoader: schemaLoader,
            sessionTracker: sessionTracker
        )
    }

    private func makeReason(
        tool: String = "apply_ops",
        tier: SecurityTier = .t2,
        scope: GrantScope = .single,
        resource: ResourceIdentifier = .folder("/Users/me/Documents"),
        sessionID: UUID = UUID()
    ) -> PermissionReason {
        // swiftlint:disable:next force_try
        return try! PermissionReason(
            tool: tool,
            action: "Execute plan",
            resource: resource,
            purpose: String(repeating: "purpose text ", count: 3),
            consequence: String(repeating: "conseq ", count: 3),
            scope: scope,
            tier: tier,
            sessionID: sessionID
        )
    }

    // MARK: - T0 auto-approve

    func test_authorize_T0_proceedsWithoutAttestation() async throws {
        let sessionID = UUID()
        // Pre-seed the first-use tracker so the §7.4 modifier-6 rule does not
        // raise `.t0` → `.t1` on the call we're testing. This lets the test
        // isolate the "T0 auto-approve" branch.
        let tracker = SessionUsageTracker()
        _ = tracker.isFirstUse(tool: "search_files", session: sessionID)

        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t0, sessionTracker: tracker),
            progressSink: progressSink,
            auditSink: auditSink
        )

        let token = try await broker.authorize(
            tool: "search_files",
            args: ["query": "resume"],
            sessionID: sessionID
        )

        XCTAssertEqual(token.sessionID, sessionID)
        XCTAssertNil(token.grantID)
        XCTAssertEqual(token.tool, "search_files")
        XCTAssertTrue(progressSink.recorded.isEmpty,
                      "T0 must NOT surface a permission card")

        // Audit — one toolAuthorizedT0 event, nothing else.
        XCTAssertEqual(auditSink.events.count, 1)
        if case .toolAuthorizedT0(let tool, let sid) = auditSink.events.first! {
            XCTAssertEqual(tool, "search_files")
            XCTAssertEqual(sid, sessionID)
        } else {
            XCTFail("Expected .toolAuthorizedT0, got \(auditSink.events.first!)")
        }
    }

    // MARK: - Cached-grant short-circuit

    func test_authorize_cachedGrant_silentProceed() async throws {
        let sessionID = UUID()
        let resource = ResourceIdentifier.folder("/Users/me/Downloads")

        // Preseed a matching grant.
        let seedReason = makeReason(
            tool: "apply_ops",
            tier: .t2,
            scope: .session,
            resource: resource,
            sessionID: sessionID
        )
        let seedGrant = grantStore.createGrant(reason: seedReason, source: .userConfirmed)

        // Resolver can say whatever it wants — the grant short-circuit fires
        // before tier matters. Use T3 to confirm the grant wins.
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t3),
            progressSink: progressSink,
            auditSink: auditSink
        )

        let token = try await broker.authorize(
            tool: "apply_ops",
            args: ["folder": "/Users/me/Downloads"],
            sessionID: sessionID
        )

        XCTAssertEqual(token.grantID, seedGrant.id)
        XCTAssertTrue(progressSink.recorded.isEmpty,
                      "Grant hit must not surface a card")

        // Audit contains grantConsumed only.
        XCTAssertEqual(auditSink.events.count, 1)
        if case .grantConsumed(let gid, let tool, _) = auditSink.events.first! {
            XCTAssertEqual(gid, seedGrant.id)
            XCTAssertEqual(tool, "apply_ops")
        } else {
            XCTFail("Expected .grantConsumed")
        }

        // useCount incremented.
        let grants = grantStore.activeGrants(for: sessionID)
        XCTAssertEqual(grants.first(where: { $0.id == seedGrant.id })?.useCount, 1)
    }

    // MARK: - T1+ requires attestation

    func test_authorize_T1_requiresAttestation_whenNoRequestor() async {
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            auditSink: auditSink
        )

        do {
            _ = try await broker.authorize(
                tool: "apply_ops",
                args: ["path": "/tmp/x"],
                sessionID: UUID()
            )
            XCTFail("Expected attestationRequired")
        } catch let err as PermissionError {
            if case .attestationRequired(let tool) = err {
                XCTAssertEqual(tool, "apply_ops")
            } else {
                XCTFail("Wrong error: \(err)")
            }
        } catch {
            XCTFail("Wrong error: \(error)")
        }
    }

    // MARK: - T2 surfaces to user, allow

    func test_authorize_T2_withLLMAttestation_userAllows() async throws {
        let sessionID = UUID()
        let responder = StubResponder(response: .allowed(scope: .session))
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            userResponseProvider: responder,
            auditSink: auditSink
        )
        let reason = makeReason(tier: .t2, scope: .session, sessionID: sessionID)

        let token = try await broker.authorize(
            tool: "apply_ops",
            args: ["path": "/tmp/x"],
            sessionID: sessionID,
            llmAttestation: reason
        )

        // Surfaced to user.
        XCTAssertEqual(progressSink.recorded.count, 1)
        XCTAssertEqual(progressSink.recorded.first?.0.id, reason.id)
        XCTAssertEqual(progressSink.recorded.first?.1, sessionID)

        // Grant created with requested scope (.session — T2 doesn't downgrade).
        XCTAssertNotNil(token.grantID)
        let events = auditSink.events.map(eventTag)
        XCTAssertTrue(events.contains("permissionRequested"))
        XCTAssertTrue(events.contains("permissionGranted"))
        XCTAssertFalse(events.contains("grantScopeDowngraded"),
                       "T2 .session should NOT be downgraded")
    }

    // MARK: - T3 forces `.single`

    func test_authorize_T3_downgrades_remember_to_single() async throws {
        let sessionID = UUID()
        let responder = StubResponder(response: .allowed(scope: .remember))
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t3),
            progressSink: progressSink,
            userResponseProvider: responder,
            auditSink: auditSink
        )
        let reason = makeReason(tier: .t3, scope: .remember, sessionID: sessionID)

        let token = try await broker.authorize(
            tool: "apply_ops",
            args: ["path": "/tmp/y"],
            sessionID: sessionID,
            llmAttestation: reason
        )

        // Grant scope on disk must be `.single` regardless of user request.
        guard let grantID = token.grantID else {
            XCTFail("T3 allow should still return a grantID")
            return
        }
        let grants = grantStore.activeGrants(for: sessionID)
        let persisted = grants.first { $0.id == grantID }
        XCTAssertEqual(persisted?.scope, .single)

        // Audit trail records the downgrade.
        let downgradeEvents = auditSink.events.compactMap {
            if case .grantScopeDowngraded = $0 { return $0 } else { return nil }
        }
        XCTAssertEqual(downgradeEvents.count, 1)
    }

    // MARK: - User denial

    func test_authorize_userDenies_throwsPermissionError() async {
        let sessionID = UUID()
        let responder = StubResponder(response: .denied)
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            userResponseProvider: responder,
            auditSink: auditSink
        )
        let resource = ResourceIdentifier.folder("/Users/me/Docs")
        let reason = makeReason(tier: .t2, scope: .single, resource: resource, sessionID: sessionID)

        do {
            _ = try await broker.authorize(
                tool: "apply_ops",
                args: ["folder": "/Users/me/Docs"],
                sessionID: sessionID,
                llmAttestation: reason
            )
            XCTFail("Expected userDenied")
        } catch let err as PermissionError {
            if case .userDenied(let tool, let res) = err {
                XCTAssertEqual(tool, "apply_ops")
                XCTAssertEqual(res, resource)
            } else {
                XCTFail("Wrong error: \(err)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }

        // Audit contains permissionDenied.
        let tags = auditSink.events.map(eventTag)
        XCTAssertTrue(tags.contains("permissionDenied"))
    }

    // MARK: - Session-scoped grant auto-approves via tier downgrade

    func test_authorize_sessionScopedGrant_found_autoApproves() async throws {
        let sessionID = UUID()
        let resource = ResourceIdentifier.folder("/Users/me/Documents")

        // Preseed session-scoped grant — GrantStore.findMatching will hit it
        // via the broker's grant-short-circuit branch.
        let seedReason = makeReason(
            tool: "apply_ops",
            tier: .t2,
            scope: .session,
            resource: resource,
            sessionID: sessionID
        )
        _ = grantStore.createGrant(reason: seedReason, source: .userConfirmed)

        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            auditSink: auditSink
        )

        let token = try await broker.authorize(
            tool: "apply_ops",
            args: ["folder": "/Users/me/Documents"],
            sessionID: sessionID
        )
        XCTAssertNotNil(token.grantID)
        XCTAssertTrue(progressSink.recorded.isEmpty)
    }

    // MARK: - Timeout propagation

    func test_authorize_timeout_propagatesError() async {
        let responder = TimeoutResponder()
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            userResponseProvider: responder,
            auditSink: auditSink
        )
        let reason = makeReason(tier: .t2)

        do {
            _ = try await broker.authorize(
                tool: "apply_ops",
                args: ["path": "/tmp/timeout"],
                sessionID: UUID(),
                llmAttestation: reason
            )
            XCTFail("Expected timeout")
        } catch let err as PermissionError {
            if case .timeout(let id) = err {
                XCTAssertEqual(id, reason.id)
            } else {
                XCTFail("Wrong error: \(err)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }

    // MARK: - Injected attestation requestor is used when no inline attestation

    func test_authorize_usesRequestorWhenNoInlineAttestation() async throws {
        let sessionID = UUID()
        let reason = makeReason(tier: .t2, sessionID: sessionID)
        let requestor = StubRequestor(reason: reason)
        let responder = StubResponder(response: .allowed(scope: .single))
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            attestationRequestor: requestor,
            userResponseProvider: responder,
            auditSink: auditSink
        )

        let token = try await broker.authorize(
            tool: "apply_ops",
            args: ["path": "/tmp/r"],
            sessionID: sessionID
        )
        XCTAssertEqual(requestor.callCount, 1)
        XCTAssertNotNil(token.grantID)
    }

    // MARK: - Helpers (audit tag)

    private func eventTag(_ event: PermissionAuditEvent) -> String {
        switch event {
        case .toolAuthorizedT0: return "toolAuthorizedT0"
        case .grantConsumed: return "grantConsumed"
        case .permissionRequested: return "permissionRequested"
        case .permissionGranted: return "permissionGranted"
        case .permissionDenied: return "permissionDenied"
        case .grantScopeDowngraded: return "grantScopeDowngraded"
        case .policyViolationBypassAttempt: return "policyViolationBypassAttempt"
        }
    }
}

// MARK: - Test doubles

/// Schema loader used by test brokers — returns a fixed tier and no upgrade
/// rules so `TierResolver` does no additional modification.
struct StubSchemaLoader: SchemaLoader {
    let tier: SecurityTier
    let rules: SchemaUpgradeRules?
    init(tier: SecurityTier, rules: SchemaUpgradeRules? = nil) {
        self.tier = tier
        self.rules = rules
    }
    func defaultTier(for tool: String) -> SecurityTier? { tier }
    func upgradeRules(for tool: String) -> SchemaUpgradeRules? { rules }
}

/// Stub user-response provider that returns a canned `PermissionUserResponse`.
@available(iOS 16.0, macOS 13.0, *)
final class StubResponder: PermissionUserResponseProvider, @unchecked Sendable {
    let response: PermissionUserResponse
    init(response: PermissionUserResponse) { self.response = response }
    func awaitResponse(
        reasonID: UUID,
        tier: SecurityTier,
        timeout: Duration
    ) async throws -> PermissionUserResponse {
        return response
    }
}

@available(iOS 16.0, macOS 13.0, *)
final class TimeoutResponder: PermissionUserResponseProvider, @unchecked Sendable {
    func awaitResponse(
        reasonID: UUID,
        tier: SecurityTier,
        timeout: Duration
    ) async throws -> PermissionUserResponse {
        throw PermissionError.timeout(reasonID: reasonID)
    }
}

/// Stub LLM attestation requestor — records call count and returns a fixed
/// `PermissionReason`.
final class StubRequestor: LLMAttestationRequestor, @unchecked Sendable {
    private let reason: PermissionReason
    private var counter = 0
    private let lock = NSLock()
    init(reason: PermissionReason) { self.reason = reason }
    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return counter
    }
    func requestAttestation(
        tool: String,
        args: [String: Any],
        tier: SecurityTier,
        sessionID: UUID
    ) async throws -> PermissionReason {
        lock.lock(); counter += 1; lock.unlock()
        return reason
    }
}
