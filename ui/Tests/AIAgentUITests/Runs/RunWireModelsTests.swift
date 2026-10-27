import Foundation
import Testing
@testable import AIAgentApp

/// The Swift mirrors decode the backend's fixtures (tests/fixtures/runs/, docs/runs-protocol.md).
private func fixture(_ name: String) throws -> Data {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("tests/fixtures/runs/\(name)"))
}

@Test
func decodesTheSnapshotFixture() throws {
    let snapshot = try JSONDecoder().decode(RunSnapshot.self, from: fixture("run_snapshot.json"))
    #expect(snapshot.id == "run-0123456789abcdef0123456789abcdef")
    #expect(snapshot.state == .working)
    #expect(snapshot.spec.task == "Compare M4 laptop prices and write a table")
    #expect(snapshot.spec.mode == .direct && snapshot.spec.workspaceID == "general")
    #expect(snapshot.spec.budget.maxTokens == 200_000 && snapshot.spec.budget.maxCostUSD == 0.5)
    #expect(snapshot.stepIndex == 3 && snapshot.tokens == 18_342 && snapshot.endedMs == nil)
    #expect(snapshot.pinnedRules == [PinnedRule(ruleID: "rule-1a2b3c4d", text: "Only Apple's own store prices")])
    #expect(snapshot.checkpoints.map(\.checkpoint) == ["ckpt-0001", "ckpt-0002"])
    #expect(snapshot.taskID == "task-7f1c" && snapshot.background == false)
}

@Test
func runSpecEncodesExactlyTheStartParams() throws {
    let data = try fixture("run_start_params.json")
    let spec = try JSONDecoder().decode(RunSpec.self, from: data)
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(spec)) as? NSDictionary
    let expected = try JSONSerialization.jsonObject(with: data) as? NSDictionary
    #expect(encoded == expected)
    #expect(Set(spec.wireParams().keys) == Set((expected as? [String: Any] ?? [:]).keys))
}

@Test
func decodesEveryEventKindFixture() throws {
    let object = try JSONSerialization.jsonObject(with: fixture("events.json")) as? [String: Any] ?? [:]
    #expect(Set(object.keys) == Set(RunEventKind.allCases.map(\.rawValue)))
    for (seq, (kind, payload)) in object.sorted(by: { $0.key < $1.key }).enumerated() {
        let wire: [String: Any] = ["id": "run-x", "seq": seq + 1, "kind": kind, "payload": payload, "at_ms": 1]
        let event = try JSONDecoder().decode(AgentRunEvent.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(event.kind.rawValue == kind)
    }
}

@Test
func payloadValuesReadBackTheirTypes() throws {
    let wire = #"{"id":"run-x","seq":1,"kind":"question","at_ms":0,"payload":{"question_id":"q-1","text":"Budget reached: 1 of 1 tokens.","choices":["Continue","Stop"]}}"#
    let event = try JSONDecoder().decode(AgentRunEvent.self, from: Data(wire.utf8))
    #expect(event.payload["question_id"]?.string == "q-1")
    #expect(event.payload["choices"]?.strings == ["Continue", "Stop"])
    #expect(event.payload["missing"] == nil)
}

@Test
func decodesTheSteerStatusNotification() throws {
    let message = try JSONSerialization.jsonObject(with: fixture("run_steer_status_notification.json")) as? [String: Any]
    let system = message?["system"] as? [String: Any]
    let payload = system?["payload"] as? [String: Any] ?? [:]
    let update = try JSONDecoder().decode(SteerStatusUpdate.self, from: JSONSerialization.data(withJSONObject: payload))
    #expect(update.steerID == "steer-5e6f7a8b" && update.status == .applied && update.step == 4 && update.seq == 14)
}

@Test
func terminalStates() {
    #expect(Set(RunState.allCases.filter(\.isTerminal)) == [.done, .failed, .stopped])
}
