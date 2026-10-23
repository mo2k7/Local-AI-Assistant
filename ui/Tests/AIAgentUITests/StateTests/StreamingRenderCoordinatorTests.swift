import Foundation
import Testing
@testable import AIAgentApp

/// Waits (bounded) until the coordinator has flushed at least once, then a further quiet
/// period, so a second, unwanted flush would also be observed. Frame intervals here are
/// far longer than the gap between two `enqueue` hops even on a loaded machine, so the
/// assertions test coalescing rather than scheduler timing.
@MainActor
private func waitForFlushes(
    _ count: () -> Int, deadline: Duration = .seconds(3), quiet: Duration = .milliseconds(300)
) async {
    let clock = ContinuousClock()
    let end = clock.now + deadline
    while count() == 0 && clock.now < end {
        try? await Task.sleep(for: .milliseconds(10))
    }
    try? await Task.sleep(for: quiet)
}

@Test
@MainActor
func streamingRenderCoordinatorCoalescesRapidUpdatesIntoSingleFlush() async {
    let coordinator = StreamingRenderCoordinator(
        frameIntervalNanoseconds: 150_000_000,
        heavyFrameIntervalNanoseconds: 200_000_000,
        saturatedFrameIntervalNanoseconds: 250_000_000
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

    await waitForFlushes { applied.count }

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
    let coordinator = StreamingRenderCoordinator(
        frameIntervalNanoseconds: 150_000_000,
        heavyFrameIntervalNanoseconds: 200_000_000,
        saturatedFrameIntervalNanoseconds: 250_000_000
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

    await waitForFlushes { applied.count }

    #expect(applied.count == 1)
    #expect(applied.first?.finalText == "Hello, world")
}
