//
//  AgentErrorTests.swift
//  AIAgentCoreTests — Errors module tests
//
//  Exercise the 12-variant canonical taxonomy: errorID stability,
//  category mapping, and Codable round-trip of every variant.
//

import XCTest
@testable import AIAgentCore

final class AgentErrorTests: XCTestCase {

    // MARK: - Stable errorID

    func test_errorID_stableAcrossAccesses() {
        let error: AgentError = .toolInternalError(tool: "search_files", underlying: "EIO")
        let first = error.errorID
        let second = error.errorID
        XCTAssertEqual(first, second, "errorID must be stable across repeated accesses for the same instance")
    }

    func test_errorID_stableAcrossVariantsWithSamePayload() {
        // Two structurally identical values should share an errorID (see
        // AgentError.swift — stable derivation is intentional).
        let a: AgentError = .permissionDenied(tool: "read_file", resource: "folder:/tmp")
        let b: AgentError = .permissionDenied(tool: "read_file", resource: "folder:/tmp")
        XCTAssertEqual(a.errorID, b.errorID)
    }

    func test_errorID_differsAcrossDifferentPayloads() {
        let a: AgentError = .toolTimeout(tool: "search_files")
        let b: AgentError = .toolTimeout(tool: "read_file")
        XCTAssertNotEqual(a.errorID, b.errorID)
    }

    // MARK: - Category mapping

    func test_category_mapsCorrectly() {
        let cases: [(AgentError, ErrorCategory)] = [
            (.networkUnreachable, .network),
            (.apiQuotaExceeded, .api),
            (.apiKeyMissing, .api),
            (.apiAuthFailed, .api),
            (.llmRefused(reason: "x"), .llm),
            (.toolInternalError(tool: "t", underlying: "u"), .tool),
            (.toolTimeout(tool: "t"), .tool),
            (.permissionDenied(tool: "t", resource: "r"), .permission),
            (.permissionBypassAttempt(tool: "t", callSite: "f:1"), .permission),
            (.siriCeilingReached(partialState: .empty), .timeout),
            (.handoffFailed(at: .writingMarker), .network),
            (.userCancelled(via: .siriStopCommand), .userAction),
        ]
        for (error, expected) in cases {
            XCTAssertEqual(error.category, expected, "wrong category for \(error.code)")
        }
    }

    // MARK: - Code / message surface (Progress-module bridge)

    func test_code_uniquePerVariant() {
        let variants = Self.allVariants()
        let codes = Set(variants.map(\.code))
        XCTAssertEqual(codes.count, variants.count, "each variant must have a unique code string")
    }

    func test_message_nonEmptyForEveryVariant() {
        for v in Self.allVariants() {
            XCTAssertFalse(v.message.isEmpty, "message must never be empty for \(v.code)")
        }
    }

    // MARK: - Codable round-trip

    func test_codableRoundTrip_allVariants() throws {
        for original in Self.allVariants() {
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(AgentError.self, from: data)
            XCTAssertEqual(original, decoded, "round-trip failed for \(original.code)")
        }
    }

    func test_codableRoundTrip_preservesErrorID() throws {
        let original: AgentError = .toolInternalError(tool: "read_file", underlying: "ENOENT")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AgentError.self, from: data)
        XCTAssertEqual(original.errorID, decoded.errorID)
    }

    // MARK: - Helpers

    /// One value per canonical variant — kept in sync with the 12 cases.
    static func allVariants() -> [AgentError] {
        [
            .networkUnreachable,
            .apiQuotaExceeded,
            .apiKeyMissing,
            .apiAuthFailed,
            .llmRefused(reason: "unsafe content"),
            .toolInternalError(tool: "search_files", underlying: "EIO"),
            .toolTimeout(tool: "read_file"),
            .permissionDenied(tool: "write_file", resource: "folder:/tmp"),
            .permissionBypassAttempt(tool: "write_file", callSite: "Executor.swift:42"),
            .siriCeilingReached(partialState: PartialState(
                responseText: "Found 3 files",
                activeToolName: "search_files",
                activeToolSummary: "searching…",
                toolResultsCollected: 1,
                lastCompletedAction: "Found 3 candidate files"
            )),
            .handoffFailed(at: .postingSilentNotification),
            .userCancelled(via: .liveActivityButton),
        ]
    }
}
