//
//  SearchResultEntityTests.swift
//  AIAgentCore — Entities module tests (Phase 2 P2.2)
//
//  Covers the Codable round-trip, identity-based Hashable, and the
//  platform-neutral display projection on ``SearchResultEntity``.
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class SearchResultEntityTests: XCTestCase {

    // MARK: Helpers

    /// Build a sample entity with whole-second timestamps so JSON ISO
    /// round-trips are strictly equal.
    private func makeEntity(
        id: UUID = UUID(),
        sessionID: UUID = UUID(),
        filename: String = "resume.pdf",
        snippet: String? = "Senior Engineer — 2018-present",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> SearchResultEntity {
        SearchResultEntity(
            id: id,
            path: "/Users/test/Documents/\(filename)",
            filename: filename,
            snippetPreview: snippet,
            sessionID: sessionID,
            capturedAt: capturedAt
        )
    }

    // MARK: Codable round-trip

    func test_codableRoundTrip() throws {
        let original = makeEntity()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SearchResultEntity.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.path, original.path)
        XCTAssertEqual(decoded.filename, original.filename)
        XCTAssertEqual(decoded.snippetPreview, original.snippetPreview)
        XCTAssertEqual(decoded.sessionID, original.sessionID)
        XCTAssertEqual(decoded.capturedAt, original.capturedAt)
    }

    func test_codableRoundTrip_nilSnippet() throws {
        let original = makeEntity(snippet: nil)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SearchResultEntity.self, from: data)
        XCTAssertNil(decoded.snippetPreview)
    }

    // MARK: Hashable — identity-based

    func test_hashable_identityBasedOnUUID() {
        let sharedID = UUID()
        let first = makeEntity(id: sharedID, filename: "a.pdf")
        let second = SearchResultEntity(
            id: sharedID,
            path: "/different/path.pdf",
            filename: "different.pdf",
            snippetPreview: "different snippet",
            sessionID: UUID(),
            capturedAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
        // Same UUID ⇒ equal, regardless of payload differences.
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.hashValue, second.hashValue)

        // Different UUID ⇒ not equal.
        let third = makeEntity(id: UUID(), filename: "a.pdf")
        XCTAssertNotEqual(first, third)
    }

    // MARK: agentDisplay

    func test_displayRepresentation_titleFromFilename() {
        let entity = makeEntity(filename: "taxes-2024.pdf")
        let display = entity.agentDisplay
        XCTAssertEqual(display.title, "taxes-2024.pdf")
        XCTAssertEqual(display.subtitle, entity.path)
        XCTAssertEqual(display.iconName, "doc.text.magnifyingglass")
    }
}
