import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var replies: [String: String] = [:]
    var log: [String] = []
    /// Errors thrown by the next calls, in order.
    var refusals: [Error] = []

    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        log.append("rpc:\(method)")
        calls.append((method, params.mapValues(\.value)))
        if !refusals.isEmpty { throw refusals.removeFirst() }
        return replies[method] ?? "{}"
    }
}

private struct Denied: Error {}

@MainActor
private func spendReply(limit: Double?) -> String {
    let value = limit.map { String($0) } ?? "null"
    return #"{"day": "2026-10-26", "spent_usd": 0.5, "limit_usd": \#(value), "blocked": false, "estimated": false, "reset": false}"#
}

@MainActor
private func status(limit: Double?) throws -> SpendStatus {
    try JSONDecoder().decode(SpendStatus.self, from: Data(spendReply(limit: limit).utf8))
}

@Test @MainActor
func raisingLimitRunsOwnerAuthFirst() async throws {
    let transport = FakeTransport()
    transport.replies["spend.set_limit"] = spendReply(limit: 5.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    let updated = try await client.setSpendLimit(5.0, current: status(limit: 1.0))
    #expect(transport.log == ["auth", "rpc:spend.set_limit"])
    #expect(transport.calls[0].params["limit_usd"] as? Double == 5.0)
    #expect(transport.calls[0].params["owner_authenticated"] as? Bool == true)
    #expect(updated.limitUSD == 5.0)
}

@Test @MainActor
func loweringLimitSkipsOwnerAuth() async throws {
    let transport = FakeTransport()
    transport.replies["spend.set_limit"] = spendReply(limit: 0.5)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    _ = try await client.setSpendLimit(0.5, current: status(limit: 1.0))
    _ = try await client.setSpendLimit(2.0, current: status(limit: nil))   // first limit
    #expect(transport.log == ["rpc:spend.set_limit", "rpc:spend.set_limit"])
    #expect(transport.calls.allSatisfy { $0.params["owner_authenticated"] == nil })
}

@Test @MainActor
func clearingLimitIsLooseningAndSendsNull() async throws {
    let transport = FakeTransport()
    transport.replies["spend.set_limit"] = spendReply(limit: nil)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    _ = try await client.setSpendLimit(nil, current: status(limit: 1.0))
    #expect(transport.log.first == "auth")
    #expect(transport.calls[0].params["limit_usd"] is NSNull)
    #expect(MissionClient.isLoosening(nil, current: 1.0))
    #expect(!MissionClient.isLoosening(nil, current: nil))
}

@Test @MainActor
func ownerAuthFailureSendsNothing() async throws {
    let transport = FakeTransport()
    let client = MissionClient(transport: transport, ownerAuth: { throw Denied() })
    await #expect(throws: Denied.self) {
        _ = try await client.setSpendLimit(9.0, current: try status(limit: 1.0))
    }
    #expect(transport.calls.isEmpty)
}

@Test @MainActor
func bestOfStartSendsTheWireParams() async throws {
    let transport = FakeTransport()
    transport.replies["bestof.start"] = String(decoding: try missionFixture("best_of_group"), as: UTF8.self)
    let client = MissionClient(transport: transport, ownerAuth: {})
    let group = try await client.bestOfStart(task: "Fix it", n: 2, approaches: [.direct, .cautious],
                                             models: ["gemini-2.5-pro", nil])
    let params = transport.calls[0].params
    #expect(params["task"] as? String == "Fix it" && params["n"] as? Int == 2)
    #expect(params["approaches"] as? [String] == ["direct", "cautious"])
    #expect((params["models"] as? [Any])?.count == 2 && (params["models"] as? [Any])?[1] is NSNull)
    #expect(params["mode"] as? String == "direct" && params["workspace_id"] as? String == "general")
    #expect(group.variants.count == 2)
}

@Test @MainActor
func layoutAndReportCallsNameTheRun() async throws {
    let transport = FakeTransport()
    let layoutPayload = try JSONSerialization.jsonObject(with: missionFixture("run_layout_notification"))
    let payload = ((layoutPayload as! [String: Any])["system"] as! [String: Any])["payload"]!
    let layoutJSON = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    for method in ["layout.get", "layout.pin", "layout.unpin", "layout.undo", "layout.set"] {
        transport.replies[method] = layoutJSON
    }
    transport.replies["run.report"] = String(decoding: try missionFixture("run_report"), as: UTF8.self)
    let client = MissionClient(transport: transport, ownerAuth: {})
    let rid = "run-0123456789abcdef0123456789abcdef"
    _ = try await client.layout(rid)
    _ = try await client.pin(rid)
    _ = try await client.setLayout(rid, intent: .document)
    let report = try await client.report(rid)
    #expect(transport.calls.map(\.method) == ["layout.get", "layout.pin", "layout.set", "run.report"])
    #expect(transport.calls[2].params["intent"] as? String == "document")
    #expect(transport.calls[3].params["format"] as? String == "markdown")
    #expect(report.title == "Fix the flaky test")
}

@Test @MainActor
func malformedReplyThrows() async {
    let transport = FakeTransport()
    transport.replies["mission.snapshot"] = "[]"
    let client = MissionClient(transport: transport, ownerAuth: {})
    await #expect(throws: MissionClientError.malformedReply(method: "mission.snapshot")) {
        _ = try await client.snapshot()
    }
}


@Test @MainActor
func staleStatusRetriesOnceWithOwnerAuth() async throws {
    // The app thought there was no limit, but another device had set one: the backend
    // calls this change a loosening and asks for owner authentication.
    let transport = FakeTransport()
    transport.refusals = [IPCRequestError.refused(reason: "owner_auth_required",
                                                  message: "Raising the daily limit needs Touch ID.")]
    transport.replies["spend.set_limit"] = spendReply(limit: 8.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    let updated = try await client.setSpendLimit(8.0, current: status(limit: nil))
    #expect(transport.log == ["rpc:spend.set_limit", "auth", "rpc:spend.set_limit"])
    #expect(transport.calls[0].params["owner_authenticated"] == nil)
    #expect(transport.calls[1].params["owner_authenticated"] as? Bool == true)
    #expect(updated.limitUSD == 8.0)
}

@Test @MainActor
func authenticatedRefusalAndOtherReasonsAreNotRetried() async throws {
    let transport = FakeTransport()
    transport.refusals = [IPCRequestError.refused(reason: "owner_auth_invalid", message: "No.")]
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    await #expect(throws: IPCRequestError.self) {
        _ = try await client.setSpendLimit(9.0, current: try status(limit: 1.0))   // loosening
    }
    #expect(transport.log == ["auth", "rpc:spend.set_limit"])
    transport.log = []
    transport.refusals = [IPCRequestError.refused(reason: "store_unavailable", message: "Disk.")]
    await #expect(throws: IPCRequestError.self) {
        _ = try await client.setSpendLimit(0.5, current: try status(limit: 1.0))   // lowering
    }
    #expect(transport.log == ["rpc:spend.set_limit"])
}
