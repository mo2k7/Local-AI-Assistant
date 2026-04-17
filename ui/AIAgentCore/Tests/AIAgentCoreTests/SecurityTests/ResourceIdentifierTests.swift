// ResourceIdentifierTests.swift
// Tests for AIAgentCore/Security/ResourceIdentifier.swift

import XCTest
@testable import AIAgentCore

final class ResourceIdentifierTests: XCTestCase {

    // MARK: - displayString

    func test_displayString_folder_pretty() {
        XCTAssertEqual(
            ResourceIdentifier.folder("/Users/me/Documents").displayString,
            "folder Documents"
        )
    }

    func test_displayString_filePath_usesLastComponent() {
        XCTAssertEqual(
            ResourceIdentifier.filePath("/tmp/Users/me/resume.pdf").displayString,
            "resume.pdf"
        )
    }

    func test_displayString_domain() {
        XCTAssertEqual(
            ResourceIdentifier.domain("example.com").displayString,
            "example.com"
        )
    }

    func test_displayString_note() {
        XCTAssertEqual(
            ResourceIdentifier.note(id: "abc-123").displayString,
            "note abc-123"
        )
    }

    func test_displayString_composite() {
        let composite = ResourceIdentifier.composite([
            .filePath("/a.txt"),
            .filePath("/b.txt"),
            .folder("/c")
        ])
        XCTAssertEqual(composite.displayString, "3 resources")
    }

    func test_displayString_calendarEvent_and_contact() {
        XCTAssertEqual(
            ResourceIdentifier.calendarEvent(id: "cal-42").displayString,
            "calendar event cal-42"
        )
        XCTAssertEqual(
            ResourceIdentifier.contact(id: "con-7").displayString,
            "contact con-7"
        )
    }

    func test_displayString_planID() {
        let uuid = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        XCTAssertEqual(
            ResourceIdentifier.planID(uuid).displayString,
            "plan 12345678"
        )
    }

    // MARK: - Codable round-trips

    func test_codableRoundTrip_allVariants() throws {
        let cases: [ResourceIdentifier] = [
            .filePath("/tmp/a.txt"),
            .folder("/Users/me/Docs"),
            .domain("example.com"),
            .note(id: "note-id"),
            .calendarEvent(id: "cal-id"),
            .contact(id: "con-id"),
            .planID(UUID()),
        ]
        for c in cases {
            let data = try JSONEncoder().encode(c)
            let decoded = try JSONDecoder().decode(ResourceIdentifier.self, from: data)
            XCTAssertEqual(decoded, c, "roundtrip failed for \(c)")
        }
    }

    func test_composite_nestedCodable() throws {
        let nested = ResourceIdentifier.composite([
            .filePath("/a.txt"),
            .folder("/Users/b"),
            .composite([
                .domain("example.com"),
                .note(id: "nested-note")
            ])
        ])
        let data = try JSONEncoder().encode(nested)
        let decoded = try JSONDecoder().decode(ResourceIdentifier.self, from: data)
        XCTAssertEqual(decoded, nested)
    }

    // MARK: - Equality & hashing

    func test_equalityRespectsCaseAndValue() {
        XCTAssertEqual(ResourceIdentifier.filePath("/a"), ResourceIdentifier.filePath("/a"))
        XCTAssertNotEqual(ResourceIdentifier.filePath("/a"), ResourceIdentifier.folder("/a"))
        XCTAssertNotEqual(ResourceIdentifier.filePath("/a"), ResourceIdentifier.filePath("/b"))
    }

    func test_hashable() {
        let set: Set<ResourceIdentifier> = [
            .filePath("/a"),
            .filePath("/a"),
            .folder("/a")
        ]
        XCTAssertEqual(set.count, 2)
    }

    // MARK: - Lookup key

    func test_lookupKey_distinguishesCaseAndValue() {
        XCTAssertNotEqual(
            ResourceIdentifier.filePath("/a").lookupKey,
            ResourceIdentifier.folder("/a").lookupKey
        )
        XCTAssertEqual(
            ResourceIdentifier.folder("/Users/me").lookupKey,
            ResourceIdentifier.folder("/Users/me").lookupKey
        )
    }

    func test_lookupKey_compositeOrderingStable() {
        let a = ResourceIdentifier.composite([.filePath("/x"), .filePath("/y")])
        let b = ResourceIdentifier.composite([.filePath("/y"), .filePath("/x")])
        XCTAssertEqual(a.lookupKey, b.lookupKey, "composite lookup key must be order-independent")
    }
}
