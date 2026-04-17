//
//  LastResortFallbackTests.swift
//  AIAgentCoreTests — Errors module tests
//
//  Verify the emergency marker write + foreground sweep round-trip.
//  Each test uses a unique UserDefaults suite name so parallel /
//  repeated runs never leak state across cases.
//

import XCTest
@testable import AIAgentCore

final class LastResortFallbackTests: XCTestCase {

    // MARK: - Setup

    private var suiteName: String!

    override func setUp() {
        super.setUp()
        // Unique per test invocation — avoids state bleed across runs.
        suiteName = "test.LastResortFallback.\(UUID().uuidString)"
    }

    override func tearDown() {
        // Best-effort cleanup; defaults vanish with the process anyway.
        if let name = suiteName {
            UserDefaults().removePersistentDomain(forName: name)
        }
        suiteName = nil
        super.tearDown()
    }

    // MARK: - emergencyHandle writes

    func test_emergencyHandle_writesMarker() {
        let sessionID = UUID()
        let error = NSError(
            domain: "TestDomain",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "catastrophic failure"]
        )

        _ = LastResortFallback.emergencyHandle(
            error, sessionID: sessionID, appGroupIdentifier: suiteName
        )

        let defaults = UserDefaults(suiteName: suiteName)!
        let raw = defaults.string(forKey: LastResortFallback.markerListKey)
        XCTAssertNotNil(raw, "marker list must be written to UserDefaults")
        XCTAssertTrue(raw!.contains(LastResortFallback.linePrefix))
        XCTAssertTrue(raw!.contains(sessionID.uuidString))
        XCTAssertTrue(raw!.contains("catastrophic failure"))
    }

    // MARK: - emergencyHandle dialog

    func test_emergencyHandle_returnsGenericDialog() {
        let dialog = LastResortFallback.emergencyHandle(
            NSError(domain: "d", code: 1),
            sessionID: UUID(),
            appGroupIdentifier: suiteName
        )
        XCTAssertEqual(dialog, "Something went wrong. Open AI Agent to continue.")
    }

    // MARK: - checkAndClearStaleMarkers round-trip

    func test_checkStaleMarkers_returnsWritten() {
        let sessionA = UUID()
        let sessionB = UUID()

        _ = LastResortFallback.emergencyHandle(
            NSError(domain: "A", code: 1, userInfo: [NSLocalizedDescriptionKey: "error A"]),
            sessionID: sessionA,
            appGroupIdentifier: suiteName
        )
        _ = LastResortFallback.emergencyHandle(
            NSError(domain: "B", code: 2, userInfo: [NSLocalizedDescriptionKey: "error B"]),
            sessionID: sessionB,
            appGroupIdentifier: suiteName
        )

        let markers = LastResortFallback.checkAndClearStaleMarkers(
            appGroupIdentifier: suiteName
        )
        XCTAssertEqual(markers.count, 2)
        XCTAssertEqual(markers[0].sessionID, sessionA)
        XCTAssertEqual(markers[0].errorDescription, "error A")
        XCTAssertEqual(markers[1].sessionID, sessionB)
        XCTAssertEqual(markers[1].errorDescription, "error B")
    }

    func test_checkStaleMarkers_clearsAfterRead() {
        _ = LastResortFallback.emergencyHandle(
            NSError(domain: "X", code: 0),
            sessionID: UUID(),
            appGroupIdentifier: suiteName
        )
        let firstRead = LastResortFallback.checkAndClearStaleMarkers(appGroupIdentifier: suiteName)
        XCTAssertEqual(firstRead.count, 1)

        let secondRead = LastResortFallback.checkAndClearStaleMarkers(appGroupIdentifier: suiteName)
        XCTAssertTrue(secondRead.isEmpty, "second read must see no markers")
    }

    // MARK: - Edge cases

    func test_checkStaleMarkers_emptyStore_returnsEmpty() {
        let markers = LastResortFallback.checkAndClearStaleMarkers(appGroupIdentifier: suiteName)
        XCTAssertTrue(markers.isEmpty)
    }

    func test_parseLine_preservesSpecialCharacters() {
        // Pipe and newline in the error description must survive the
        // escape/unescape round-trip.
        let sessionID = UUID()
        let trickyMessage = "pipes |and| newlines\nhere"
        _ = LastResortFallback.emergencyHandle(
            NSError(domain: "x", code: 0, userInfo: [NSLocalizedDescriptionKey: trickyMessage]),
            sessionID: sessionID,
            appGroupIdentifier: suiteName
        )

        let markers = LastResortFallback.checkAndClearStaleMarkers(appGroupIdentifier: suiteName)
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers.first?.errorDescription, trickyMessage)
        XCTAssertEqual(markers.first?.sessionID, sessionID)
    }

    func test_parseLine_unparseable_returnsNil() {
        XCTAssertNil(LastResortFallback.parse(line: "garbage"))
        XCTAssertNil(LastResortFallback.parse(line: "wrong_prefix|\(UUID().uuidString)|msg|2026-04-16T00:00:00Z"))
        XCTAssertNil(LastResortFallback.parse(line: "last_resort_error|not-a-uuid|msg|2026-04-16T00:00:00Z"))
    }

    func test_multipleMarkers_inWriteOrder() {
        let ids = (0..<5).map { _ in UUID() }
        for (i, id) in ids.enumerated() {
            _ = LastResortFallback.emergencyHandle(
                NSError(domain: "d", code: i, userInfo: [NSLocalizedDescriptionKey: "msg \(i)"]),
                sessionID: id,
                appGroupIdentifier: suiteName
            )
        }
        let markers = LastResortFallback.checkAndClearStaleMarkers(appGroupIdentifier: suiteName)
        XCTAssertEqual(markers.map(\.sessionID), ids)
    }
}
