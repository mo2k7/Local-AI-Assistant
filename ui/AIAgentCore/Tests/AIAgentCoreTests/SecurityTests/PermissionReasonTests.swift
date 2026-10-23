// PermissionReasonTests.swift
// Tests for AIAgentCore/Security/PermissionReason.swift

import XCTest
@testable import AIAgentCore

final class PermissionReasonTests: XCTestCase {

    private func validPurpose(length: Int = 40) -> String {
        String(repeating: "a", count: length)
    }

    private func validConsequence(length: Int = 30) -> String {
        String(repeating: "b", count: length)
    }

    func test_init_acceptsValidInputs() throws {
        let reason = try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/tmp/foo.txt"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )
        XCTAssertEqual(reason.tool, "apply_ops")
        XCTAssertEqual(reason.action, "Delete")
        XCTAssertEqual(reason.tier, .t2)
        XCTAssertEqual(reason.scope, .single)
    }

    func test_init_rejectsShortPurpose() {
        let shortPurpose = String(repeating: "x", count: 19) // 19 chars
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: shortPurpose,
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.purposeLength(let n) = err else {
                return XCTFail("Expected purposeLength, got \(err)")
            }
            XCTAssertEqual(n, 19)
        }
    }

    func test_init_rejectsLongPurpose() {
        let longPurpose = String(repeating: "x", count: 501) // 501 chars
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: longPurpose,
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.purposeLength(let n) = err else {
                return XCTFail("Expected purposeLength, got \(err)")
            }
            XCTAssertEqual(n, 501)
        }
    }

    func test_init_rejectsShortConsequence() {
        let shortConsequence = String(repeating: "y", count: 9) // 9 chars
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: shortConsequence,
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.consequenceLength(let n) = err else {
                return XCTFail("Expected consequenceLength, got \(err)")
            }
            XCTAssertEqual(n, 9)
        }
    }

    func test_init_rejectsLongConsequence() {
        let longConsequence = String(repeating: "y", count: 301) // 301 chars
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: longConsequence,
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.consequenceLength = err else {
                return XCTFail("Expected consequenceLength, got \(err)")
            }
        }
    }

    func test_init_rejectsBlankAction() {
        // "Hi" is only 2 chars — below the 3-char minimum
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: "Hi",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.actionLength(let n) = err else {
                return XCTFail("Expected actionLength, got \(err)")
            }
            XCTAssertEqual(n, 2)
        }
    }

    func test_init_rejectsTooLongAction() {
        let longAction = String(repeating: "z", count: 41)
        XCTAssertThrowsError(try PermissionReason(
            tool: "apply_ops",
            action: longAction,
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.actionLength = err else {
                return XCTFail("Expected actionLength, got \(err)")
            }
        }
    }

    func test_init_rejectsEmptyTool() {
        XCTAssertThrowsError(try PermissionReason(
            tool: "   ",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .single,
            tier: .t2,
            sessionID: UUID()
        )) { err in
            guard case PermissionReasonError.toolEmpty = err else {
                return XCTFail("Expected toolEmpty, got \(err)")
            }
        }
    }

    func test_init_enforcesScopeDowngradeForT3() throws {
        let reason = try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .remember, // LLM requested remember
            tier: .t3,
            sessionID: UUID()
        )
        XCTAssertEqual(reason.scope, .single, "T3 must force .single scope per §5.6")
    }

    func test_init_enforcesScopeDowngradeForT4() throws {
        let reason = try PermissionReason(
            tool: "apply_ops",
            action: "Delete",
            resource: .filePath("/a"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .resource,
            tier: .t4,
            sessionID: UUID()
        )
        XCTAssertEqual(reason.scope, .single, "T4 must force .single scope per §5.6")
    }

    func test_init_preservesScopeForT1() throws {
        let reason = try PermissionReason(
            tool: "manage_notes",
            action: "Create",
            resource: .domain("openai.com"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .remember,
            tier: .t1,
            sessionID: UUID()
        )
        XCTAssertEqual(reason.scope, .remember)
    }

    func test_codableRoundTrip() throws {
        let original = try PermissionReason(
            tool: "read_document",
            action: "Read",
            resource: .filePath("/Users/me/resume.pdf"),
            purpose: validPurpose(length: 60),
            consequence: validConsequence(length: 40),
            scope: .session,
            tier: .t2,
            sessionID: UUID()
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PermissionReason.self, from: encoded)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.tool, original.tool)
        XCTAssertEqual(decoded.action, original.action)
        XCTAssertEqual(decoded.resource, original.resource)
        XCTAssertEqual(decoded.purpose, original.purpose)
        XCTAssertEqual(decoded.consequence, original.consequence)
        XCTAssertEqual(decoded.scope, original.scope)
        XCTAssertEqual(decoded.tier, original.tier)
        XCTAssertEqual(decoded.sessionID, original.sessionID)
    }

    func test_conformsToPermissionReasonProtocol() throws {
        let reason = try PermissionReason(
            tool: "search_files",
            action: "Search",
            resource: .folder("/Users/me/Documents"),
            purpose: validPurpose(),
            consequence: validConsequence(),
            scope: .session,
            tier: .t2,
            sessionID: UUID()
        )
        // Erase to protocol; confirms the cross-module contract compiles cleanly.
        let erased: any PermissionReasonProtocol = reason
        XCTAssertEqual(erased.tool, "search_files")
        XCTAssertEqual(erased.tier, .t2)
    }
}
