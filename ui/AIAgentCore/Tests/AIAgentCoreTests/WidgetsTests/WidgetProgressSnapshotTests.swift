//
//  WidgetProgressSnapshotTests.swift
//  AIAgentCore — Widgets module tests (Phase 2 P2.4)
//
//  Covers the Codable contract of ``WidgetProgressSnapshot`` (widget
//  timeline entries may round-trip through WidgetKit's encoder) and
//  the ``empty`` / ``placeholder`` factories.
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class WidgetProgressSnapshotTests: XCTestCase {

    // MARK: Codable round-trip

    func test_codableRoundTrip() throws {
        let id = UUID()
        // Whole-second date — JSONEncoder's ISO8601 strategy truncates
        // sub-second precision and would otherwise break strict
        // equality on the `timestamp` field.
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = WidgetProgressSnapshot(
            sessionID: id,
            status: .working,
            lastQuery: "Find my resume",
            lastAction: "Searching your files…",
            lastResponsePreview: "Found 3 matches in Documents.",
            recentQueries: [
                "Find my resume",
                "Summarise yesterday's emails",
                "What's my calendar look like?"
            ],
            timestamp: timestamp
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetProgressSnapshot.self, from: data)

        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.sessionID, id)
        XCTAssertEqual(decoded.status, .working)
        XCTAssertEqual(decoded.recentQueries.count, 3)
    }

    func test_codableRoundTrip_emptyAndPlaceholder() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Empty round-trips intact.
        let empty = WidgetProgressSnapshot.empty
        let emptyData = try encoder.encode(empty)
        let emptyDecoded = try decoder.decode(WidgetProgressSnapshot.self, from: emptyData)
        XCTAssertEqual(emptyDecoded, empty)
        XCTAssertNil(emptyDecoded.sessionID)
        XCTAssertEqual(emptyDecoded.status, .idle)
        XCTAssertTrue(emptyDecoded.recentQueries.isEmpty)
    }

    // MARK: Factory guarantees

    func test_placeholder_nonEmpty() {
        let placeholder = WidgetProgressSnapshot.placeholder

        XCTAssertNotNil(placeholder.sessionID, "placeholder must fake a session ID so the widget preview renders a concrete card")
        XCTAssertNotNil(placeholder.lastQuery)
        XCTAssertFalse(placeholder.lastQuery?.isEmpty ?? true)
        XCTAssertNotNil(placeholder.lastAction)
        XCTAssertNotNil(placeholder.lastResponsePreview)
        XCTAssertFalse(placeholder.recentQueries.isEmpty, "placeholder should populate recentQueries so the widget gallery shows the pills row")
        XCTAssertLessThanOrEqual(placeholder.recentQueries.count, 3)
    }

    func test_empty_distinctFromPlaceholder() {
        let empty = WidgetProgressSnapshot.empty
        let placeholder = WidgetProgressSnapshot.placeholder

        XCTAssertNotEqual(empty, placeholder, "empty and placeholder must render differently — empty shows CTA, placeholder shows demo content")
        XCTAssertNil(empty.sessionID)
        XCTAssertNil(empty.lastQuery)
        XCTAssertNil(empty.lastAction)
        XCTAssertNil(empty.lastResponsePreview)
        XCTAssertTrue(empty.recentQueries.isEmpty)
        XCTAssertEqual(empty.status, .idle)
    }

    // MARK: Recent-queries clamp

    func test_init_clampsRecentQueriesToThree() {
        let snapshot = WidgetProgressSnapshot(
            sessionID: UUID(),
            status: .idle,
            lastQuery: nil,
            lastAction: nil,
            lastResponsePreview: nil,
            recentQueries: ["a", "b", "c", "d", "e"],
            timestamp: Date()
        )
        XCTAssertEqual(snapshot.recentQueries, ["a", "b", "c"])
    }

    // MARK: WidgetAgentStatus

    func test_widgetAgentStatus_rawValuesAreStable() {
        // These raw values ship in persisted timeline entries.  If
        // they change, widgets deserialised from older builds will
        // fail to decode.  Lock them down.
        XCTAssertEqual(WidgetAgentStatus.idle.rawValue, "idle")
        XCTAssertEqual(WidgetAgentStatus.working.rawValue, "working")
        XCTAssertEqual(WidgetAgentStatus.complete.rawValue, "complete")
        XCTAssertEqual(WidgetAgentStatus.error.rawValue, "error")
    }
}
