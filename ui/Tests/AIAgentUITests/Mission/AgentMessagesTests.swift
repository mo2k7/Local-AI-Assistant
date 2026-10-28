#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3: messages between a chat's agents show live in its timeline, under the collect step
// (docs/mission-protocol.md §10). The text is agent-written: plain, escaped, capped; never a link.

private let child1 = "run-" + String(repeating: "1", count: 32)
private let child2 = "run-" + String(repeating: "2", count: 32)

@MainActor
private final class MessagesTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var reply = ""
    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params.mapValues(\.value)))
        return reply
    }
}

@Suite("Messages between agents in the chat")
@MainActor
struct AgentMessagesTests {
    @Test func theClientReadsATeamsMessages() async throws {
        let transport = MessagesTransport()
        transport.reply = #"{"messages":[{"id":"msg-1","from":"\#(child1)","to":"team","text":"Skip the archive.","written_by":"agent","at_ms":5}]}"#
        let messages = try await MissionClient(transport: transport, ownerAuth: {}).agentMessages([child1, child2])
        #expect(transport.calls[0].method == "mission.agent_messages")
        #expect(transport.calls[0].params["ids"] as? [String] == [child1, child2])
        #expect(messages == [AgentMessage(id: "msg-1", from: child1, to: "team", text: "Skip the archive.", atMs: 5)])
    }

    @Test func whoSentItReadsAsLeadAgentOrEveryone() {
        let team = [child1, child2]
        #expect(TeamMessages.label("lead", in: team) == "Lead")
        #expect(TeamMessages.label(child2, in: team) == "Agent 2")
        #expect(TeamMessages.label("team", in: team) == "Everyone")
        #expect(TeamMessages.label("run-" + String(repeating: "9", count: 32), in: team) == "An agent")
    }

    @Test func messageTextIsEscapedAndCapped() {
        let shown = TeamMessages.display("Use q3.csv\u{202E}gnp.exe")
        #expect(shown.contains("⟨U+202E⟩") && !shown.contains("\u{202E}"))
        #expect(TeamMessages.display(String(repeating: "a", count: 5_000)).count <= TeamMessages.maxCharacters + 1)
    }

    @Test func aNewMessageHintRefreshesTheTeams() {
        let before = TeamMessages.shared.generation
        let event = IPCSystemEvent(domain: "mission", action: "agent_message",
                                   payload: ["lead": "chat", "message_id": "msg-2", "from": child1, "to": "team"], seq: nil)
        #expect(MissionEvents.receive(event))
        #expect(TeamMessages.shared.generation == before + 1)
    }

    @Test func theMessagesRender() async throws {
        let store = TeamMessages(fetch: { _ in
            [AgentMessage(id: "msg-1", from: child1, to: child2, text: "The biggest CSV is q3.csv.", atMs: 1),
             AgentMessage(id: "msg-2", from: "lead", to: "team", text: "Use metric units.", atMs: 2)]
        })
        await store.load([child1, child2])
        #expect(store.messages(for: [child1, child2]).count == 2)
        let view = DelegatedAgentMessagesView(runIDs: [child1, child2], store: store).padding(16).frame(width: 520)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 1
            #expect(renderer.nsImage != nil)
        }
    }
}
#endif
