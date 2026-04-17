//
//  FixturePlayerTests.swift
//  AIAgentCore — Debug module tests (Wave 3b Agent L)
//
//  Validates the fixture decode path (kind + payload → AgentEvent) that
//  `FixturePlayer` uses.  The full `FixturePlayer` lives in the UI
//  target (DEBUG-only); the core tests validate the decode surface
//  directly, and additionally round-trip a full fixture through an
//  inline replayer that mirrors the production shape.
//

import XCTest
@testable import AIAgentCore

final class FixturePlayerTests: XCTestCase {

    // MARK: Decode helper mirroring FixturePlayer

    /// Same event decode logic as `FixturePlayer.decodeEvent(_:)`.
    /// Kept inline so AIAgentCore tests do not depend on the UI module.
    private static func decodeEvent(_ timed: SiriFixture.TimedEvent) -> AgentEvent? {
        switch timed.kind {
        case "routed":
            let original = (timed.payload["original"]?.value as? String) ?? ""
            let schemaRaw = timed.payload["schema"]?.value as? String
            let schema = schemaRaw.flatMap(RoutingSchema.init(rawValue:)) ?? .custom
            return .routed(schema: schema, originalText: original)
        case "thinking":
            return .thinking
        case "toolStart":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let status = (timed.payload["status"]?.value as? String) ?? ""
            return .toolStart(name: name, humanStatus: status)
        case "toolProgress":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let detail = (timed.payload["detail"]?.value as? String) ?? ""
            return .toolProgress(name: name, detail: detail)
        case "toolEnd":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let summary = (timed.payload["summary"]?.value as? String) ?? ""
            return .toolEnd(name: name, summary: summary)
        case "textDelta":
            let delta = (timed.payload["delta"]?.value as? String) ?? ""
            return .textDelta(delta)
        case "complete":
            let text = (timed.payload["finalText"]?.value as? String) ?? ""
            return .complete(finalText: text)
        case "cancelled":
            let reasonRaw = (timed.payload["reason"]?.value as? String) ?? "timeout"
            let reason = CancelReason(rawValue: reasonRaw) ?? .timeout
            return .cancelled(reason: reason)
        case "permissionNeeded":
            let bridge = PermissionReasonBridge(
                tool: (timed.payload["tool"]?.value as? String) ?? "",
                action: (timed.payload["action"]?.value as? String) ?? "",
                purpose: (timed.payload["purpose"]?.value as? String) ?? "",
                consequence: (timed.payload["consequence"]?.value as? String) ?? ""
            )
            return .permissionNeeded(bridge)
        case "error":
            let code = (timed.payload["code"]?.value as? String) ?? "unknown"
            let message = (timed.payload["message"]?.value as? String) ?? ""
            return .error(PlaceholderAgentError(code: code, message: message))
        default:
            return nil
        }
    }

    // MARK: Fixture directory resolver

