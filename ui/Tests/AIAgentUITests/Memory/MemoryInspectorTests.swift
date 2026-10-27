import Foundation
import Testing
@testable import AIAgentApp

/// Session 7 (M10): the memory inspector's model against `knowledge.*` (protocol §4).
@MainActor
private final class FakeKnowledge: KnowledgeClient {
    var calls: [(String, [String: AnyCodable])] = []
    var replies: [String: String] = [:]
    var failure: Error?

    func knowledgeRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params))
        if let failure { throw failure }
        return replies[method] ?? "{}"
    }
}

private func record(_ id: String, kind: String = "inferred_note", trust: String = "assistant_inferred",
                    state: String = "active", text: String = "Booked flights for May",
                    title: String = "Trips", undo: Int64? = nil, project: (String, String)? = nil) -> String {
    let owner = trust == "owner_stated" || trust == "owner_approved"
    let undoPart = undo.map { #","undo_until_ms":\#($0)"# } ?? ""
    let scope = project.map { "project:\($0.0)" } ?? "general"
    let projectPart = project.map { #","project":{"id":"\#($0.0)","name":"\#($0.1)"}"# } ?? ""
    return #"{"id":"\#(id)","kind":"\#(kind)","scope":"\#(scope)","trust":"\#(trust)","owner_stated":\#(owner),"state":"\#(state)","text":"\#(text)","text_available":true,"source":{"origin":"migration","session_id":"s1","session_title":"\#(title)","message_id":"m1"},"created_ms":1,"updated_ms":2,"superseded_by":""\#(undoPart)\#(projectPart)}"#
}

private func listing(_ records: String...) -> String {
    #"{"scope":"general","records":[\#(records.joined(separator: ","))]}"#
}

@MainActor
@Suite struct MemoryInspectorTests {
    @Test func itLoadsEverythingIncludingReplacedAndShowsTheFilterAsked() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = listing(
            record("k-1", kind: "owner_preference", trust: "owner_stated", text: "Answer in British English",
                   title: ""),                                   // stated here, not in a chat
            record("mem:2"),
            record("mem:3", state: "superseded", text: "Old note"))
        let model = MemoryInspectorModel(client: client)
        await model.load()
        #expect(model.state == .loaded && model.records.count == 3)
        #expect(client.calls.first?.0 == "knowledge.list")
        #expect(client.calls.first?.1["include_inactive"]?.value as? Bool == true)
        #expect(client.calls.first?.1["scope"]?.value as? String == "all")   // every project
        #expect(model.visible.map(\.id) == ["k-1", "mem:2"])          // current
        model.filter = .preferences
        #expect(model.visible.map(\.id) == ["k-1"])
        model.filter = .history
        #expect(model.visible.map(\.id) == ["mem:3"])
        model.filter = .current
        model.query = "trips"                                         // the chat title matches
        #expect(model.visible.map(\.id) == ["mem:2"])
    }

    @Test func forgettingOffersUndoUntilTheBackendsDeadline() async {
        var now = Date(timeIntervalSince1970: 1_000)
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = listing(record("mem:2"))
        client.replies["knowledge.forget"] = #"{"record":\#(record("mem:2", state: "forgotten", undo: 1_030_000)),"undo_until_ms":1030000}"#
        client.replies["knowledge.undo_forget"] = #"{"record":\#(record("mem:2"))}"#
        let model = MemoryInspectorModel(client: client, now: { now })
        await model.load()
        await model.forget(model.records[0])
        #expect(model.records[0].state == "forgotten" && model.canUndo)
        #expect(model.message == "Forgotten. It won't be used again.")
        #expect(model.visible.isEmpty)                                // gone from Current at once
        await model.undoForget()
        #expect(model.records[0].isCurrent && model.pendingUndo == nil)
        #expect(client.calls.map(\.0) == ["knowledge.list", "knowledge.forget", "knowledge.undo_forget"])

        await model.forget(model.records[0])
        now = Date(timeIntervalSince1970: 1_031)                      // past the window
        #expect(!model.canUndo)
        await model.undoForget()
        #expect(model.message == "It's too late to undo: that memory is gone.")
        #expect(client.calls.last?.0 == "knowledge.forget")          // no late undo sent
    }

    @Test func anExpiredRefusalSaysSoInPlainWords() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = listing(record("mem:2"))
        client.replies["knowledge.forget"] = #"{"record":\#(record("mem:2", state: "forgotten", undo: 9_999_999_999_999)),"undo_until_ms":9999999999999}"#
        let model = MemoryInspectorModel(client: client)
        await model.load()
        await model.forget(model.records[0])
        client.failure = IPCRequestError.refused(reason: "expired", message: "gone")
        await model.undoForget()
        #expect(model.message == "It's too late to undo: that memory is gone.")
    }

    @Test func onlyAnInferredNoteCanBecomeAPreferenceAndOnlyByTheOwner() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = listing(
            record("k-1", kind: "owner_preference", trust: "owner_stated"), record("mem:2"))
        client.replies["knowledge.make_preference"] = #"{"record":\#(record("k-9", kind: "owner_preference", trust: "owner_approved")),"superseded":"mem:2"}"#
        let model = MemoryInspectorModel(client: client)
        await model.load()
        #expect(!model.records[0].canBecomePreference && model.records[1].canBecomePreference)
        await model.makePreference(model.records[0])                  // refused locally
        #expect(!client.calls.contains { $0.0 == "knowledge.make_preference" })
        await model.makePreference(model.records[1])
        #expect(client.calls.contains { $0.0 == "knowledge.make_preference" && $0.1["id"]?.value as? String == "mem:2" })
        #expect(model.message == "It's a preference now, used in every chat.")
    }

    @Test func aCorrectionAndANewPreferenceAreSentInTheOwnersWords() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = listing(record("mem:2"))
        client.replies["knowledge.correct"] = #"{"record":\#(record("k-5", trust: "owner_stated", text: "Booked flights for June")),"superseded":"mem:2"}"#
        client.replies["knowledge.remember"] = #"{"record":\#(record("k-6", kind: "owner_preference", trust: "owner_stated", text: "Keep money in EUR"))}"#
        let model = MemoryInspectorModel(client: client)
        await model.load()
        await model.correct(model.records[0], to: "  Booked flights for May  ")   // unchanged: nothing sent
        #expect(!client.calls.contains { $0.0 == "knowledge.correct" })
        await model.correct(model.records[0], to: "Booked flights for June")
        #expect(client.calls.contains { $0.0 == "knowledge.correct" && $0.1["text"]?.value as? String == "Booked flights for June" })
        #expect(model.message == "Corrected. The new words replace the old ones.")
        #expect(await model.addPreference("   ") == false)
        #expect(await model.addPreference("Keep money in EUR"))
        let remember = client.calls.first { $0.0 == "knowledge.remember" }
        #expect(remember?.1["kind"]?.value as? String == "preference")
        #expect(remember?.1["scope"]?.value as? String == "general")
        #expect(model.records.first?.id == "k-6")
    }

    @Test func withoutTheBackendItSaysSoAndAFailureIsPlain() async {
        let none = MemoryInspectorModel(client: nil)
        await none.load()
        #expect(none.state == .unavailable)
        let client = FakeKnowledge()
        client.failure = IPCRequestError.disconnected
        let model = MemoryInspectorModel(client: client)
        await model.load()
        #expect(model.state == .failed)
    }

    @Test func everyMemorySaysWhoseItIsAndTheFilterShowsOneProject() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = #"{"scope":"all","projects":[{"id":"a","name":"Ledger App"}],"records":[\#(record("k-1", kind: "owner_preference", trust: "owner_stated", text: "Use the ledger template", title: "", project: ("a", "Ledger App"))),\#(record("mem:2"))]}"#
        let model = MemoryInspectorModel(client: client)
        await model.load()
        #expect(model.projects == [.init(id: "a", name: "Ledger App")])
        #expect(MemoryInspectorCopy.project(model.records[0].project) == "Ledger App")
        #expect(MemoryInspectorCopy.project(model.records[1].project) == "General · all chats")
        model.projectFilter = "a"
        #expect(model.visible.map(\.id) == ["k-1"])
        model.projectFilter = ""
        #expect(model.visible.map(\.id) == ["mem:2"])
        model.projectFilter = nil
        #expect(model.visible.count == 2)
    }

    @Test func aChangeTouchesOnlyThatProjectsCopyAndANewOneGoesWhereYouAre() async {
        let client = FakeKnowledge()
        client.replies["knowledge.list"] = #"{"scope":"all","projects":[{"id":"a","name":"Ledger App"}],"records":[\#(record("k-1", kind: "owner_preference", trust: "owner_stated", title: "", project: ("a", "Ledger App")))]}"#
        client.replies["knowledge.forget"] = #"{"record":\#(record("k-1", kind: "owner_preference", trust: "owner_stated", state: "forgotten", title: "", undo: 9_999_999_999_999, project: ("a", "Ledger App"))),"undo_until_ms":9999999999999}"#
        client.replies["knowledge.remember"] = #"{"record":\#(record("k-2", kind: "owner_preference", trust: "owner_stated", title: "", project: ("a", "Ledger App")))}"#
        let model = MemoryInspectorModel(client: client)
        await model.load()
        await model.forget(model.records[0])
        #expect(client.calls.last?.1["scope"]?.value as? String == "project:a")
        model.projectFilter = "a"
        _ = await model.addPreference("Round to cents")
        #expect(client.calls.last?.0 == "knowledge.remember")
        #expect(client.calls.last?.1["scope"]?.value as? String == "project:a")
        model.projectFilter = nil
        client.replies["knowledge.remember"] = #"{"record":\#(record("k-3", kind: "owner_preference", trust: "owner_stated", title: ""))}"#
        _ = await model.addPreference("Answer briefly")
        #expect(client.calls.last?.1["scope"]?.value as? String == "general")
    }

    @Test func aRecordFromAnOlderBackendStillKnowsItsProjectFromItsScope() throws {
        let json = #"{"id":"k-1","kind":"owner_preference","scope":"project:zz","trust":"owner_stated","owner_stated":true,"state":"active","text":"t","text_available":true,"source":{"origin":"owner","session_id":"","session_title":"","message_id":""},"created_ms":1,"updated_ms":1,"superseded_by":""}"#
        let decoded = try JSONDecoder().decode(KnowledgeRecord.self, from: Data(json.utf8))
        #expect(decoded.project == .init(id: "zz", name: ""))
        #expect(MemoryInspectorCopy.project(decoded.project) == "A project")
    }

    @Test func theWordsAreThePlainOnes() {
        #expect(MemoryInspectorCopy.kind("owner_preference") == "Preference")
        #expect(MemoryInspectorCopy.kind("inferred_note") == "Note from a chat")
        #expect(MemoryInspectorCopy.trust("owner_stated") == "You said this")
        #expect(MemoryInspectorCopy.trust("assistant_inferred") == "The agent inferred this")
        #expect(MemoryInspectorCopy.state("superseded") == "Replaced")
        #expect(MemoryInspectorCopy.from(.init(origin: "owner", sessionId: "", sessionTitle: "",
                                               messageId: "")) == "Added by you")
        #expect(MemoryInspectorCopy.from(.init(origin: "migration", sessionId: "s", sessionTitle: "Trips",
                                               messageId: "m")) == "From “Trips”")
    }
}
