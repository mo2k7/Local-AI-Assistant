//
//  SiriSessionTests.swift
//  AIAgentCore — Progress module tests (Wave 1 Agent A)
//
//  Covers SiriSession + SessionStatus Codable round-trips across all
//  lifecycle states.
//

import XCTest
@testable import AIAgentCore

final class SiriSessionTests: XCTestCase {

    // MARK: Full session round-trip

    func test_session_encodesAndDecodesWithAllFields() throws {
        let id = UUID()
        // Use integer-second dates — JSONEncoder's default ISO8601
        // strategy truncates fractional seconds to whole seconds and
        // would otherwise break strict equality on the tool-result
        // fields.  Sub-second precision isn't semantically meaningful
        // for session state (lastUpdated is at-most-once-per-50ms).
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let last = start.addingTimeInterval(12)
        let reason = PermissionReasonBridge(
            tool: "search_files",
            action: "Read",
            purpose: "So I can index your documents to find the resume you asked about.",
            consequence: "If denied, I cannot find the file and will have to give up.",
            tier: .t2
        )
        let toolResult = ToolCallRecord(
            tool: "search_files",
            summary: "Found 3 matches",
            startedAt: start,
            endedAt: last
        )
        let message = ChatMessage(role: .user, text: "find my resume", timestamp: start)

        let session = SiriSession(
            id: id,
            status: .awaitingPermission(tool: "search_files", resource: "folder:/Users/me/Documents"),
            currentAction: "Waiting for permission…",
            responseText: "I found candidates, but…",
            activeTool: ToolProgress(name: "search_files", humanStatus: "Reading folder"),
            permissionPrompt: reason,
            history: [message],
            toolResults: [toolResult],
            grantedPermissions: [UUID()],
            startedAt: start,
            lastUpdated: last,
            originalQuery: "find my resume"
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(session)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SiriSession.self, from: data)

        XCTAssertEqual(decoded.id, session.id)
        XCTAssertEqual(decoded.status, session.status)
        XCTAssertEqual(decoded.currentAction, session.currentAction)
        XCTAssertEqual(decoded.responseText, session.responseText)
        XCTAssertEqual(decoded.activeTool, session.activeTool)
        XCTAssertEqual(decoded.permissionPrompt, session.permissionPrompt)
        XCTAssertEqual(decoded.history, session.history)
        XCTAssertEqual(decoded.toolResults, session.toolResults)
        XCTAssertEqual(decoded.grantedPermissions, session.grantedPermissions)
        XCTAssertEqual(decoded.startedAt.timeIntervalSince1970,
                       session.startedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(decoded.lastUpdated.timeIntervalSince1970,
                       session.lastUpdated.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(decoded.originalQuery, session.originalQuery)
    }

    // MARK: SessionStatus variants

    func test_sessionStatus_awaitingPermission_codable() throws {
        let status = SessionStatus.awaitingPermission(tool: "open_file", resource: "filePath:/tmp/x.pdf")
        let data = try JSONEncoder().encode(status)
        let out = try JSONDecoder().decode(SessionStatus.self, from: data)
        XCTAssertEqual(out, status)
    }

    func test_sessionStatus_suspended_roundTrip() throws {
        let t = Date(timeIntervalSince1970: 1_700_000_500)
        let status = SessionStatus.suspended(reason: .networkUnreachable, at: t)
        let data = try JSONEncoder().encode(status)
        let out = try JSONDecoder().decode(SessionStatus.self, from: data)
        XCTAssertEqual(out, status)
    }

    func test_sessionStatus_archived_roundTrip() throws {
        let status = SessionStatus.archived(reason: .llmRefused)
        let data = try JSONEncoder().encode(status)
        let out = try JSONDecoder().decode(SessionStatus.self, from: data)
        XCTAssertEqual(out, status)
    }

    func test_sessionStatus_isTerminal_coversEveryCase() {
        XCTAssertFalse(SessionStatus.idle.isTerminal)
        XCTAssertFalse(SessionStatus.executing.isTerminal)
        XCTAssertFalse(SessionStatus.awaitingPermission(tool: "t", resource: "r").isTerminal)
        XCTAssertFalse(SessionStatus.resuming.isTerminal)
        XCTAssertFalse(SessionStatus.suspended(reason: .timeout, at: Date()).isTerminal)
        XCTAssertTrue(SessionStatus.complete.isTerminal)
        XCTAssertTrue(SessionStatus.aborted.isTerminal)
        XCTAssertTrue(SessionStatus.archived(reason: .completed).isTerminal)
    }

    // MARK: SessionSnapshot mirrors the session

    func test_sessionSnapshot_mirrorsSiriSession() {
        let session = SiriSession(
            id: UUID(),
            status: .executing,
            currentAction: "hi",
            responseText: "text",
            lastUpdated: Date(timeIntervalSince1970: 1_700_000_100),
            originalQuery: "q"
        )
        let snap = SessionSnapshot(from: session)
        XCTAssertEqual(snap.id, session.id)
        XCTAssertEqual(snap.status, session.status)
        XCTAssertEqual(snap.currentAction, session.currentAction)
        XCTAssertEqual(snap.responseText, session.responseText)
        XCTAssertEqual(snap.originalQuery, session.originalQuery)
        XCTAssertEqual(snap.lastUpdated.timeIntervalSince1970,
                       session.lastUpdated.timeIntervalSince1970, accuracy: 0.001)
    }
}