    private func fixtureDirectory() -> URL? {
        let thisFile = URL(fileURLWithPath: #filePath)
        var dir = thisFile.deletingLastPathComponent()
        for _ in 0..<10 {
            let candidate = dir
                .appendingPathComponent("tests")
                .appendingPathComponent("fixtures")
                .appendingPathComponent("siri")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: Decode coverage

    func test_decodeEvent_returnsNilForUnknownKind() {
        let ev = SiriFixture.TimedEvent(t: 0, kind: "something_new")
        XCTAssertNil(Self.decodeEvent(ev))
    }

    func test_decodeEvent_routed() {
        let ev = SiriFixture.TimedEvent(t: 0, kind: "routed", payload: [
            "schema": AnyCodable("filesSearch"),
            "original": AnyCodable("find my notes")
        ])
        guard case let .routed(schema, text) = Self.decodeEvent(ev) else {
            return XCTFail("expected .routed")
        }
        XCTAssertEqual(schema, .filesSearch)
        XCTAssertEqual(text, "find my notes")
    }

    func test_decodeEvent_toolStartAndEnd() {
        let start = Self.decodeEvent(SiriFixture.TimedEvent(t: 0, kind: "toolStart", payload: [
            "name": AnyCodable("search_files"),
            "status": AnyCodable("Searching…")
        ]))
        guard case let .toolStart(name, status) = start else {
            return XCTFail("expected .toolStart")
        }
        XCTAssertEqual(name, "search_files")
        XCTAssertEqual(status, "Searching…")

        let end = Self.decodeEvent(SiriFixture.TimedEvent(t: 1, kind: "toolEnd", payload: [
            "name": AnyCodable("search_files"),
            "summary": AnyCodable("Found 1 match")
        ]))
        guard case let .toolEnd(name2, summary) = end else {
            return XCTFail("expected .toolEnd")
        }
        XCTAssertEqual(name2, "search_files")
        XCTAssertEqual(summary, "Found 1 match")
    }

    func test_decodeEvent_textDeltaAndComplete() {
        let delta = Self.decodeEvent(SiriFixture.TimedEvent(t: 0, kind: "textDelta", payload: [
            "delta": AnyCodable("Hello ")
        ]))
        guard case let .textDelta(s) = delta else { return XCTFail("expected textDelta") }
        XCTAssertEqual(s, "Hello ")

        let done = Self.decodeEvent(SiriFixture.TimedEvent(t: 1, kind: "complete", payload: [
            "finalText": AnyCodable("Hello world.")
        ]))
        guard case let .complete(final) = done else { return XCTFail("expected complete") }
        XCTAssertEqual(final, "Hello world.")
    }

    func test_decodeEvent_permissionNeeded_yieldsBridge() {
        let ev = Self.decodeEvent(SiriFixture.TimedEvent(t: 0, kind: "permissionNeeded", payload: [
            "tool": AnyCodable("delete_notes"),
            "action": AnyCodable("Delete 3 notes"),
            "purpose": AnyCodable("Clean up old notes"),
            "consequence": AnyCodable("Nothing else will happen")
        ]))
        guard case let .permissionNeeded(reason) = ev else {
            return XCTFail("expected permissionNeeded")
        }
        XCTAssertEqual(reason.tool, "delete_notes")
        XCTAssertEqual(reason.action, "Delete 3 notes")
    }

    func test_decodeEvent_cancelled() {
        let ev = Self.decodeEvent(SiriFixture.TimedEvent(t: 0, kind: "cancelled", payload: [
            "reason": AnyCodable("userCancelledViaActivity")
        ]))
        guard case let .cancelled(reason) = ev else { return XCTFail("expected cancelled") }
        XCTAssertEqual(reason, .userCancelledViaActivity)
    }

    func test_decodeEvent_error() {
        let ev = Self.decodeEvent(SiriFixture.TimedEvent(t: 0, kind: "error", payload: [
            "code": AnyCodable("permissionDenied"),
            "message": AnyCodable("user said no")
        ]))
        guard case let .error(err) = ev else { return XCTFail("expected error") }
        XCTAssertEqual(err.code, "permissionDenied")
        XCTAssertEqual(err.message, "user said no")
    }

    // MARK: Replay-style timeline filtering

    func test_replayUntil_appliesEventsUpToTimestamp() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        let fixture = try loader.load(.directFileSearchPreGranted)

        // Count events at or before 1.5s.
        let cutoff = 1.5
        var decoded: [AgentEvent] = []
        for timed in fixture.events {
            if timed.t > cutoff { break }
            if let ev = Self.decodeEvent(timed) { decoded.append(ev) }
        }
        XCTAssertFalse(decoded.isEmpty,
                       "should decode at least the .routed / .thinking / .toolStart events by t=1.5")
        // First event is always .routed.
        guard case .routed = decoded.first else {
            return XCTFail("expected first decoded event to be .routed")
        }
        // No .complete before 1.5s.
        for ev in decoded {
            if case .complete = ev { XCTFail("complete should not be reached at t=1.5") }
        }
    }

    func test_replayFull_appliesEveryEvent() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        let fixture = try loader.load(.directFileSearchPreGranted)

        var decoded: [AgentEvent] = []
        for timed in fixture.events {
            if let ev = Self.decodeEvent(timed) { decoded.append(ev) }
        }
        XCTAssertEqual(decoded.count, fixture.events.count,
                       "every event should decode for canonical fixture")

        // Terminal event is .complete for this fixture.
        guard case .complete = decoded.last else {
            return XCTFail("expected terminal .complete")
        }
    }

    func test_replayAll_allCanonicalFixtures_decodeEveryEvent() throws {
        guard let dir = fixtureDirectory() else {
            throw XCTSkip("fixture directory not reachable from test bundle")
        }
        let loader = FixtureLoader(rootDirectory: dir)
        let all = try loader.loadAll()
        for (name, fixture) in all {
            var decoded = 0
            for timed in fixture.events {
                if Self.decodeEvent(timed) != nil { decoded += 1 }
            }
            XCTAssertEqual(decoded, fixture.events.count,
                           "fixture \(name.rawValue) contained unrecognised event kinds")
        }
    }
}
