import Foundation
import Testing
@testable import AIAgentApp

/// A frame the test ends by hand: the coordinator's sleep parks here until `release()`.
/// Coalescing is then checked by construction instead of by racing a wall clock (Swift
/// Testing runs MainActor tests in parallel, so any fixed frame can be outrun).
private actor FrameGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var started = 0

    func wait() async {
        started += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    var parked: Int { waiters.count }
}

/// Polls (bounded, never asserting on time) until `condition` holds.
@MainActor
private func eventually(_ condition: () async -> Bool) async {
    let end = ContinuousClock.now + .seconds(10)
    while !(await condition()) && ContinuousClock.now < end {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@Test
@MainActor
func streamingRenderCoordinatorCoalescesRapidUpdatesIntoSingleFlush() async {
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(
        frameIntervalNanoseconds: 5_000_000,
        heavyFrameIntervalNanoseconds: 10_000_000,
        saturatedFrameIntervalNanoseconds: 15_000_000,
        sleep: { _ in await gate.wait() }
    )
    var applied: [(delta: String, finalText: String?, done: Bool)] = []
    let rowID = UUID()

    await coordinator.enqueue(
        rowID: rowID,
        delta: "Hel",
        finalText: nil,
        isDone: false
    ) { delta, finalText, done in
        applied.append((delta, finalText, done))
    }
    await coordinator.enqueue(
        rowID: rowID,
        delta: "lo",
        finalText: nil,
        isDone: false
    ) { delta, finalText, done in
        applied.append((delta, finalText, done))
    }

    // Both updates are queued while the frame is still open; end it now.
    await eventually { await gate.parked == 1 }
    #expect(await gate.started == 1)
    await gate.release()
    await eventually { applied.count >= 1 }
    await gate.release()  // nothing else may be waiting to flush

    #expect(applied.count == 1)
    #expect(applied.first?.delta == "Hello")
    #expect(applied.first?.finalText == nil)
    #expect(applied.first?.done == false)
}

@Test
@MainActor
func streamingRenderCoordinatorCancelAllDropsPendingFlush() async {
    let coordinator = StreamingRenderCoordinator(
        frameIntervalNanoseconds: 20_000_000,
        heavyFrameIntervalNanoseconds: 25_000_000,
        saturatedFrameIntervalNanoseconds: 30_000_000
    )
    var applyCount = 0

    await coordinator.enqueue(
        rowID: UUID(),
        delta: "partial",
        finalText: nil,
        isDone: false
    ) { _, _, _ in
        applyCount += 1
    }

    await coordinator.cancelAll()
    try? await Task.sleep(nanoseconds: 60_000_000)

    #expect(applyCount == 0)
}

@Test
@MainActor
func streamingRenderCoordinatorPrefersLongestSnapshotUnderReordering() async {
    // H-8: full-text snapshots can arrive out of order across the async Task
    // hops between the socket queue and the MainActor. The coordinator must keep
    // the LONGEST snapshot (== newest, since the server's accumulated text grows
    // monotonically) so a stale, shorter snapshot can never clobber a newer one.
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(
        frameIntervalNanoseconds: 5_000_000,
        heavyFrameIntervalNanoseconds: 10_000_000,
        saturatedFrameIntervalNanoseconds: 15_000_000,
        sleep: { _ in await gate.wait() }
    )
    var applied: [(delta: String, finalText: String?, done: Bool)] = []
    let rowID = UUID()

    // Newer (longer) snapshot enqueued first, then a stale, shorter one.
    await coordinator.enqueue(
        rowID: rowID, delta: "", finalText: "Hello, world", isDone: false
    ) { delta, finalText, done in applied.append((delta, finalText, done)) }
    await coordinator.enqueue(
        rowID: rowID, delta: "", finalText: "Hello", isDone: false
    ) { delta, finalText, done in applied.append((delta, finalText, done)) }

    // Both updates are queued while the frame is still open; end it now.
    await eventually { await gate.parked == 1 }
    #expect(await gate.started == 1)
    await gate.release()
    await eventually { applied.count >= 1 }
    await gate.release()  // nothing else may be waiting to flush

    #expect(applied.count == 1)
    #expect(applied.first?.finalText == "Hello, world")
}
