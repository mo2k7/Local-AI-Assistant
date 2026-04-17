// ToolAllowlistStoreTests.swift
// Tests for AIAgentCore/Security/ToolAllowlistStore.swift — Phase 2 P2.5.

import XCTest
@testable import AIAgentCore

/// Thread-safe clock box for tests — `ToolAllowlistStore`'s clock
/// closure is `@Sendable`, so we can't capture a MainActor-isolated
/// `var` directly.
private final class ClockBox: @unchecked Sendable {
    private var value: Date
    private let lock = NSLock()
    init(_ value: Date) { self.value = value }
    func set(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        value = date
    }
    func read() -> Date {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

@available(iOS 17.0, macOS 14.0, *)
@MainActor
final class ToolAllowlistStoreTests: XCTestCase {

    private var storage: InMemoryAppGroupStorage!
    private var clock: ClockBox!
    private var store: ToolAllowlistStore!

    override func setUp() async throws {
        try await super.setUp()
        storage = InMemoryAppGroupStorage()
        clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        store = makeStore(storage: storage)
    }

    override func tearDown() async throws {
        storage = nil
        clock = nil
        store = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeStore(storage: AppGroupStorage) -> ToolAllowlistStore {
        let box = clock!
        return ToolAllowlistStore(
            storage: storage,
            clock: { box.read() }
        )
    }

    // MARK: - Mutations

    func test_disable_updatesAllowlist() {
        XCTAssertTrue(store.allowlist.isEnabled("apply_ops"))
        store.disable("apply_ops")
        XCTAssertFalse(store.allowlist.isEnabled("apply_ops"))
    }

    func test_enable_updatesAllowlist() {
        store.disable("apply_ops")
        XCTAssertFalse(store.allowlist.isEnabled("apply_ops"))
        store.enable("apply_ops")
        XCTAssertTrue(store.allowlist.isEnabled("apply_ops"))
    }

    func test_toggle_flipsState() {
        XCTAssertTrue(store.allowlist.isEnabled("read_screen"))
        store.toggle("read_screen")
        XCTAssertFalse(store.allowlist.isEnabled("read_screen"))
        store.toggle("read_screen")
        XCTAssertTrue(store.allowlist.isEnabled("read_screen"))
    }

    func test_reset_restoresDefaults() {
        store.disable("apply_ops")
        store.disable("read_screen")
        store.disable("manage_notes")

        XCTAssertFalse(store.allowlist.isEnabled("apply_ops"))

        store.reset()

        for tool in ToolAllowlist.knownTools {
            XCTAssertTrue(
                store.allowlist.isEnabled(tool),
                "After reset, \(tool) should be enabled"
            )
        }
    }

    func test_mutations_updateTimestamp() {
        let t1 = Date(timeIntervalSince1970: 2_000_000_000)
        clock.set(t1)
        store.disable("apply_ops")
        XCTAssertEqual(store.allowlist.updatedAt, t1)

        let t2 = Date(timeIntervalSince1970: 2_000_000_500)
        clock.set(t2)
        store.enable("apply_ops")
        XCTAssertEqual(store.allowlist.updatedAt, t2)
    }

    // MARK: - Persistence

    func test_persistence_roundTrip() {
        // Disable some tools.
        store.disable("apply_ops")
        store.disable("read_screen")

        // Verify state hits storage.
        XCTAssertNotNil(storage.data(forKey: ToolAllowlistStore.storageKey))

        // Construct a fresh store against the same backend — it
        // should rehydrate the disabled toggles.
        let reloaded = makeStore(storage: storage)
        XCTAssertFalse(reloaded.allowlist.isEnabled("apply_ops"))
        XCTAssertFalse(reloaded.allowlist.isEnabled("read_screen"))
        XCTAssertTrue(reloaded.allowlist.isEnabled("browse_web"))
    }

    func test_persistence_emptyStorage_yieldsDefault() {
        // Fresh empty backend → the store should start from defaults.
        let freshStorage = InMemoryAppGroupStorage()
        let fresh = makeStore(storage: freshStorage)
        for tool in ToolAllowlist.knownTools {
            XCTAssertTrue(fresh.allowlist.isEnabled(tool))
        }
    }

    func test_persistence_corruptBlob_fallsBackToDefault() {
        // Put garbage in the slot — store should swallow it and
        // default to the permissive allowlist.
        storage.setData(Data([0xFF, 0x00, 0xDE, 0xAD]), forKey: ToolAllowlistStore.storageKey)
        let fresh = makeStore(storage: storage)
        for tool in ToolAllowlist.knownTools {
            XCTAssertTrue(fresh.allowlist.isEnabled(tool))
        }
    }

    func test_reset_persistsToStorage() {
        store.disable("apply_ops")
        store.reset()

        // Reconstruct — the reset must have flushed defaults.
        let reloaded = makeStore(storage: storage)
        XCTAssertTrue(reloaded.allowlist.isEnabled("apply_ops"))
    }

    // MARK: - Checker integration

    func test_defaultChecker_allowedTool_returnsNil() {
        // `DefaultToolAllowlistChecker` reads the shared store; we
        // can't swap that out without mutating a singleton. Instead
        // assert the blocked-reason formatter emits the expected
        // copy so Wave 5 can lock it in.
        let reason = DefaultToolAllowlistChecker.blockedReason(for: "apply_ops")
        XCTAssertTrue(reason.contains("apply_ops"))
        XCTAssertTrue(reason.contains("Settings"))
    }

    func test_staticChecker_blockedTool_returnsReason() {
        let checker = StaticToolAllowlistChecker(blocked: ["apply_ops"])
        XCTAssertNil(checker.checkAllowed(tool: "browse_web"))
        XCTAssertEqual(checker.checkAllowed(tool: "apply_ops"), "apply_ops is disabled.")
    }
}
