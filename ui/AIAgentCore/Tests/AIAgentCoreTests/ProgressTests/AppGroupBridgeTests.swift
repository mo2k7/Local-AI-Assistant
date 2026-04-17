//
//  AppGroupBridgeTests.swift
//  AIAgentCore — Progress module tests (Wave 1 Agent A)
//
//  Exercises the storage abstraction (save/load/remove) and the
//  in-process Darwin notification fan-out.
//

import XCTest
@testable import AIAgentCore

final class AppGroupBridgeTests: XCTestCase {

    // MARK: Helpers

    private func makeBridge() -> AppGroupBridge {
        AppGroupBridge(storage: InMemoryAppGroupStorage())
    }

    private func makeSession(id: UUID = UUID(), response: String = "text") -> SiriSession {
        // Use whole-second dates — JSONEncoder ISO8601 strategy
        // truncates fractional seconds, which breaks strict equality
        // round-trips on `startedAt`/`lastUpdated` when constructed
        // from `Date()`.
        SiriSession(
            id: id,
            status: .executing,
            currentAction: "Thinking…",
            responseText: response,
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastUpdated: Date(timeIntervalSince1970: 1_700_000_000),
            originalQuery: "q"
        )
    }

    // MARK: save / load

    func test_saveAndLoad_roundTrip() {
        let bridge = makeBridge()
        let session = makeSession()
        bridge.save(session)
        let loaded = bridge.load(id: session.id)
        XCTAssertEqual(loaded, session)
    }

    func test_load_returnsNilForMissingSession() {
        let bridge = makeBridge()
        XCTAssertNil(bridge.load(id: UUID()))
    }

    func test_save_overwritesExistingRecord() {
        let bridge = makeBridge()
        var session = makeSession()
        bridge.save(session)
        session.responseText = "updated"
        bridge.save(session)
        XCTAssertEqual(bridge.load(id: session.id)?.responseText, "updated")
    }

    func test_remove_deletesRecord() {
        let bridge = makeBridge()
        let session = makeSession()
        bridge.save(session)
        bridge.remove(id: session.id)
        XCTAssertNil(bridge.load(id: session.id))
    }

    // MARK: Active session ID

    func test_activeSessionID_roundTrip() {
        let bridge = makeBridge()
        let id = UUID()
        bridge.activeSessionID = id
        XCTAssertEqual(bridge.activeSessionID, id)
        bridge.activeSessionID = nil
        XCTAssertNil(bridge.activeSessionID)
    }

    // MARK: Enumeration

    func test_allSessions_returnsEverythingOrderedByLastUpdated() {
        let bridge = makeBridge()
        let older = SiriSession(id: UUID(), lastUpdated: Date(timeIntervalSince1970: 10))
        let newer = SiriSession(id: UUID(), lastUpdated: Date(timeIntervalSince1970: 100))
        bridge.save(newer)
        bridge.save(older)
        let ids = bridge.allSessions().map(\.id)
        XCTAssertEqual(ids, [older.id, newer.id])
    }

    // MARK: Darwin notifications (in-process)

    func test_darwinNotification_delivered() {
        let bridge = makeBridge()
        let expectation = XCTestExpectation(description: "darwin callback invoked")
        let token = bridge.addDarwinObserver { expectation.fulfill() }
        bridge.postDarwinNotification()
        wait(for: [expectation], timeout: 0.1)
        _ = token // keep the subscription alive for the duration of the test
    }

    func test_darwinObserver_multipleSubscribersAllFire() {
        let bridge = makeBridge()
        let first = XCTestExpectation(description: "first observer")
        let second = XCTestExpectation(description: "second observer")
        let t1 = bridge.addDarwinObserver { first.fulfill() }
        let t2 = bridge.addDarwinObserver { second.fulfill() }
        bridge.postDarwinNotification()
        wait(for: [first, second], timeout: 0.1)
        _ = t1; _ = t2
    }

    func test_darwinObserver_invalidatedTokenStopsDelivery() {
        let bridge = makeBridge()
        let counter = Counter()
        let token = bridge.addDarwinObserver { counter.increment() }
        bridge.postDarwinNotification()
        XCTAssertEqual(counter.value, 1)
        token.invalidate()
        bridge.postDarwinNotification()
        XCTAssertEqual(counter.value, 1)
    }

    // MARK: Counter helper

    private final class Counter: @unchecked Sendable {
        private var _value = 0
        private let lock = NSLock()
        func increment() { lock.lock(); _value += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return _value }
    }

    // MARK: Session key format

    func test_sessionKey_usesStablePrefix() {
        let id = UUID()
        let key = AppGroupBridge.sessionKey(for: id)
        XCTAssertEqual(key, "progress.session." + id.uuidString)
    }
}
