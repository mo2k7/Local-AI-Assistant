//
//  AgentActivityAttributesTests.swift
//  AIAgentCoreTests — LiveActivity module (Wave 1 Agent D)
//
//  Coverage for the Live Activity data contract (spec §4.6):
//
//  * ContentState must be Codable + Hashable (the latter is an
//    ActivityKit requirement — diffing decides when to push new
//    frames).
//  * Factory helpers must produce expected default values.
//  * `ActivityStatus.rawValue` mapping is stable — the values are
//    re-encoded by the system on every activity update.
//
//  These tests do NOT exercise ActivityKit's `Activity.request(...)`
//  — that surface is UI-framework-bound and lives in the Widget
//  target (Wave 3).
//

import XCTest
@testable import AIAgentCore

final class AgentActivityAttributesTests: XCTestCase {

    private func codec() -> (JSONEncoder, JSONDecoder) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return (enc, dec)
    }

    // MARK: ContentState round-trip

    func test_contentState_codableRoundTrip() throws {
        let (enc, dec) = codec()
        let promptID = UUID()
        let original = AgentActivityAttributes.ContentState(
            status: .toolRunning,
            currentAction: "Finding your resume…",
            responseText: "Looking in Documents and Downloads.",
            activeToolName: "search_files",
            activeToolSummary: "Scanning 12 folders",
            needsPermissionPromptID: promptID,
            progressFraction: 0.42
        )

        let data = try enc.encode(original)
        let decoded = try dec.decode(
            AgentActivityAttributes.ContentState.self,
            from: data
        )

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.status, .toolRunning)
        XCTAssertEqual(decoded.currentAction, "Finding your resume…")
        XCTAssertEqual(decoded.responseText, "Looking in Documents and Downloads.")
        XCTAssertEqual(decoded.activeToolName, "search_files")
        XCTAssertEqual(decoded.activeToolSummary, "Scanning 12 folders")
        XCTAssertEqual(decoded.needsPermissionPromptID, promptID)
        XCTAssertEqual(decoded.progressFraction, 0.42)
    }

    func test_contentState_roundTrip_withNilOptionals() throws {
        let (enc, dec) = codec()
        let original = AgentActivityAttributes.ContentState(
            status: .thinking,
            currentAction: "Thinking…",
            responseText: "",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: nil,
            progressFraction: nil
        )

        let data = try enc.encode(original)
        let decoded = try dec.decode(
            AgentActivityAttributes.ContentState.self,
            from: data
        )
        XCTAssertEqual(decoded, original)
        XCTAssertNil(decoded.activeToolName)
        XCTAssertNil(decoded.activeToolSummary)
        XCTAssertNil(decoded.needsPermissionPromptID)
        XCTAssertNil(decoded.progressFraction)
    }

    // MARK: Hashable conformance

    func test_contentState_hashable_equalityWorks() {
        let sharedID = UUID()
        let a = AgentActivityAttributes.ContentState(
            status: .responding,
            currentAction: "Writing response",
            responseText: "Hello",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: sharedID,
            progressFraction: nil
        )
        let b = AgentActivityAttributes.ContentState(
            status: .responding,
            currentAction: "Writing response",
            responseText: "Hello",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: sharedID,
            progressFraction: nil
        )
        // Differs only in status.
        let c = AgentActivityAttributes.ContentState(
            status: .thinking,
            currentAction: "Writing response",
            responseText: "Hello",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: sharedID,
            progressFraction: nil
        )
        // Differs only in progressFraction.
        let d = AgentActivityAttributes.ContentState(
            status: .responding,
            currentAction: "Writing response",
            responseText: "Hello",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionPromptID: sharedID,
            progressFraction: 0.5
        )

        // Equatable
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, d)

        // Hashable coherence
        XCTAssertEqual(a.hashValue, b.hashValue)

        // Set semantics — the Activity framework uses equality to
        // decide whether to push a new frame; confirm distinct states
        // land in distinct set slots.
        let set: Set<AgentActivityAttributes.ContentState> = [a, b, c, d]
        XCTAssertEqual(set.count, 3, "a and b must deduplicate; c and d remain distinct")
    }

    // MARK: Factory helpers

    func test_initial_hasDefaultValues() {
        let state = AgentActivityAttributes.ContentState.initial()

        XCTAssertEqual(state.status, .initializing)
        XCTAssertEqual(state.currentAction, "")
        XCTAssertEqual(state.responseText, "")
        XCTAssertNil(state.activeToolName)
        XCTAssertNil(state.activeToolSummary)
        XCTAssertNil(state.needsPermissionPromptID)
        XCTAssertNil(state.progressFraction)
    }

    func test_factoryFrom_setsAllFields() {
        let promptID = UUID()
        let state = AgentActivityAttributes.ContentState.from(
            sessionStatus: .awaitingPermission,
            currentAction: "Waiting for folder access",
            responseText: "I need to read Documents.",
            activeToolName: "search_files",
            activeToolSummary: "Blocked on permission",
            needsPermissionID: promptID,
            progressFraction: 0.0
        )

        XCTAssertEqual(state.status, .awaitingPermission)
        XCTAssertEqual(state.currentAction, "Waiting for folder access")
        XCTAssertEqual(state.responseText, "I need to read Documents.")
        XCTAssertEqual(state.activeToolName, "search_files")
        XCTAssertEqual(state.activeToolSummary, "Blocked on permission")
        XCTAssertEqual(state.needsPermissionPromptID, promptID)
        XCTAssertEqual(state.progressFraction, 0.0)
    }

    func test_factoryFrom_progressFractionDefaultsToNil() {
        let state = AgentActivityAttributes.ContentState.from(
            sessionStatus: .thinking,
            currentAction: "",
            responseText: "",
            activeToolName: nil,
            activeToolSummary: nil,
            needsPermissionID: nil
        )
        XCTAssertNil(state.progressFraction)
    }

    // MARK: ActivityStatus raw value stability

    func test_activityStatus_allCasesRawString() {
        // Raw values are persisted by the ActivityKit framework on
        // every update.  Any drift here is a wire-format break.
        let expected: [(ActivityStatus, String)] = [
            (.initializing, "initializing"),
            (.thinking, "thinking"),
            (.toolRunning, "toolRunning"),
            (.awaitingPermission, "awaitingPermission"),
            (.responding, "responding"),
            (.complete, "complete"),
            (.cancelled, "cancelled"),
            (.failed, "failed")
        ]
        for (status, raw) in expected {
            XCTAssertEqual(status.rawValue, raw,
                           "rawValue for \(status) drifted — persistence compat break")
            XCTAssertEqual(ActivityStatus(rawValue: raw), status,
                           "rawValue \(raw) must round-trip to \(status)")
        }
        XCTAssertEqual(ActivityStatus.allCases.count, expected.count,
                       "allCases count drift — did you add a case without updating this test?")
    }

    // MARK: Attributes wrapper

    func test_attributes_codableRoundTrip() throws {
        let (enc, dec) = codec()
        let sessionID = UUID()
        let original = AgentActivityAttributes(
            sessionID: sessionID,
            originalQuery: "Find my resume and summarize it"
        )

        let data = try enc.encode(original)
        let decoded = try dec.decode(AgentActivityAttributes.self, from: data)

        XCTAssertEqual(decoded.sessionID, sessionID)
        XCTAssertEqual(decoded.originalQuery, "Find my resume and summarize it")
        XCTAssertEqual(decoded, original)
    }
}
