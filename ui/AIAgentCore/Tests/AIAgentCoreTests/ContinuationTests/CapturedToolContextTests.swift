//
//  CapturedToolContextTests.swift
//  AIAgentCoreTests — Continuation module (Wave 1 Agent D)
//
//  Round-trip + field-preservation coverage for the permission-gated
//  resume payload (spec §6.4).
//

import XCTest
@testable import AIAgentCore

final class CapturedToolContextTests: XCTestCase {

    private func codec() -> (JSONEncoder, JSONDecoder) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return (enc, dec)
    }

    private func sampleContext(
        grantsHeldIDs: [UUID] = [UUID()],
        argsJSON: String = #"{"query":"resume","folder":"/Documents"}"#
    ) -> CapturedToolContext {
        CapturedToolContext(
            sessionID: UUID(),
            blockedToolName: "search_files",
            blockedToolArgsJSON: argsJSON,
            historyAtBlock: [
                .init(role: "user",
                      content: "Find my resume",
                      timestamp: Date(timeIntervalSince1970: 1_734_000_000.0))
            ],
            toolsCalledSoFar: [
                .init(toolName: "list_folder",
                      argsJSON: #"{"path":"/"}"#,
                      resultJSON: #"{"entries":["Documents"]}"#,
                      completedAt: Date(timeIntervalSince1970: 1_734_000_001.0))
            ],
            grantsHeldIDs: grantsHeldIDs,
            partialResponseText: "Let me check…",
            capturedAt: Date(timeIntervalSince1970: 1_734_000_002.321),
            reasonRequestedID: UUID()
        )
    }

    // MARK: Tests

    func test_codableRoundTrip_fullFields() throws {
        let (enc, dec) = codec()
        let original = sampleContext()

        let data = try enc.encode(original)
        let decoded = try dec.decode(CapturedToolContext.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.sessionID, original.sessionID)
        XCTAssertEqual(decoded.blockedToolName, original.blockedToolName)
        XCTAssertEqual(decoded.blockedToolArgsJSON, original.blockedToolArgsJSON)
        XCTAssertEqual(decoded.historyAtBlock, original.historyAtBlock)
        XCTAssertEqual(decoded.toolsCalledSoFar, original.toolsCalledSoFar)
        XCTAssertEqual(decoded.grantsHeldIDs, original.grantsHeldIDs)
        XCTAssertEqual(decoded.partialResponseText, original.partialResponseText)
        XCTAssertEqual(decoded.reasonRequestedID, original.reasonRequestedID)
        // Full value equality — confirms Hashable synthesis is coherent.
        XCTAssertEqual(decoded, original)
    }

    func test_blockedToolArgsJSON_roundTrips() throws {
        let (enc, dec) = codec()

        // Empty object — legal for zero-arg tools.
        let empty = sampleContext(argsJSON: "{}")
        let emptyData = try enc.encode(empty)
        let emptyDecoded = try dec.decode(CapturedToolContext.self, from: emptyData)
        XCTAssertEqual(emptyDecoded.blockedToolArgsJSON, "{}")

        // Non-trivial JSON with quotes, nested structure, unicode.
        let nontrivial = sampleContext(
            argsJSON: #"{"query":"résumé","flags":{"recursive":true,"maxDepth":3},"exts":[".pdf",".docx"]}"#
        )
        let data = try enc.encode(nontrivial)
        let decoded = try dec.decode(CapturedToolContext.self, from: data)
        XCTAssertEqual(decoded.blockedToolArgsJSON, nontrivial.blockedToolArgsJSON)

        // Confirm the raw string is still parseable as JSON after the
        // round trip (no over-escaping).
        let reparsed = try JSONSerialization.jsonObject(
            with: Data(decoded.blockedToolArgsJSON.utf8)
        ) as? [String: Any]
        XCTAssertNotNil(reparsed)
        XCTAssertEqual(reparsed?["query"] as? String, "résumé")
    }

    func test_multipleGrantsHeldIDs_preserved() throws {
        let (enc, dec) = codec()
        let ids: [UUID] = (0..<5).map { _ in UUID() }
        let original = sampleContext(grantsHeldIDs: ids)

        let data = try enc.encode(original)
        let decoded = try dec.decode(CapturedToolContext.self, from: data)

        XCTAssertEqual(decoded.grantsHeldIDs.count, 5)
        XCTAssertEqual(decoded.grantsHeldIDs, ids, "order must be preserved")
    }

    func test_emptyGrantsHeldIDs_handled() throws {
        let (enc, dec) = codec()
        let original = sampleContext(grantsHeldIDs: [])

        let data = try enc.encode(original)
        let decoded = try dec.decode(CapturedToolContext.self, from: data)

        XCTAssertTrue(decoded.grantsHeldIDs.isEmpty)
    }

    func test_reasonRequestedID_linksBackToPrompt() {
        // The resume path verifies a new grant satisfies the *same*
        // prompt by cross-referencing this ID.  Make sure the value
        // the caller passes is the value the resumer reads.
        let reasonID = UUID()
        let ctx = CapturedToolContext(
            sessionID: UUID(),
            blockedToolName: "read_document",
            blockedToolArgsJSON: "{}",
            historyAtBlock: [],
            toolsCalledSoFar: [],
            grantsHeldIDs: [],
            partialResponseText: "",
            capturedAt: Date(),
            reasonRequestedID: reasonID
        )
        XCTAssertEqual(ctx.reasonRequestedID, reasonID)
    }
}
