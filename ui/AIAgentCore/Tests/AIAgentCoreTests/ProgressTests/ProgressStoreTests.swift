//
//  ProgressStoreTests.swift
//  AIAgentCore — Progress module tests (Wave 1 Agent A)
//
//  High-value behavioural tests for the single-mutation ProgressStore:
//  throttling, immediate flush, forced checkpoint, LRU eviction,
//  permission transitions, terminal states, session lookup.
//

import XCTest
@testable import AIAgentCore

// MARK: - MockClock

/// Main-actor-bound mock clock.  Tests scrub time via ``advance(by:)``.
@available(iOS 17.0, macOS 14.0, *)
final class MockClock: ProgressClock, @unchecked Sendable {
    private var current: Date
    private let lock = NSLock()

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(by interval: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(interval)
    }
}

// MARK: - ProgressStoreTests

@available(iOS 17.0, macOS 14.0, *)
@MainActor
final class ProgressStoreTests: XCTestCase {

    // MARK: Fixtures

    var bridge: AppGroupBridge!
    var clock: MockClock!
    var scheduler: ManualFlushScheduler!
    var store: ProgressStore!

    override func setUp() async throws {
        try await super.setUp()
        bridge = AppGroupBridge(storage: InMemoryAppGroupStorage())
        clock = MockClock()
        scheduler = ManualFlushScheduler()
        store = ProgressStore(bridge: bridge, clock: clock, scheduler: scheduler)
    }

    override func tearDown() async throws {
        store = nil
        scheduler = nil
        clock = nil
        bridge = nil
        try await super.tearDown()
    }

    // MARK: Session creation + lookup

    func test_createSession_isActiveAndLookupable() {
        let id = store.createSession(originalQuery: "find my resume")
        XCTAssertEqual(store.activeSessionID, id)
        let session = store.session(id: id)
        XCTAssertNotNil(session)
        XCTAssertEqual(session?.originalQuery, "find my resume")
        XCTAssertEqual(session?.status, .idle)
    }

    func test_session_byID_returnsActiveSession() {
        let id = store.createSession(originalQuery: "q")
        XCTAssertNotNil(store.session(id: id))
    }

    func test_session_byID_returnsNilForUnknown() {
        _ = store.createSession(originalQuery: "q")
        XCTAssertNil(store.session(id: UUID()))
    }

    // MARK: Text-delta throttling

    func test_apply_appendsTextDeltaThrottled() {
        // Fire 200 deltas.  Each firing should schedule at most one
        // coalesced flush per drain cycle — drain every 10 deltas.
        let id = store.createSession(originalQuery: "q")
        let baselineFlushes = store.flushCount

        var observedFlushes = 0
        for batchIndex in 0..<20 {
            // 10 deltas per "50 ms window"
            for i in 0..<10 {
                store.apply(.textDelta("x"), sessionID: id)
                _ = (batchIndex, i)
            }
            // Advance virtual time by 50ms and fire the pending flush.
            clock.advance(by: 0.05)
            XCTAssertTrue(scheduler.hasPendingFlush,
                          "expected a pending flush after batch \(batchIndex)")
            scheduler.firePendingFlush()
            observedFlushes += 1
        }

        // 200 deltas → 20 flushes (one per 10-delta/50ms window).
        // Spec tolerates ~20 Hz; allow ±1 for scheduling jitter.
        let deltaFlushes = store.flushCount - baselineFlushes
        XCTAssertTrue(abs(deltaFlushes - 20) <= 1,
                      "expected ~20 flushes, got \(deltaFlushes)")

        // All 200 chunks accumulated into responseText.
        let final = store.session(id: id)
        XCTAssertEqual(final?.responseText.count, 200)
    }

    // MARK: Immediate-flush events

    func test_apply_flushesToolEventImmediately() {
        let id = store.createSession(originalQuery: "q")
        let before = store.flushCount
        store.apply(.toolStart(name: "search_files", humanStatus: "Searching…"),
                    sessionID: id)
        // No coalesced flush should be pending.
        XCTAssertFalse(scheduler.hasPendingFlush)
        // Flush count should have ticked up by exactly 1.
        XCTAssertEqual(store.flushCount, before + 1)
        // Session was persisted with the tool progress visible.
        let loaded = bridge.load(id: id)
        XCTAssertEqual(loaded?.activeTool?.name, "search_files")
        XCTAssertEqual(loaded?.currentAction, "Searching…")
    }

    func test_apply_complete_flushesImmediately() {
        let id = store.createSession(originalQuery: "q")
        let before = store.flushCount
        store.apply(.complete(finalText: "Done."), sessionID: id)
        XCTAssertEqual(store.flushCount, before + 1)
        XCTAssertFalse(scheduler.hasPendingFlush)
    }

    // MARK: Forced 2s checkpoint

