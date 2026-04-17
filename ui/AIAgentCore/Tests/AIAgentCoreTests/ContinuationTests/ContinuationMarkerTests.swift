//
//  ContinuationMarkerTests.swift
//  AIAgentCoreTests — Continuation module (Wave 1 Agent D)
//
//  Round-trip coverage for the App Group handoff payload.  These
//  tests are intentionally pure-data: they exercise Codable, identity
//  stability, and date precision — the actual write/read against
//  `UserDefaults(suiteName:)` is covered by Wave 2's AppGroupBridge
//  tests.
//

import XCTest
@testable import AIAgentCore

final class ContinuationMarkerTests: XCTestCase {

    // MARK: Helpers

    /// Build an encoder / decoder pair whose date strategy round-trips
    /// to millisecond precision (JSON double → `Date` loses sub-ms
    /// precision by default).  The test ``test_capturedAt_roundTripsPrecisely``
    /// asserts this explicitly.
    private func codec() -> (JSONEncoder, JSONDecoder) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return (enc, dec)
    }

    private func sampleMarker(
        id: UUID = UUID(),
        capturedAt: Date = Date(timeIntervalSince1970: 1_734_000_000.123)
    ) -> ContinuationMarker {
        let sessionID = UUID()
        let history: [ChatMessageSerialized] = [
            .init(role: "user",
                  content: "Find my resume",
                  timestamp: Date(timeIntervalSince1970: 1_733_999_990.0)),
            .init(role: "assistant",
                  content: "Looking…",
                  timestamp: Date(timeIntervalSince1970: 1_733_999_991.0))
        ]
        let tools: [ToolCallRecordSerialized] = [
            .init(toolName: "search_files",
                  argsJSON: #"{"query":"resume","folder":"/Documents"}"#,
                  resultJSON: #"{"hits":3}"#,
                  completedAt: Date(timeIntervalSince1970: 1_733_999_993.0)),
            .init(toolName: "read_document",
                  argsJSON: #"{"path":"/Documents/resume.pdf"}"#,
                  resultJSON: nil,
                  completedAt: nil)
        ]
        return ContinuationMarker(
            id: id,
            sessionID: sessionID,
            originalQuery: "Find my resume",
            capturedHistory: history,
            toolResultsSoFar: tools,
            partialResponseText: "I'm looking through your Documents folder…",
            grantsActiveIDs: [UUID(), UUID()],
            capturedAt: capturedAt
        )
    }

    // MARK: Tests

    func test_codableRoundTrip_fullFields() throws {
        let (enc, dec) = codec()
        let original = sampleMarker()

        let data = try enc.encode(original)
        let decoded = try dec.decode(ContinuationMarker.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.sessionID, original.sessionID)
        XCTAssertEqual(decoded.originalQuery, original.originalQuery)
        XCTAssertEqual(decoded.partialResponseText, original.partialResponseText)
        XCTAssertEqual(decoded.grantsActiveIDs, original.grantsActiveIDs)
        XCTAssertEqual(decoded.capturedHistory, original.capturedHistory)
        XCTAssertEqual(decoded.toolResultsSoFar, original.toolResultsSoFar)
        // Full value equality — confirms Hashable synthesis is coherent.
        XCTAssertEqual(decoded, original)
    }

    func test_id_isStableAcrossSerialization() throws {
        let (enc, dec) = codec()
        let fixedID = UUID(uuidString: "DEADBEEF-1234-5678-9ABC-DEF012345678")!
        let original = sampleMarker(id: fixedID)

        let data = try enc.encode(original)
        let decoded = try dec.decode(ContinuationMarker.self, from: data)

        XCTAssertEqual(decoded.id, fixedID)
        // Double-trip — the notification payload writes the id as a
        // string, so we also confirm the UUID survives a string
        // round-trip in the same lifecycle.
        let asString = decoded.id.uuidString
        XCTAssertEqual(UUID(uuidString: asString), fixedID)
    }

    func test_emptyHistory_andEmptyToolResults_handled() throws {
        let (enc, dec) = codec()
        let sessionID = UUID()
        let original = ContinuationMarker(
            sessionID: sessionID,
            originalQuery: "",
            capturedHistory: [],
            toolResultsSoFar: [],
            partialResponseText: "",
            grantsActiveIDs: [],
            capturedAt: Date(timeIntervalSince1970: 0)
        )

        let data = try enc.encode(original)
        let decoded = try dec.decode(ContinuationMarker.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.capturedHistory.isEmpty)
        XCTAssertTrue(decoded.toolResultsSoFar.isEmpty)
        XCTAssertTrue(decoded.grantsActiveIDs.isEmpty)
        XCTAssertEqual(decoded.partialResponseText, "")
    }

    func test_capturedAt_roundTripsPrecisely() throws {
        let (enc, dec) = codec()
        // Pick a time with non-zero milliseconds to prove sub-second
        // precision survives the round trip.
        let original = sampleMarker(
            capturedAt: Date(timeIntervalSince1970: 1_734_000_000.457)
        )

        let data = try enc.encode(original)
        let decoded = try dec.decode(ContinuationMarker.self, from: data)

        let delta = abs(decoded.capturedAt.timeIntervalSince(original.capturedAt))
        XCTAssertLessThan(delta, 0.002, "capturedAt must round-trip to millisecond precision")
    }

    // MARK: Supporting-type regression tests

    func test_toolCallRecordSerialized_inFlightCall_roundTrips() throws {
        let (enc, dec) = codec()
        let inflight = ToolCallRecordSerialized(
            toolName: "read_document",
            argsJSON: "{}",
            resultJSON: nil,
            completedAt: nil
        )
        XCTAssertFalse(inflight.isComplete)

        let data = try enc.encode(inflight)
        let decoded = try dec.decode(ToolCallRecordSerialized.self, from: data)
        XCTAssertEqual(decoded, inflight)
        XCTAssertFalse(decoded.isComplete)
    }

    func test_toolCallRecordSerialized_completedCall_isComplete() {
        let done = ToolCallRecordSerialized(
            toolName: "search_files",
            argsJSON: "{}",
            resultJSON: "{}",
            completedAt: Date()
        )
        XCTAssertTrue(done.isComplete)
    }

    func test_handoffStage_rawValuesAreStable() {
        // The raw-value strings are persisted in audit logs — any
        // change here is a wire-format break.  Pin them explicitly.
        XCTAssertEqual(HandoffStage.writingMarker.rawValue, "writingMarker")
        XCTAssertEqual(HandoffStage.postingSilentNotification.rawValue, "postingSilentNotification")
        XCTAssertEqual(HandoffStage.mainAppWake.rawValue, "mainAppWake")
        XCTAssertEqual(HandoffStage.engineReconstruction.rawValue, "engineReconstruction")
        XCTAssertEqual(HandoffStage.resumingGemini.rawValue, "resumingGemini")
        XCTAssertEqual(HandoffStage.allCases.count, 5)
    }
}
