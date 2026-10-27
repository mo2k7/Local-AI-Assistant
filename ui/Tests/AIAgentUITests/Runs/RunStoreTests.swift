import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private func snapshot(_ id: RunID, task: String = "Task", state: RunState = .working,
                      lastSeq: Int = 0, startedMs: Int = 1) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: task), state: state, step: "Working",
                startedMs: startedMs, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0,
                lastSeq: lastSeq)
}

private func event(_ id: RunID, _ seq: Int, _ kind: RunEventKind,
                   _ payload: [String: RunPayloadValue]) -> AgentRunEvent {
    AgentRunEvent(id: id, seq: seq, kind: kind, payload: payload, atMs: seq)
}

private func system(_ action: String, _ payload: [String: Any]) -> IPCSystemEvent {
    IPCSystemEvent(domain: "run", action: action, payload: payload, seq: nil)
}

@MainActor
@Test
func dropsStaleSeq() {
    let store = RunStore()
    store.upsert(snapshot("run-a"))
    store.apply(event: event("run-a", 2, .status, ["text": .string("second")]))
    store.apply(event: event("run-a", 1, .status, ["text": .string("first, late")]))
    store.apply(event: event("run-a", 2, .status, ["text": .string("second again")]))
    #expect(store.entry("run-a")?.events.map(\.seq) == [2])
    #expect(store.entry("run-a")?.lastSeq == 2)
}

@MainActor
@Test
func coalescesTextDeltas() {
    let store = RunStore()
    store.upsert(snapshot("run-a"))
    store.apply(event: event("run-a", 1, .text, ["delta": .string("Hel")]))
    store.apply(event: event("run-a", 2, .text, ["delta": .string("lo")]))
    store.apply(event: event("run-a", 3, .tool, ["name": .string("shell"), "status": .string("executing"), "summary": .string("ls")]))
    store.apply(event: event("run-a", 4, .text, ["delta": .string("Next")]))
    let events = store.entry("run-a")?.events ?? []
    #expect(events.map(\.kind) == [.text, .tool, .text])
    #expect(events.first?.payload["delta"]?.string == "Hello")
    #expect(events.first?.seq == 2)
}

@MainActor
@Test
func eventsAreBounded() {
    let store = RunStore()
    store.upsert(snapshot("run-a"))
    for seq in 1...(RunEntry.maxEvents + 10) {
        store.apply(event: event("run-a", seq, .status, ["text": .string("\(seq)")]))
    }
    #expect(store.entry("run-a")?.events.count == RunEntry.maxEvents)
    #expect(store.entry("run-a")?.events.first?.seq == 11)
}

@MainActor
@Test
func orderedIDsChangeOnlyOnInsertOrRemove() {
    let store = RunStore()
    store.upsert(snapshot("run-b", startedMs: 2))
    store.upsert(snapshot("run-a", startedMs: 1))
    #expect(store.orderedIDs == ["run-a", "run-b"])
    let entry = store.entry("run-a")
    store.upsert(snapshot("run-a", task: "Renamed", state: .done, lastSeq: 9, startedMs: 1))
    #expect(store.orderedIDs == ["run-a", "run-b"])
    #expect(store.entry("run-a") === entry)  // one entry object per run: cards keep observing it
    #expect(entry?.snapshot.state == .done)
    store.remove("run-b")
    #expect(store.orderedIDs == ["run-a"] && store.entry("run-b") == nil)
}

@MainActor
@Test
func olderSnapshotsNeverOverwriteNewerOnes() {
    let store = RunStore()
    store.upsert(snapshot("run-a", state: .done, lastSeq: 9))
    store.upsert(snapshot("run-a", state: .working, lastSeq: 4))
    #expect(store.entry("run-a")?.snapshot.state == .done)
}

@MainActor
@Test
func steerStatusTracksLatest() throws {
    let store = RunStore()
    store.upsert(snapshot("run-a"))
    #expect(store.receive(system("steer_status", ["id": "run-a", "seq": 3, "steer_id": "steer-1", "status": "sent", "step": NSNull()])))
    #expect(store.receive(system("steer_status", ["id": "run-a", "seq": 5, "steer_id": "steer-1", "status": "applied", "step": 2])))
    let entry = try #require(store.entry("run-a"))
    #expect(entry.latestSteer?.status == .applied && entry.latestSteer?.step == 2)
    #expect(entry.steers["steer-1"]?.status == .applied)
}

@MainActor
@Test
func receiveRoutesStateAndEventNotifications() throws {
    let store = RunStore()
    let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot("run-a", state: .needsYou, lastSeq: 7))) as? [String: Any]
    #expect(store.receive(system("state", ["seq": 7, "run": wire ?? [:]])))
    #expect(store.entry("run-a")?.snapshot.state == .needsYou)
    #expect(store.receive(system("event", ["id": "run-a", "seq": 8, "kind": "status", "payload": ["text": "Thinking"], "at_ms": 1])))
    #expect(store.entry("run-a")?.events.last?.payload["text"]?.string == "Thinking")
    #expect(store.receive(IPCSystemEvent(domain: "shell", action: "run", payload: [:], seq: nil)) == false)
    #expect(store.receive(system("event", ["garbage": true])) == true)  // ours, but malformed: dropped
}

@MainActor
@Test
func systemEventRouterHandsRunEventsToTheStoreSynchronously() {
    var others: [String] = []
    let store = RunStore()
    let router = SystemEventRouter(computer: { _ in }, other: { others.append($0.domain) }, runs: store)
    let wire = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(
        snapshot("run-r", state: .working, lastSeq: 1)))) as? [String: Any] ?? [:]
    router.receive(IPCSystemEvent(domain: "run", action: "state", payload: ["seq": 1, "run": wire], seq: nil))
    #expect(store.entry("run-r")?.snapshot.state == .working)  // applied before any await
    #expect(others.isEmpty)
}
