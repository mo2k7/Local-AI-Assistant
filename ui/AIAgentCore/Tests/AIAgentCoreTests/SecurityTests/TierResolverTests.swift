// TierResolverTests.swift
// Tests for AIAgentCore/Security/TierResolver.swift
//
// Target: 100% coverage of the 6 modifier rules and their composition.

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class TierResolverTests: XCTestCase {

    private var userDefaults: UserDefaultsBackendMock!
    private var keychain: KeychainBackendMock!
    private var grantStore: GrantStore!
    private var tracker: SessionUsageTracker!

    override func setUp() {
        super.setUp()
        userDefaults = UserDefaultsBackendMock()
        keychain = KeychainBackendMock()
        grantStore = GrantStore(userDefaults: userDefaults, keychain: keychain)
        tracker = SessionUsageTracker()
    }

    override func tearDown() {
        userDefaults = nil
        keychain = nil
        grantStore = nil
        tracker = nil
        super.tearDown()
    }

    func test_files_actions_keep_their_tiers() async {
        let resolver = TierResolver(grantStore: grantStore, sessionTracker: tracker)
        let session = UUID()
        for action in ["find", "read", "info", "propose"] {
            let tier = await resolver.resolveTier(tool: "files", args: ["action": action], sessionID: session)
            XCTAssertEqual(tier, .t0)
        }
        for action in ["create_folder", "rename", "copy", "undo"] {
            let tier = await resolver.resolveTier(tool: "files", args: ["action": action], sessionID: session)
            XCTAssertEqual(tier, .t1)
        }
    }

    func test_files_read_grant_cannot_downgrade_apply() async throws {
        let session = UUID()
        let reason = try PermissionReason(
            tool: "files", action: "Read", resource: .folder("/Users/me/Documents"),
            purpose: String(repeating: "p", count: 40),
            consequence: String(repeating: "c", count: 20),
            scope: .session, tier: .t1, sessionID: session
        )
        _ = grantStore.createGrant(reason: reason, source: .userConfirmed)
        let resolver = TierResolver(grantStore: grantStore, sessionTracker: tracker)
        let tier = await resolver.resolveTier(tool: "files", args: ["action": "apply"], sessionID: session)
        XCTAssertEqual(tier, .t3)
        let sensitive = await resolver.resolveTier(
            tool: "files", args: ["action": "apply", "path": "/Users/me/id_rsa"], sessionID: session
        )
        XCTAssertEqual(sensitive, .t4)
    }

    // MARK: - Modifier: base tier from schema

    func test_defaultTier_lookedUpFromSchema() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: [:]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        // Use session that has already seen apply_ops — rules out first-use
        // raising the tier.
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: [:],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t3)
    }

    // MARK: - The shell tool (S4b)

    func test_shell_isT2_withPerActionClasses() {
        let fallback = DefaultSchemaLoader()                         // no schemas dir: the built-in map
        XCTAssertEqual(fallback.defaultTier(for: "shell"), .t2)
        XCTAssertEqual(fallback.defaultTier(for: "shell.read_only"), .t2)   // never below the tool
        XCTAssertEqual(fallback.defaultTier(for: "shell.risky"), .t2)
        // schemas/shell.json agrees with the fallback.
        let schemas = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("schemas")
        XCTAssertTrue(FileManager.default.fileExists(atPath: schemas.appendingPathComponent("shell.json").path))
        XCTAssertEqual(DefaultSchemaLoader(schemasDirectory: schemas).defaultTier(for: "shell"), .t2)
    }

    func test_shell_resolvesToT2_onFirstAndLaterUse() async {
        let resolver = TierResolver(grantStore: grantStore, schemaLoader: DefaultSchemaLoader(),
                                    sessionTracker: tracker)
        let session = UUID()
        let args: [String: Any] = ["action": "run", "command": "ls"]
        let first = await resolver.resolveTier(tool: "shell", args: args, sessionID: session)
        let later = await resolver.resolveTier(tool: "shell", args: args, sessionID: session)
        XCTAssertEqual(first, .t2)
        XCTAssertEqual(later, .t2)
    }

    func test_defaultTier_fallsBackToT2_whenMissing() async {
        let loader = MapSchemaLoader(tiers: [:], rules: [:])
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "mystery_tool", session: sessionID)
        let tier = await resolver.resolveTier(
            tool: "mystery_tool",
            args: [:],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t2)
    }

    // MARK: - Modifier 1: path sensitivity

    func test_pathSensitivity_upgradesT2_toT3() async {
        let loader = MapSchemaLoader(
            tiers: ["read_document": .t2],
            rules: ["read_document": SchemaUpgradeRules(
                sensitivePatterns: ["\\.ssh", "\\.env$"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "read_document", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "read_document",
            args: ["path": "/Users/me/.ssh/id_rsa"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t3)
    }

    func test_pathSensitivity_upgrades_T3_toT4_apply_ops() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: ["apply_ops": SchemaUpgradeRules(
                sensitivePatterns: ["\\.keychain$"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: ["path": "/Users/me/Library/login.keychain"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t4)
    }

    func test_pathSensitivity_noMatch_noUpgrade() async {
        let loader = MapSchemaLoader(
            tiers: ["search_files": .t0],
            rules: ["search_files": SchemaUpgradeRules(
                sensitivePatterns: ["\\.env$"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        // Second call — first-use is no longer true.
        _ = tracker.isFirstUse(tool: "search_files", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "search_files",
            args: ["query": "resume.pdf"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t0)
    }

    // MARK: - Modifier 2: bulk threshold

    func test_bulkThreshold_upgradesT3_toT4_applyOps() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: ["apply_ops": SchemaUpgradeRules(bulkThreshold: 10)]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let items: [[String: Any]] = Array(repeating: ["path": "/tmp/x"], count: 15)
        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: ["operations": items],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t4)
    }

    func test_bulkThreshold_underLimit_noUpgrade() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: ["apply_ops": SchemaUpgradeRules(bulkThreshold: 10)]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let items: [[String: Any]] = Array(repeating: ["path": "/tmp/x"], count: 5)
        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: ["operations": items],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t3)
    }

    // MARK: - Modifier 3: irreversible actions

    func test_irreversibleAction_forcesT4() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: ["apply_ops": SchemaUpgradeRules(
                irreversibleActions: ["hard_delete", "overwrite"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: ["action": "hard_delete"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t4)
    }

    func test_irreversibleAction_inNestedOps_forcesT4() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t2],
            rules: ["apply_ops": SchemaUpgradeRules(
                irreversibleActions: ["hard_delete"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: [
                "operations": [
                    ["op": "move", "path": "/tmp/a"],
                    ["op": "hard_delete", "path": "/tmp/b"],
                ]
            ],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t4)
    }

    // MARK: - Modifier 4: already-granted resource → T0

    func test_alreadyGranted_downgradeToT0() async throws {
        let sessionID = UUID()
        let resource = ResourceIdentifier.folder("/Users/me/Documents")
        let reason = try PermissionReason(
            tool: "apply_ops",
            action: "Move",
            resource: resource,
            purpose: String(repeating: "p", count: 40),
            consequence: String(repeating: "c", count: 20),
            scope: .resource,
            tier: .t2,
            sessionID: sessionID
        )
        _ = grantStore.createGrant(reason: reason, source: .userConfirmed)

        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: [:]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: ["folder": "/Users/me/Documents"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t0)
    }

    // MARK: - Modifier 5: session-scoped grant → T0

    func test_sessionScopedGrant_downgradeToT0() async throws {
        let sessionID = UUID()
        let resource = ResourceIdentifier.folder("/Users/me/Downloads")
        let reason = try PermissionReason(
            tool: "read_document",
            action: "Read",
            resource: resource,
            purpose: String(repeating: "p", count: 40),
            consequence: String(repeating: "c", count: 20),
            scope: .session,
            tier: .t2,
            sessionID: sessionID
        )
        _ = grantStore.createGrant(reason: reason, source: .userConfirmed)

        let loader = MapSchemaLoader(
            tiers: ["read_document": .t2],
            rules: [:]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )

        let tier = await resolver.resolveTier(
            tool: "read_document",
            args: ["folder": "/Users/me/Downloads"],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t0)
    }

    // MARK: - Modifier 6: first-use in session

    func test_firstUseInSession_forcesAtLeastT1() async {
        let loader = MapSchemaLoader(
            tiers: ["search_files": .t0],
            rules: [:]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()

        let first = await resolver.resolveTier(
            tool: "search_files",
            args: ["query": "resume"],
            sessionID: sessionID
        )
        XCTAssertEqual(first, .t1, "first-use upgrades T0 to T1")

        let second = await resolver.resolveTier(
            tool: "search_files",
            args: ["query": "resume again"],
            sessionID: sessionID
        )
        XCTAssertEqual(second, .t0, "second call is no longer first-use")
    }

    // MARK: - Composition: modifiers compose additively, cap at t4

    func test_modifiersCompose_additively() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t3],
            rules: ["apply_ops": SchemaUpgradeRules(
                bulkThreshold: 10,
                sensitivePatterns: ["\\.ssh"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let items: [[String: Any]] = Array(repeating: ["path": "/x"], count: 20)
        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: [
                "path": "/Users/me/.ssh/id_rsa",
                "operations": items,
            ],
            sessionID: sessionID
        )
        // base t3 + sensitive (+1) + bulk (+1) = t5 → capped at t4.
        XCTAssertEqual(tier, .t4)
    }

    func test_tierCappedAtT4() async {
        let loader = MapSchemaLoader(
            tiers: ["apply_ops": .t4],
            rules: ["apply_ops": SchemaUpgradeRules(
                bulkThreshold: 1,
                sensitivePatterns: ["\\.env"]
            )]
        )
        let resolver = TierResolver(
            grantStore: grantStore,
            schemaLoader: loader,
            sessionTracker: tracker
        )
        let sessionID = UUID()
        _ = tracker.isFirstUse(tool: "apply_ops", session: sessionID)

        let tier = await resolver.resolveTier(
            tool: "apply_ops",
            args: [
                "path": "/tmp/.env",
                "operations": [["x": 1], ["x": 2], ["x": 3]],
            ],
            sessionID: sessionID
        )
        XCTAssertEqual(tier, .t4)
    }

    // MARK: - Resource resolution helpers

    func test_resolveResource_prefersPlanID() {
        let resolver = TierResolver(grantStore: grantStore, schemaLoader: MapSchemaLoader(tiers: [:], rules: [:]))
        let planID = UUID()
        let resource = resolver.resolveResource(
            tool: "apply_ops",
            args: ["plan_id": planID.uuidString]
        )
        XCTAssertEqual(resource, .planID(planID))
    }

    func test_resolveResource_folderKeyWinsOverPath() {
        let resolver = TierResolver(grantStore: grantStore, schemaLoader: MapSchemaLoader(tiers: [:], rules: [:]))
        let resource = resolver.resolveResource(
            tool: "read_document",
            args: ["folder": "/Users/me/Downloads", "path": "/tmp/x"]
        )
        XCTAssertEqual(resource, .folder("/Users/me/Downloads"))
    }

    func test_resolveResource_domainForBrowseWeb() {
        let resolver = TierResolver(grantStore: grantStore, schemaLoader: MapSchemaLoader(tiers: [:], rules: [:]))
        let resource = resolver.resolveResource(
            tool: "browse_web",
            args: ["url": "https://example.com/page"]
        )
        XCTAssertEqual(resource, .domain("example.com"))
    }

    func test_resolveResource_noteForManageNotes() {
        let resolver = TierResolver(grantStore: grantStore, schemaLoader: MapSchemaLoader(tiers: [:], rules: [:]))
        let resource = resolver.resolveResource(
            tool: "manage_notes",
            args: ["note_id": "note-42"]
        )
        XCTAssertEqual(resource, .note(id: "note-42"))
    }

    // MARK: - Static: step() caps

    func test_step_respectsBounds() {
        XCTAssertEqual(TierResolver.step(.t0, by: 1), .t1)
        XCTAssertEqual(TierResolver.step(.t0, by: 10), .t4)
        XCTAssertEqual(TierResolver.step(.t4, by: 1), .t4)
        XCTAssertEqual(TierResolver.step(.t2, by: -5), .t0)
    }
}

// MARK: - Test doubles

/// Dictionary-backed schema loader for deterministic tests.
struct MapSchemaLoader: SchemaLoader {
    let tiers: [String: SecurityTier]
    let rules: [String: SchemaUpgradeRules]
    func defaultTier(for tool: String) -> SecurityTier? { tiers[tool] }
    func upgradeRules(for tool: String) -> SchemaUpgradeRules? { rules[tool] }
}
