// ToolAllowlistTests.swift
// Tests for AIAgentCore/Security/ToolAllowlist.swift — Phase 2 P2.5.

import XCTest
@testable import AIAgentCore

final class ToolAllowlistTests: XCTestCase {

    // MARK: - Defaults

    func test_default_allToolsEnabled() {
        let allowlist = ToolAllowlist.default
        for tool in ToolAllowlist.knownTools {
            XCTAssertTrue(
                allowlist.isEnabled(tool),
                "Default allowlist should have \(tool) enabled"
            )
        }
    }

    func test_knownTools_hasExactly12() {
        XCTAssertEqual(ToolAllowlist.knownTools.count, 12)
        // And no dupes.
        XCTAssertEqual(Set(ToolAllowlist.knownTools).count, 12)
    }

    func test_knownTools_matchesSpecEnum() {
        // Spec §7.2 enum: search_files, read_document, browse_web,
        // read_screen, apply_ops, open_item, create_dir, gen_image,
        // manage_notes, metadata, plan_ops, planner.
        let expected: Set<String> = [
            "search_files", "read_document", "browse_web", "read_screen",
            "apply_ops", "open_item", "create_dir", "gen_image",
            "manage_notes", "metadata", "plan_ops", "planner"
        ]
        XCTAssertEqual(Set(ToolAllowlist.knownTools), expected)
    }

    // MARK: - isEnabled permissive default

    func test_isEnabled_unknownTool_returnsTrue() {
        // Permissive default — the broker is the enforcement point.
        // A future tool name not yet in `knownTools` must not be
        // accidentally blocked.
        let allowlist = ToolAllowlist.default
        XCTAssertTrue(allowlist.isEnabled("a_brand_new_tool"))
        XCTAssertTrue(allowlist.isEnabled(""))
    }

    // MARK: - setEnabled

    func test_setEnabled_preservesOthers() {
        let before = ToolAllowlist.default
        let after = before.setEnabled("apply_ops", false)

        XCTAssertFalse(after.isEnabled("apply_ops"))
        // Every other known tool should still be enabled.
        for tool in ToolAllowlist.knownTools where tool != "apply_ops" {
            XCTAssertTrue(
                after.isEnabled(tool),
                "Disabling apply_ops should not affect \(tool)"
            )
        }
    }

    func test_setEnabled_updatesTimestamp() {
        let before = ToolAllowlist.default
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let after = before.setEnabled("apply_ops", false, now: now)
        XCTAssertEqual(after.updatedAt, now)
        XCTAssertNotEqual(after.updatedAt, before.updatedAt)
    }

    func test_setEnabled_reEnable_roundTrips() {
        let disabled = ToolAllowlist.default.setEnabled("apply_ops", false)
        let reEnabled = disabled.setEnabled("apply_ops", true)
        XCTAssertTrue(reEnabled.isEnabled("apply_ops"))
    }

    func test_setEnabled_returnsNewInstance() {
        // Value type — original must be unchanged.
        let original = ToolAllowlist.default
        _ = original.setEnabled("apply_ops", false)
        XCTAssertTrue(original.isEnabled("apply_ops"))
    }

    // MARK: - Codable

    func test_codableRoundTrip() throws {
        // Use a whole-second timestamp so ISO-8601 encoding (no
        // fractional seconds) round-trips exactly.
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let original = ToolAllowlist.default
            .setEnabled("apply_ops", false, now: fixedDate)
            .setEnabled("read_screen", false, now: fixedDate)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(original)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ToolAllowlist.self, from: data)

        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.isEnabled("apply_ops"))
        XCTAssertFalse(decoded.isEnabled("read_screen"))
        XCTAssertTrue(decoded.isEnabled("browse_web"))
    }

    func test_codable_preservesVersion() throws {
        let custom = ToolAllowlist(
            version: 99,
            perToolEnabled: ["apply_ops": false],
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(custom)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ToolAllowlist.self, from: data)
        XCTAssertEqual(decoded.version, 99)
    }

    // MARK: - Equatable

    func test_equatable_sameContents_areEqual() {
        let a = ToolAllowlist(
            version: 1,
            perToolEnabled: ["apply_ops": true],
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        let b = ToolAllowlist(
            version: 1,
            perToolEnabled: ["apply_ops": true],
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        XCTAssertEqual(a, b)
    }

    func test_equatable_differentStates_areUnequal() {
        let a = ToolAllowlist.default
        let b = a.setEnabled("apply_ops", false)
        XCTAssertNotEqual(a, b)
    }
}
