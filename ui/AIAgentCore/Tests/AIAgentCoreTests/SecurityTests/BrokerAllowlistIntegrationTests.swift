//
//  BrokerAllowlistIntegrationTests.swift
//  AIAgentCoreTests — Security (Phase 2 P2.5 — Wave 5 integration)
//
//  Verifies ``PermissionBroker`` consults the optional
//  ``ToolAllowlistChecker`` as Step 0 of `authorize(...)` — disabled
//  tools short-circuit with ``PermissionError/toolDisabledByUser(...)``
//  BEFORE tier resolution, grant lookup, or user surfacing runs.
//
//  Covers:
//    - Blocked tool surfaces `.toolDisabledByUser` with the checker's reason.
//    - Enabled tool proceeds to the usual T0 auto-approve path.
//    - Nil checker preserves the pre-Wave-5 baseline (no gate).
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class BrokerAllowlistIntegrationTests: XCTestCase {

    // MARK: - Fixtures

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

    /// Return a TierResolver wired to a stubbed schema loader — we
    /// reuse the `StubSchemaLoader` defined alongside `PermissionBrokerTests`
    /// (same test target, `@testable import` exposes it).
    private func fixedResolver(
        tier: SecurityTier,
        sessionTracker: SessionUsageTracker = SessionUsageTracker()
    ) -> TierResolver {
        TierResolver(
            grantStore: grantStore,
            schemaLoader: StubSchemaLoader(tier: tier),
            sessionTracker: sessionTracker
        )
    }

    // MARK: - Blocked tool

    func test_authorize_disabledTool_throwsToolDisabledByUser() async {
        // Checker blocks `search_files` with a specific reason string.
        let checker = StaticToolAllowlistChecker(
            blocked: ["search_files"],
            reasonBuilder: { "You disabled \($0) in Settings." }
        )

        // Resolver is T0 — would normally auto-approve; allowlist must
        // short-circuit BEFORE tier resolution runs.
        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t0),
            progressSink: progressSink,
            auditSink: auditSink,
            allowlistChecker: checker
        )

        do {
            _ = try await broker.authorize(
                tool: "search_files",
                args: ["query": "resume"],
                sessionID: UUID()
            )
            XCTFail("Expected PermissionError.toolDisabledByUser")
        } catch let err as PermissionError {
            guard case .toolDisabledByUser(let tool, let reason) = err else {
                XCTFail("Wrong PermissionError: \(err)")
                return
            }
            XCTAssertEqual(tool, "search_files")
            XCTAssertEqual(reason, "You disabled search_files in Settings.")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        // Critical: tier resolution must NOT have been reached, so no
        // T0 auto-approve audit event was emitted.
        XCTAssertTrue(
            auditSink.events.isEmpty,
            "Allowlist denial must happen before any audit-logged step; found \(auditSink.events)"
        )
        // And no permission card was ever surfaced to the user.
        XCTAssertTrue(progressSink.recorded.isEmpty)
    }

    // MARK: - Enabled tool proceeds

    func test_authorize_enabledTool_proceedsToTierResolution() async throws {
        // Checker allows everything (no tools in the blocked set).
        let checker = StaticToolAllowlistChecker(blocked: [])

        let sessionID = UUID()
        // Pre-seed the first-use tracker so §7.4 modifier-6 doesn't
        // raise T0 → T1 on this call (mirrors `PermissionBrokerTests`
        // setup for the T0 test).
        let tracker = SessionUsageTracker()
        _ = tracker.isFirstUse(tool: "search_files", session: sessionID)

        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t0, sessionTracker: tracker),
            progressSink: progressSink,
            auditSink: auditSink,
            allowlistChecker: checker
        )

        let token = try await broker.authorize(
            tool: "search_files",
            args: ["query": "resume"],
            sessionID: sessionID
        )

        XCTAssertEqual(token.tool, "search_files")
        XCTAssertEqual(token.sessionID, sessionID)
        XCTAssertNil(token.grantID, "T0 approval yields a grant-less token")

        // Exactly one T0 audit event — allowlist let the call through.
        XCTAssertEqual(auditSink.events.count, 1)
        if case .toolAuthorizedT0(let tool, _) = auditSink.events.first! {
            XCTAssertEqual(tool, "search_files")
        } else {
            XCTFail("Expected .toolAuthorizedT0 audit event")
        }
    }

    // MARK: - Nil checker preserves baseline

    func test_authorize_nilChecker_alwaysProceeds() async throws {
        // No checker at all — behaviour must match pre-Wave-5.
        let sessionID = UUID()
        let tracker = SessionUsageTracker()
        _ = tracker.isFirstUse(tool: "search_files", session: sessionID)

        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t0, sessionTracker: tracker),
            progressSink: progressSink,
            auditSink: auditSink,
            allowlistChecker: nil
        )

        let token = try await broker.authorize(
            tool: "search_files",
            args: [:],
            sessionID: sessionID
        )

        XCTAssertEqual(token.tool, "search_files")
        XCTAssertEqual(auditSink.events.count, 1)
    }

    // MARK: - Blocked tool does NOT consult attestation requestor

    func test_authorize_blockedTool_doesNotInvokeAttestationRequestor() async {
        // Even at a T2 tier with an attestation requestor available,
        // the allowlist must short-circuit first so no LLM roundtrip
        // is spent on a blocked tool.
        let checker = StaticToolAllowlistChecker(blocked: ["apply_ops"])
        // swiftlint:disable:next force_try
        let canned = try! PermissionReason(
            tool: "apply_ops",
            action: "Execute plan",
            resource: .folder("/tmp"),
            purpose: String(repeating: "purpose ", count: 3),
            consequence: String(repeating: "conseq ", count: 3),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )
        let requestor = StubRequestor(reason: canned)

        let broker = PermissionBroker(
            grantStore: grantStore,
            tierResolver: fixedResolver(tier: .t2),
            progressSink: progressSink,
            attestationRequestor: requestor,
            auditSink: auditSink,
            allowlistChecker: checker
        )

        do {
            _ = try await broker.authorize(
                tool: "apply_ops",
                args: ["path": "/tmp/x"],
                sessionID: UUID()
            )
            XCTFail("Expected toolDisabledByUser")
        } catch PermissionError.toolDisabledByUser {
            // Expected.
        } catch {
            XCTFail("Wrong error: \(error)")
        }

        XCTAssertEqual(
            requestor.callCount,
            0,
            "Attestation requestor must not run when allowlist blocks the tool."
        )
    }
}
