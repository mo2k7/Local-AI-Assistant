import Foundation
import AppKit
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

@Test
@MainActor
func streamingRenderCoordinatorKeepsLaterFramesMonotonic() async {
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(sleep: { _ in await gate.wait() })
    let rowID = UUID()
    var visible = ""
    var didFinish = false
    await coordinator.enqueue(rowID: rowID, delta: "A complete first sentence.",
                              finalText: "A complete first sentence.", isDone: false) { _, text, done in
        if let text { visible = text }
        if done { didFinish = true }
    }
    await eventually { await gate.parked == 1 }
    await gate.release()
    await eventually { visible == "A complete first sentence." }

    // A delayed actor hop from an older chunk must not shrink text next frame.
    await coordinator.enqueue(rowID: rowID, delta: "A", finalText: "A", isDone: false) { _, text, done in
        if let text { visible = text }
        if done { didFinish = true }
    }
    // An empty terminal update flushes anything pending without a wall-clock race.
    await coordinator.enqueue(rowID: rowID, delta: "", finalText: nil, isDone: true) { _, text, done in
        if let text { visible = text }
        if done { didFinish = true }
    }
    await eventually { didFinish }
    await gate.release()
    #expect(visible == "A complete first sentence.")
}

@Test
@MainActor
func streamingRenderCoordinatorCoalescesTokenBurstsWithoutLosingText() async {
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(sleep: { _ in await gate.wait() })
    let rowID = UUID()
    var applied: [String] = []
    var expected = ""
    for _ in 0..<120 {
        expected += "hello "
        await coordinator.enqueue(rowID: rowID, delta: "hello ", finalText: expected, isDone: false) { _, text, _ in
            if let text { applied.append(text) }
        }
    }
    await eventually { await gate.parked == 1 }
    #expect(applied.isEmpty)
    await gate.release()
    await eventually { applied.count == 1 }
    #expect(applied == [expected])
    await coordinator.cancelAll()
}

@Test
@MainActor
func streamingRenderCoordinatorPreservesCombiningScalarGrowth() async {
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(sleep: { _ in await gate.wait() })
    let rowID = UUID()
    let complete = "e\u{0301}"
    var visible = ""
    await coordinator.enqueue(rowID: rowID, delta: "", finalText: complete, isDone: false) { _, text, _ in
        if let text { visible = text }
    }
    await coordinator.enqueue(rowID: rowID, delta: "", finalText: "e", isDone: false) { _, text, _ in
        if let text { visible = text }
    }
    await eventually { await gate.parked == 1 }
    await gate.release()
    await eventually { !visible.isEmpty }
    #expect(visible == complete)
}

@Test
@MainActor
func streamingRowRejectsLateShorterSnapshotsButFinalContentCanReplace() {
    let row = MessageRowModel(role: .assistant, content: "e\u{0301}", isStreaming: true)
    row.replaceStreamingSnapshot("e")
    #expect(row.content == "e\u{0301}")
    row.replaceStreamingSnapshot("e\u{0301}lan")
    #expect(row.content == "e\u{0301}lan")
    row.isStreaming = false
    row.replaceStreamingSnapshot("Late update that must not appear")
    #expect(row.content == "e\u{0301}lan")
    row.replaceContent("Authoritative final reply")
    #expect(row.content == "Authoritative final reply")
}

@Test
@MainActor
func streamingRenderCoordinatorDiscardKeepsAnotherRequestsPendingFrame() async {
    let gate = FrameGate()
    let coordinator = StreamingRenderCoordinator(sleep: { _ in await gate.wait() })
    let oldRow = UUID()
    let newRow = UUID()
    var applied: [String] = []
    await coordinator.enqueue(rowID: oldRow, delta: "old", finalText: "old", isDone: false) { _, text, _ in
        if let text { applied.append(text) }
    }
    await coordinator.enqueue(rowID: newRow, delta: "new", finalText: "new", isDone: false) { _, text, _ in
        if let text { applied.append(text) }
    }
    await coordinator.discard(rowID: oldRow)
    await eventually { await gate.parked == 1 }
    await gate.release()
    await eventually { applied.count == 1 }
    #expect(applied == ["new"])
    await coordinator.cancelAll()
}

@Test
func manualScrollSuspendsFollowUntilOwnerReturnsToBottom() {
    var follow = MessageListScrollFollowState()
    #expect(follow.shouldFollow)
    follow.userScrollBegan()
    #expect(!follow.shouldFollow)
    follow.userScrollEnded(distanceFromBottom: 900)
    #expect(!follow.shouldFollow)
    // Incoming content and completion do not change the owner's scroll intent.
    #expect(!follow.isPinned)
    follow.userScrollBegan()
    follow.userScrollEnded(distanceFromBottom: 12)
    #expect(follow.shouldFollow)
}

@Test
func manualScrollNearBottomStillBlocksPendingFrameUntilGestureEnds() {
    var follow = MessageListScrollFollowState()
    follow.userScrollBegan()
    #expect(!follow.shouldFollow)
    follow.userScrollEnded(distanceFromBottom: 140)
    #expect(follow.shouldFollow)
    follow.userScrollBegan()
    follow.userScrollEnded(distanceFromBottom: 141)
    #expect(!follow.shouldFollow)
    follow.jumpToLive()
    #expect(follow.shouldFollow)
}

@Test
@MainActor
func nativeScrollIntentObserverUsesOnlyItsEnclosingScrollView() {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1200))
    let observer = MessageListScrollIntentView(frame: .zero)
    document.addSubview(observer)
    scroll.documentView = document
    var events: [Bool] = []
    observer.onScroll = { active, _ in events.append(active) }
    observer.observeEnclosingScrollView()
    let other = NSScrollView()
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: other)
    #expect(events.isEmpty)
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    #expect(events == [true, true, false])
    observer.stopObserving()
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    #expect(events == [true, true, false])
}
