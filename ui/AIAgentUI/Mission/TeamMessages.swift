//
//  TeamMessages.swift
//  AIAgentUI
//
//  Session 3 (docs/mission-protocol.md §10): the messages a chat's agents send each other, shown
//  live under the collect step so the owner sees every one. The backend hints a new message with
//  ids only (`mission.agent_message`); the text comes from `mission.agent_messages`. It is
//  agent-written: plain text (never Markdown, never a link), invisible and bidi characters
//  escaped, capped in characters.
//

import Observation
import SwiftUI

struct AgentMessage: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let from: String
    let to: String
    let text: String
    let atMs: Int

    init(id: String, from: String, to: String, text: String, atMs: Int) {
        self.id = id
        self.from = from
        self.to = to
        self.text = text
        self.atMs = atMs
    }

    private enum CodingKeys: String, CodingKey {
        case id, from, to, text
        case atMs = "at_ms"
    }
}

@MainActor
@Observable
final class TeamMessages {
    /// Reads through the live window's link (`DelegatedAgentLinks.messages`) when used.
    static let shared = TeamMessages(fetch: nil)
    /// At most this many characters of one message are shown.
    static let maxCharacters = 2_000

    /// Bumped by each `mission.agent_message` hint; a shown team reloads when it changes.
    private(set) var generation = 0
    private var byTeam: [String: [AgentMessage]] = [:]
    @ObservationIgnored private let fetch: (@MainActor ([String]) async -> [AgentMessage])?

    init(fetch: (@MainActor ([String]) async -> [AgentMessage])?) { self.fetch = fetch }

    private static func key(_ ids: [String]) -> String { ids.sorted().joined(separator: ",") }

    func load(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        let messages: [AgentMessage]
        if let fetch {
            messages = await fetch(ids)
        } else if let link = DelegatedAgentLinks.messages {
            messages = await link(ids)
        } else {
            return
        }
        if byTeam[Self.key(ids)] != messages { byTeam[Self.key(ids)] = messages }
    }

    func messages(for ids: [String]) -> [AgentMessage] { byTeam[Self.key(ids)] ?? [] }

    func noteArrival() { generation += 1 }

    /// "Lead", "Agent 2" (its place among the chat's agents), "Everyone", or "An agent".
    static func label(_ who: String, in team: [String]) -> String {
        switch who {
        case "lead": return "Lead"
        case "team": return "Everyone"
        default:
            if let index = team.firstIndex(of: who) { return "Agent \(index + 1)" }
            return "An agent"
        }
    }

    static func display(_ text: String) -> String {
        let capped = text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "…" : text
        return ApprovalDisplayText.visible(capped)
    }
}

/// The team's messages under the collect step: a count that opens the list, each one
/// "Agent 1 → Everyone" with its text (two lines until expanded).
struct DelegatedAgentMessagesView: View {
    let runIDs: [String]
    /// The shared store unless a test hands one in (resolved in `body`, on the main actor).
    var store: TeamMessages?
    @State private var open = false
    @State private var expanded: Set<String> = []

    var body: some View {
        let store = self.store ?? .shared
        let messages = store.messages(for: runIDs)
        VStack(alignment: .leading, spacing: 4) {
            if !messages.isEmpty {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(Theme.Fonts.caption)
                            .accessibilityHidden(true)
                        Text(verbatim: messages.count == 1 ? "1 message between agents"
                                                           : "\(messages.count) messages between agents")
                            .font(Theme.Fonts.caption)
                    }
                    .foregroundStyle(Theme.fg2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(open ? "Hides the messages" : "Shows the messages"))
                if open {
                    ForEach(messages) { message in row(message) }
                }
            }
        }
        .task(id: store.generation) { await store.load(runIDs) }
    }

    private func row(_ message: AgentMessage) -> some View {
        let isOpen = expanded.contains(message.id)
        let header = "\(TeamMessages.label(message.from, in: runIDs)) → \(TeamMessages.label(message.to, in: runIDs))"
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: header)
                .font(Theme.Fonts.buttonSmall)
                .foregroundStyle(Theme.fg1)
            Text(verbatim: TeamMessages.display(message.text))
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
                .lineLimit(isOpen ? nil : 2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .contentShape(Rectangle())
        .onTapGesture { if isOpen { expanded.remove(message.id) } else { expanded.insert(message.id) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(header): \(TeamMessages.display(message.text))"))
    }
}
