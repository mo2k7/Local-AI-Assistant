//
//  SimulatedClock.swift
//  AIAgentUI — Debug Siri Simulator (Wave 3b Agent L)
//
//  Injectable `BudgetClock` conformer used by the DEBUG-only Siri
//  simulator.  Time advances only when the test / simulator calls
//  `advance(by:)` or `jump(to:)`; `sleep(seconds:)` blocks the caller
//  until the simulated time reaches the wake-at deadline.
//
//  This file is DEBUG-only; it MUST NOT leak into Release binaries
//  (verified by `scripts/verify_debug_symbols.sh`).
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.3.
//

#if DEBUG
import Foundation
import AIAgentCore

/// Deterministic `BudgetClock` for the Debug Siri Simulator.
///
/// Usage (from a test / simulator):
///
///     let clock = SimulatedClock()
///     // In an async task:
///     try await clock.sleep(seconds: 3)
///     // From elsewhere, resume the sleeper:
///     clock.advance(by: 3)
///
/// Pending sleepers whose wake-at timestamp is `<=` the new current
/// time are resumed in the order they were enqueued.
@available(iOS 17.0, macOS 14.0, *)
public final class SimulatedClock: BudgetClock, @unchecked Sendable {

    // MARK: Internal state

    private let lock = NSLock()
    private var currentTime: Date
    /// Pending sleepers.  Ordered by insertion (FIFO), partitioned on
    /// advance.
    private var continuations: [(wakeAt: Date, cont: CheckedContinuation<Void, Error>)] = []

    // MARK: Init

    /// Create a clock pinned at `start` (epoch by default).
    public init(start: Date = Date(timeIntervalSince1970: 0)) {
        self.currentTime = start
    }

    // MARK: BudgetClock

    public func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return currentTime
    }

    /// Block the caller until simulated time advances by `seconds`.
    ///
    /// The returned async call suspends forever until another thread
    /// calls ``advance(by:)`` (or ``jump(to:)``) and moves the clock
    /// past the wake-at point.  Throwing because the underlying
    /// protocol is throwing — this implementation never actually
    /// throws on its own.
    public func sleep(seconds: TimeInterval) async throws {
        let wakeAt: Date = {
            lock.lock(); defer { lock.unlock() }
            return currentTime.addingTimeInterval(seconds)
        }()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // If wakeAt is already in the past (e.g. seconds <= 0 or a
            // prior advance raced ahead), resume immediately without
            // enqueuing.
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

    // MARK: Time manipulation

    /// Advance simulated time by `seconds`.  Wakes any pending
    /// sleeper whose wake-at is now `<=` the new current time.
    public func advance(by seconds: TimeInterval) {
        lock.lock()
        currentTime.addTimeInterval(seconds)
        let (ready, pending) = continuations.partitioned { $0.wakeAt <= currentTime }
        continuations = pending
        lock.unlock()
        for c in ready { c.cont.resume() }
    }

    /// Jump directly to a specific target time.  Wakes any pending
    /// sleeper whose wake-at is `<=` the target.
    public func jump(to target: Date) {
        lock.lock()
        currentTime = target
        let (ready, pending) = continuations.partitioned { $0.wakeAt <= currentTime }
        continuations = pending
        lock.unlock()
        for c in ready { c.cont.resume() }
    }

    /// Number of sleepers currently waiting — useful for test assertions.
    public var pendingSleepCount: Int {
        lock.lock(); defer { lock.unlock() }
        return continuations.count
    }
}

// MARK: - Array partitioning helper

extension Array {
    /// Split into `(matching, non-matching)` preserving order.
    fileprivate func partitioned(_ predicate: (Element) -> Bool) -> ([Element], [Element]) {
        var a: [Element] = []
        var b: [Element] = []
        for x in self {
            if predicate(x) { a.append(x) } else { b.append(x) }
        }
        return (a, b)
    }
}
#endif
