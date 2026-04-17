//
//  WidgetBridgeTests.swift
//  AIAgentCore — Widgets module tests (Phase 2 P2.4)
//
//  Integration-style tests for ``WidgetBridge``.  We seed an
//  ``InMemoryAppGroupStorage`` with serialised ``SiriSession`` records,
//  then assert the bridge picks the most-recent session and projects
//  it into the correct ``WidgetProgressSnapshot`` shape.
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class WidgetBridgeTests: XCTestCase {

    // MARK: Helpers

    /// Whole-second dates — the bridge round-trips sessions through
    /// ISO8601 JSON, which truncates fractional seconds.  Using
    /// integer timestamps keeps equality assertions deterministic.
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeStorage() -> InMemoryAppGroupStorage {
        InMemoryAppGroupStorage()
    }

    private func makeSession(
        id: UUID = UUID(),
        status: SessionStatus = .executing,
        query: String = "",
        currentAction: String = "",
        responseText: String = "",
        offset: TimeInterval = 0
    ) -> SiriSession {
        let when = epoch.addingTimeInterval(offset)
        return SiriSession(
            id: id,
            status: status,
            currentAction: currentAction,
            responseText: responseText,
            startedAt: when,
            lastUpdated: when,
            originalQuery: query
        )
    }

    // MARK: snapshot — no sessions

    func test_snapshot_withNoSessions_returnsEmpty() {
        let storage = makeStorage()
        let snapshot = WidgetBridge.snapshot(storage: storage)

        XCTAssertEqual(snapshot, .empty)
        XCTAssertNil(snapshot.sessionID)
        XCTAssertTrue(snapshot.recentQueries.isEmpty)
    }

    // MARK: snapshot — single session

    func test_snapshot_withOneSession_populatesFields() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)

        let session = makeSession(
            status: .executing,
            query: "Find my resume",
            currentAction: "Searching your files…",
            responseText: "I found 3 candidates in Documents.",
            offset: 100
        )
        bridge.save(session)

        let snapshot = WidgetBridge.snapshot(storage: storage)
        XCTAssertEqual(snapshot.sessionID, session.id)
        XCTAssertEqual(snapshot.status, .working)
        XCTAssertEqual(snapshot.lastQuery, "Find my resume")
        XCTAssertEqual(snapshot.lastAction, "Searching your files…")
        XCTAssertEqual(snapshot.lastResponsePreview, "I found 3 candidates in Documents.")
        XCTAssertEqual(snapshot.recentQueries, ["Find my resume"])
        XCTAssertEqual(snapshot.timestamp, session.lastUpdated)
    }

    func test_snapshot_preview_truncatedForLongResponses() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)

        let longText = String(repeating: "x", count: 500)
        bridge.save(makeSession(
            query: "q",
            responseText: longText,
            offset: 1
        ))

        let snapshot = WidgetBridge.snapshot(storage: storage)
        let preview = try? XCTUnwrap(snapshot.lastResponsePreview)
        XCTAssertNotNil(preview)
        if let preview {
            XCTAssertTrue(preview.hasSuffix("…"))
            // 200 chars of "x" + one ellipsis char ≈ 201 chars total.
            XCTAssertLessThanOrEqual(preview.count, 201)
        }
    }

    func test_snapshot_emptyResponseText_producesNilPreview() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)
        bridge.save(makeSession(query: "q", responseText: "   ", offset: 1))

        let snapshot = WidgetBridge.snapshot(storage: storage)
        XCTAssertNil(snapshot.lastResponsePreview)
    }

    // MARK: snapshot — multiple sessions

    func test_snapshot_withMultipleSessions_picksMostRecent() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)

        let older = makeSession(query: "older query", offset: 10)
        let middle = makeSession(query: "middle query", offset: 50)
        let newest = makeSession(
            status: .complete,
            query: "newest query",
            currentAction: "Done.",
            responseText: "Here's the summary.",
            offset: 100
        )

        // Save in arbitrary order — bridge should re-sort by lastUpdated.
        bridge.save(middle)
        bridge.save(newest)
        bridge.save(older)

        let snapshot = WidgetBridge.snapshot(storage: storage)
        XCTAssertEqual(snapshot.sessionID, newest.id)
        XCTAssertEqual(snapshot.lastQuery, "newest query")
        XCTAssertEqual(snapshot.status, .complete)

        // Recent queries come from all sessions, newest-first.
        XCTAssertEqual(
            snapshot.recentQueries,
            ["newest query", "middle query", "older query"]
        )
    }

    func test_snapshot_recentQueries_deduplicatesAndCapsAtThree() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)

        // Four unique queries, one repeated.  ProgressStore's
        // maxSessions is 5; we stay under so all five persist.
        let queries: [(TimeInterval, String)] = [
            (10, "alpha"),
            (20, "beta"),
            (30, "alpha"),  // repeat — should be deduped
            (40, "gamma"),
            (50, "delta")
        ]
        for (offset, q) in queries {
            bridge.save(makeSession(query: q, offset: offset))
        }

        let snapshot = WidgetBridge.snapshot(storage: storage)
        XCTAssertEqual(snapshot.recentQueries, ["delta", "gamma", "alpha"])
        XCTAssertEqual(snapshot.recentQueries.count, 3)
    }

    func test_snapshot_emptyQuery_omittedFromRecents() {
        let storage = makeStorage()
        let bridge = AppGroupBridge(storage: storage)

        bridge.save(makeSession(query: "real query", offset: 10))
        bridge.save(makeSession(query: "", offset: 20))

        let snapshot = WidgetBridge.snapshot(storage: storage)
        // Latest session has an empty query — lastQuery is nil but
        // the earlier real query still feeds `recentQueries`.
        XCTAssertNil(snapshot.lastQuery)
        XCTAssertEqual(snapshot.recentQueries, ["real query"])
    }

    // MARK: status mapping

    func test_widgetStatus_mapsExecutingToWorking() {
        XCTAssertEqual(WidgetBridge.widgetStatus(for: .executing), .working)
        XCTAssertEqual(WidgetBridge.widgetStatus(for: .resuming), .working)
        XCTAssertEqual(
            WidgetBridge.widgetStatus(for: .awaitingPermission(tool: "t", resource: "r")),
            .working
        )
    }

    func test_widgetStatus_mapsCompleteAndArchivedToComplete() {
        XCTAssertEqual(WidgetBridge.widgetStatus(for: .complete), .complete)
        XCTAssertEqual(
            WidgetBridge.widgetStatus(for: .archived(reason: .completed)),
            .complete
        )
    }

    func test_widgetStatus_mapsAbortedToError() {
        XCTAssertEqual(WidgetBridge.widgetStatus(for: .aborted), .error)
    }

    func test_widgetStatus_mapsIdleAndSuspendedToIdle() {
        XCTAssertEqual(WidgetBridge.widgetStatus(for: .idle), .idle)
        XCTAssertEqual(
            WidgetBridge.widgetStatus(for: .suspended(reason: .timeout, at: Date())),
            .idle
        )
    }

    // MARK: nextUpdateDate

    func test_nextUpdateDate_workingStatus_shortInterval() {
        let snapshot = WidgetProgressSnapshot(
            sessionID: UUID(),
            status: .working,
            lastQuery: "q",
            lastAction: "Searching…",
            lastResponsePreview: nil,
            recentQueries: [],
            timestamp: epoch
        )
        let next = WidgetBridge.nextUpdateDate(for: snapshot, referenceDate: epoch)
        let delta = next.timeIntervalSince(epoch)
        XCTAssertEqual(delta, WidgetBridge.workingRefreshInterval, accuracy: 0.001)
        // Working sessions must refresh much faster than idle ones.
        XCTAssertLessThan(delta, WidgetBridge.idleRefreshInterval)
    }

    func test_nextUpdateDate_idleStatus_longInterval() {
        let snapshot = WidgetProgressSnapshot(
            sessionID: nil,
            status: .idle,
            lastQuery: nil,
            lastAction: nil,
            lastResponsePreview: nil,
            recentQueries: [],
            timestamp: epoch
        )
        let next = WidgetBridge.nextUpdateDate(for: snapshot, referenceDate: epoch)
        let delta = next.timeIntervalSince(epoch)
        XCTAssertEqual(delta, WidgetBridge.idleRefreshInterval, accuracy: 0.001)
        // Idle should back off to at least 5 minutes — this prevents
        // widgets from exhausting WidgetKit's refresh budget on
        // devices that sit idle overnight.
        XCTAssertGreaterThan(delta, 5 * 60)
    }

    func test_nextUpdateDate_completeAndErrorIntervals() {
        let complete = WidgetProgressSnapshot(
            sessionID: UUID(),
            status: .complete,
            lastQuery: "q",
            lastAction: "Done.",
            lastResponsePreview: "ok",
            recentQueries: ["q"],
            timestamp: epoch
        )
        let error = WidgetProgressSnapshot(
            sessionID: UUID(),
            status: .error,
            lastQuery: "q",
            lastAction: "Failed.",
            lastResponsePreview: nil,
            recentQueries: ["q"],
            timestamp: epoch
        )

        let completeNext = WidgetBridge.nextUpdateDate(for: complete, referenceDate: epoch)
        let errorNext = WidgetBridge.nextUpdateDate(for: error, referenceDate: epoch)

        XCTAssertEqual(
            completeNext.timeIntervalSince(epoch),
            WidgetBridge.completeRefreshInterval,
            accuracy: 0.001
        )
        XCTAssertEqual(
            errorNext.timeIntervalSince(epoch),
            WidgetBridge.errorRefreshInterval,
            accuracy: 0.001
        )
        // Error refresh should be more aggressive than complete —
        // user likely tried a fix and wants to see it take effect.
        XCTAssertLessThan(
            WidgetBridge.errorRefreshInterval,
            WidgetBridge.completeRefreshInterval
        )
    }
}
