//
//  AgentEventTests.swift
//  AIAgentCore — Progress module tests (Wave 1 Agent A)
//
//  Covers the 10-case AgentEvent taxonomy — Codable round-trip and
//  flush-policy classification.
//

import XCTest
@testable import AIAgentCore

final class AgentEventTests: XCTestCase {

    // MARK: Round-trip helpers

    private func roundTrip(_ event: AgentEvent,
                           file: StaticString = #filePath,
                           line: UInt = #line) throws -> AgentEvent {
        let encoder = JSONEncoder()
        let data = try encoder.encode(event)
        let decoder = JSONDecoder()
        return try decoder.decode(AgentEvent.self, from: data)
    }

    // MARK: Codable round-trips

    func test_allVariants_codableRoundTrip() throws {
        // .routed
        let routed = AgentEvent.routed(schema: .filesSearch, originalText: "find my resume")
        let routedOut = try roundTrip(routed)
        if case .routed(let schema, let text) = routedOut {
            XCTAssertEqual(schema, .filesSearch)
            XCTAssertEqual(text, "find my resume")
        } else { XCTFail("wrong variant for .routed") }

        // .thinking
        let thinkingOut = try roundTrip(.thinking)
        if case .thinking = thinkingOut { /* ok */ } else { XCTFail("wrong variant for .thinking") }

        // .toolStart
        let toolStartOut = try roundTrip(.toolStart(name: "search_files", humanStatus: "Finding files…"))
        if case .toolStart(let name, let status) = toolStartOut {
            XCTAssertEqual(name, "search_files")
            XCTAssertEqual(status, "Finding files…")
        } else { XCTFail("wrong variant for .toolStart") }

        // .toolProgress
        let toolProgressOut = try roundTrip(.toolProgress(name: "search_files", detail: "scanned 10 of 42"))
        if case .toolProgress(let name, let detail) = toolProgressOut {
            XCTAssertEqual(name, "search_files")
            XCTAssertEqual(detail, "scanned 10 of 42")
        } else { XCTFail("wrong variant for .toolProgress") }

        // .toolEnd
        let toolEndOut = try roundTrip(.toolEnd(name: "search_files", summary: "Found 3 matches"))
        if case .toolEnd(let name, let summary) = toolEndOut {
            XCTAssertEqual(name, "search_files")
            XCTAssertEqual(summary, "Found 3 matches")
        } else { XCTFail("wrong variant for .toolEnd") }

        // .textDelta
        let textDeltaOut = try roundTrip(.textDelta("hello "))
        if case .textDelta(let s) = textDeltaOut {
            XCTAssertEqual(s, "hello ")
        } else { XCTFail("wrong variant for .textDelta") }

        // .permissionNeeded (bridge)
        let reason = PermissionReasonBridge(
            tool: "open_file",
            action: "Open",
            purpose: "So I can read the document's contents for you.",
            consequence: "If denied, I can't read the file.",
            tier: .t2
        )
        let permOut = try roundTrip(.permissionNeeded(reason))
        if case .permissionNeeded(let r) = permOut {
            XCTAssertEqual(r.tool, "open_file")
            XCTAssertEqual(r.action, "Open")
        } else { XCTFail("wrong variant for .permissionNeeded") }

        // .error (placeholder)
        let errOut = try roundTrip(.error(PlaceholderAgentError(code: "networkUnreachable", message: "offline")))
        if case .error(let e) = errOut {
            XCTAssertEqual(e.code, "networkUnreachable")
            XCTAssertEqual(e.message, "offline")
        } else { XCTFail("wrong variant for .error") }

        // .complete
        let completeOut = try roundTrip(.complete(finalText: "All done."))
        if case .complete(let text) = completeOut {
            XCTAssertEqual(text, "All done.")
        } else { XCTFail("wrong variant for .complete") }

        // .cancelled
        let cancelledOut = try roundTrip(.cancelled(reason: .timeout))
        if case .cancelled(let reason) = cancelledOut {
            XCTAssertEqual(reason, .timeout)
        } else { XCTFail("wrong variant for .cancelled") }
    }

    // MARK: Schema coverage

    func test_routingSchema_allCasesCovered() throws {
        let cases: [RoutingSchema] = RoutingSchema.allCases
        XCTAssertEqual(Set(cases), [.filesSearch, .browserSearch, .notesCreate, .filesOpenFile, .custom])
        // Each case round-trips through the .routed event without loss.
        for schema in cases {
            let out = try roundTrip(.routed(schema: schema, originalText: "q"))
            guard case .routed(let s, _) = out else {
                XCTFail("expected .routed for \(schema)"); continue
            }
            XCTAssertEqual(s, schema)
        }
    }

    // MARK: Flush policy

    func test_flushPolicy_onlyTextDeltaIsCoalesced() {
        XCTAssertFalse(AgentEvent.textDelta("x").requiresImmediateFlush)
        // Everything else flushes immediately.
        let reason = PermissionReasonBridge(
            tool: "t", action: "Act",
            purpose: "So we can do the thing the user requested correctly.",
            consequence: "The user loses the ability to proceed.",
            tier: .t2
        )
        let immediates: [AgentEvent] = [
            .routed(schema: .custom, originalText: ""),
            .thinking,
            .toolStart(name: "t", humanStatus: "go"),
            .toolProgress(name: "t", detail: "d"),
            .toolEnd(name: "t", summary: "s"),
            .permissionNeeded(reason),
            .error(PlaceholderAgentError(code: "x")),
            .complete(finalText: "fin"),
            .cancelled(reason: .userCancelledViaSiri),
        ]
        for event in immediates {
            XCTAssertTrue(event.requiresImmediateFlush, "expected immediate flush for \(event.tag)")
        }
    }
}
