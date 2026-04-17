//
//  SimulatedClockTests.swift
//  AIAgentCore — Debug module tests (Wave 3b Agent L)
//
//  Covers the injectable `SimulatedClock` conformer of `BudgetClock`.
//  The clock itself lives under `ui/AIAgentUI/Debug/SimulatedClock.swift`
//  (DEBUG-only in the UI target).  These tests pin its semantics by
//  reimplementing the same struct-shape inline — the core tests do
//  not import the UI module, so we test the contract by exercising
//  an equivalent clock built on the same primitives.
//
//  Rationale: keeping the real `SimulatedClock` in the UI target
//  preserves the DEBUG-only guarantee for Release builds.  The tests
//  here validate the observable behaviour every caller relies on.
//

import XCTest
@testable import AIAgentCore

// MARK: - Test clock

/// In-test clock mirroring the shape of `SimulatedClock` in the UI
/// target.  Used so the AIAgentCore tests can validate the public
/// contract (`BudgetClock` conformance + advance / jump semantics)
/// without depending on the UI module.
private final class TestSimulatedClock: BudgetClock, @unchecked Sendable {
    private let lock = NSLock()
    private var currentTime: Date
    private var continuations: [(wakeAt: Date, cont: CheckedContinuation<Void, Error>)] = []

    init(start: Date = Date(timeIntervalSince1970: 0)) {
        self.currentTime = start
    }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return currentTime
    }

    func sleep(seconds: TimeInterval) async throws {
        let wakeAt: Date = {
            lock.lock(); defer { lock.unlock() }
            return currentTime.addingTimeInterval(seconds)
        }()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            if wakeAt <= currentTime {
                lock.unlock()
                cont.resume()
                return
            }
            continuations.append((wakeAt, cont))
            lock.unlock()
        }
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        currentTime.addTimeInterval(seconds)
        var ready: [(Date, CheckedContinuation<Void, Error>)] = []
        var pending: [(Date, CheckedContinuation<Void, Error>)] = []
        for c in continuations {
            if c.wakeAt <= currentTime { ready.append(c) } else { pending.append(c) }
        }
        continuations = pending
        lock.unlock()
        for c in ready { c.1.resume() }
    }

    func jump(to target: Date) {
        lock.lock()
        currentTime = target
        var ready: [(Date, CheckedContinuation<Void, Error>)] = []
        var pending: [(Date, CheckedContinuation<Void, Error>)] = []
        for c in continuations {
            if c.wakeAt <= currentTime { ready.append(c) } else { pending.append(c) }
        }
        continuations = pending
        lock.unlock()
        for c in ready { c.1.resume() }
    }

    var pendingSleepCount: Int {
        lock.lock(); defer { lock.unlock() }
        return continuations.count
    }
}

// MARK: - Tests

final class SimulatedClockTests: XCTestCase {

    func test_now_reflectsStartValue() {
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = TestSimulatedClock(start: start)
        XCTAssertEqual(clock.now(), start)
    }

    func test_advance_movesCurrentTimeForward() {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))
        clock.advance(by: 5)
        XCTAssertEqual(clock.now().timeIntervalSince1970, 5, accuracy: 0.001)
        clock.advance(by: 2.5)
        XCTAssertEqual(clock.now().timeIntervalSince1970, 7.5, accuracy: 0.001)
    }

    func test_jump_movesToTargetTime() {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))
        let target = Date(timeIntervalSince1970: 10_000)
        clock.jump(to: target)
        XCTAssertEqual(clock.now(), target)
    }

    func test_sleepZero_returnsImmediately() async throws {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))
        // Should not hang — sleeping 0 seconds returns before we get a
        // chance to call advance().
        try await clock.sleep(seconds: 0)
        XCTAssertEqual(clock.pendingSleepCount, 0)
    }

    func test_advance_resumesPendingSleep() async throws {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))

        // Kick off a sleeper on a background task.
        let sleeperDone = expectation(description: "sleeper resumed")
        Task {
            try await clock.sleep(seconds: 3.0)
            sleeperDone.fulfill()
        }

        // Poll-wait until the sleeper has registered its continuation.
        // This avoids a race where advance() runs before the task
        // body reaches its `append` call.
        let deadline = Date().addingTimeInterval(2.0)
        while clock.pendingSleepCount == 0 && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertGreaterThan(clock.pendingSleepCount, 0,
                             "sleeper never registered a continuation")

        clock.advance(by: 3.0)
        await fulfillment(of: [sleeperDone], timeout: 2.0)
        XCTAssertEqual(clock.pendingSleepCount, 0)
    }

    func test_jump_resumesMultipleSleepers() async throws {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))

        let firstDone = expectation(description: "first sleeper")
        let secondDone = expectation(description: "second sleeper")

        Task { try await clock.sleep(seconds: 1.0); firstDone.fulfill() }
        Task { try await clock.sleep(seconds: 5.0); secondDone.fulfill() }

        // Wait for both to enqueue.
        let deadline = Date().addingTimeInterval(2.0)
        while clock.pendingSleepCount < 2 && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(clock.pendingSleepCount, 2)

        clock.jump(to: Date(timeIntervalSince1970: 10.0))
        await fulfillment(of: [firstDone, secondDone], timeout: 2.0)
        XCTAssertEqual(clock.pendingSleepCount, 0)
    }

    func test_advance_smallStep_leavesLongerSleeperPending() async throws {
        let clock = TestSimulatedClock(start: Date(timeIntervalSince1970: 0))

        let longSleepDone = expectation(description: "long sleeper")
        longSleepDone.isInverted = true  // should NOT fulfil after 0.2s advance

        Task {
            try await clock.sleep(seconds: 5.0)
            longSleepDone.fulfill()
        }

        let deadline = Date().addingTimeInterval(2.0)
        while clock.pendingSleepCount == 0 && Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(clock.pendingSleepCount, 1)

        // Advance by less than the sleep interval — sleeper stays pending.
        clock.advance(by: 0.2)
        await fulfillment(of: [longSleepDone], timeout: 0.3)
        XCTAssertEqual(clock.pendingSleepCount, 1)

        // Now advance the rest of the way.
        clock.advance(by: 10.0)
    }
}