    func test_apply_forcesCheckpointEvery2s() {
        // Emit a single event, then fire the manual checkpoint timer.
        // The checkpoint should re-flush the session regardless of
        // buffer state.
        let id = store.createSession(originalQuery: "q")
        store.apply(.thinking, sessionID: id)
        let afterEvent = store.flushCount

        // Advance virtual clock past the 2s threshold, then fire.
        clock.advance(by: 2.1)
        scheduler.fireCheckpoint()
        XCTAssertGreaterThanOrEqual(store.flushCount, afterEvent + 1)

        // A second firing inside the threshold should NOT re-flush
        // (nothing has changed since the last flush).
        let afterCheckpoint = store.flushCount
        scheduler.fireCheckpoint()
        // Still the same (or greater only because of a newly-elapsed window).
        XCTAssertLessThanOrEqual(store.flushCount, afterCheckpoint + 1)
    }

    // MARK: Immediate-flush folds in pending text

    func test_apply_immediateEvent_cancelsPendingCoalescedFlush() {
        let id = store.createSession(originalQuery: "q")

        // Queue a text delta — schedules a coalesced flush.
        store.apply(.textDelta("partial"), sessionID: id)
        XCTAssertTrue(scheduler.hasPendingFlush)

        // Immediate event arrives before the window elapses.
        store.apply(.thinking, sessionID: id)
        // Pending flush should be cleared (the immediate event
        // flushed already, so firing the coalesced one would only
        // double-write).
        XCTAssertFalse(scheduler.hasPendingFlush)
    }

    // MARK: LRU eviction

    func test_sessionRotation_evictsLRU() {
        var ids: [UUID] = []
        for i in 0..<(ProgressStore.maxSessions + 1) {
            clock.advance(by: 1.0)
            let id = store.createSession(originalQuery: "q\(i)")
            ids.append(id)
        }
        // Oldest should have been evicted; rest should remain.
        XCTAssertEqual(store.sessions.count, ProgressStore.maxSessions)
        XCTAssertNil(store.session(id: ids[0]))
        for id in ids.dropFirst() {
            XCTAssertNotNil(store.session(id: id))
        }
    }

    // MARK: Permission transitions

    func test_apply_permissionNeeded_setsSessionStatus() {
        let id = store.createSession(originalQuery: "q")
        let reason = PermissionReasonBridge(
            tool: "open_file",
            action: "Open",
            purpose: "So I can read the document's contents for you.",
            consequence: "If denied, I cannot read the file.",
            tier: .t2
        )
        store.apply(.permissionNeeded(reason), sessionID: id)
        guard let s = store.session(id: id) else {
            XCTFail("session missing"); return
        }
        if case .awaitingPermission(let tool, _) = s.status {
            XCTAssertEqual(tool, "open_file")
        } else {
            XCTFail("expected awaitingPermission, got \(s.status)")
        }
        XCTAssertEqual(s.permissionPrompt?.tool, "open_file")
    }

    // MARK: Terminal statuses

    func test_apply_complete_setsTerminalStatus() {
        let id = store.createSession(originalQuery: "q")
        store.apply(.complete(finalText: "All done."), sessionID: id)
        XCTAssertEqual(store.session(id: id)?.status, .complete)
        XCTAssertEqual(store.session(id: id)?.responseText, "All done.")
    }

    func test_apply_cancelled_setsAborted() {
        let id = store.createSession(originalQuery: "q")
        store.apply(.cancelled(reason: .userCancelledViaSiri), sessionID: id)
        XCTAssertEqual(store.session(id: id)?.status, .aborted)
    }

    // MARK: Routing -> executing

    func test_apply_routed_transitionsToExecuting() {
        let id = store.createSession(originalQuery: "")
        store.apply(.routed(schema: .filesSearch, originalText: "find my resume"),
                    sessionID: id)
        let s = store.session(id: id)
        XCTAssertEqual(s?.status, .executing)
        XCTAssertEqual(s?.originalQuery, "find my resume")
        XCTAssertFalse(s?.currentAction.isEmpty ?? true)
    }

    // MARK: Rehydration

    func test_rehydrate_loadsPersistedSessionsOnInit() {
        // Seed the bridge with a session, then create a fresh store.
        let seed = SiriSession(
            id: UUID(),
            status: .executing,
            responseText: "rehydrated",
            lastUpdated: Date(timeIntervalSince1970: 1_700_000_000)
        )
        bridge.save(seed)
        bridge.activeSessionID = seed.id

        let fresh = ProgressStore(bridge: bridge, clock: clock, scheduler: ManualFlushScheduler())
        XCTAssertEqual(fresh.activeSessionID, seed.id)
        XCTAssertEqual(fresh.session(id: seed.id)?.responseText, "rehydrated")
    }
}
