//
//  TimelinePastChats.swift
//  AIAgentUI
//
//  Session 4 (Projects). A `search_past_chats` step says which past chats the agent used:
//  "Used: <title>, <title>" from the tool's result (titles only; snippets stay in the details).
//

import Foundation
import SwiftUI

enum TimelinePastChats {
    static let maxTitles = 3

    /// "Used: Q3 budget review, Invoice export" for a finished search, "No past chats matched."
    /// when it found none, nil for anything else.
    static func usedLine(_ call: ToolCall) -> String? {
        guard call.name == "search_past_chats", call.status == .success,
              let data = call.result?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let output = (object["output"] as? [String: Any]) ?? object
        guard let results = output["results"] as? [[String: Any]] else { return nil }
        let titles = results.compactMap { $0["title"] as? String }
            .map { ApprovalDisplayText.visible(String($0.prefix(60))) }
        guard !titles.isEmpty else { return "No past chats matched." }
        let shown = titles.prefix(maxTitles).joined(separator: ", ")
        return "Used: " + shown + (titles.count > maxTitles ? " +\(titles.count - maxTitles) more" : "")
    }
}

struct UsedPastChat: Equatable, Sendable {
    let id: String
    let title: String
}

extension TimelinePastChats {
    static let maxLinks = 8

    /// The chats a finished search used: ids from the tool's result (session ids only) and their
    /// titles (escaped, capped). Display data; whether one opens is `openable`'s call.
    static func usedChats(_ call: ToolCall) -> [UsedPastChat] {
        guard call.name == "search_past_chats", call.status == .success,
              let data = call.result?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let output = (object["output"] as? [String: Any]) ?? object
        let results = output["results"] as? [[String: Any]] ?? []
        return results.compactMap { result -> UsedPastChat? in
            guard let id = result["session_id"] as? String, id.count == 36, UUID(uuidString: id) != nil,
                  let title = result["title"] as? String else { return nil }
            return UsedPastChat(id: id.lowercased(), title: ApprovalDisplayText.visible(String(title.prefix(60))))
        }
        .prefix(maxLinks).map { $0 }
    }

    /// Only the app's own chats, in the same project as the chat on screen (both normal, or both
    /// in one project), and never the chat itself. A chat the app doesn't know opens nothing.
    @MainActor
    static func openable(_ used: [UsedPastChat], current: String?, chats: ChatProjects) -> [UsedPastChat] {
        guard let current, chats.isKnown(current) else { return [] }
        let scope = chats.project(for: current)
        return used.filter { $0.id != current && chats.isKnown($0.id) && chats.project(for: $0.id) == scope }
    }
}

/// Opens a chat from a timeline step. The chat surface provides it (with the chat on screen);
/// without it, the step's chats stay plain text.
struct PastChatOpener {
    let current: String?
    let chats: ChatProjects
    let open: @MainActor (String) -> Void
}

private struct PastChatOpenerKey: EnvironmentKey {
    static let defaultValue: PastChatOpener? = nil
}

extension EnvironmentValues {
    var pastChatOpener: PastChatOpener? {
        get { self[PastChatOpenerKey.self] }
        set { self[PastChatOpenerKey.self] = newValue }
    }
}

/// "Open: <title> · <title>" under a search_past_chats step: each opens that chat (checked above).
struct TimelinePastChatsLinks: View {
    let call: ToolCall
    @Environment(\.pastChatOpener) private var opener

    var body: some View {
        if let opener {
            let chats = TimelinePastChats.openable(TimelinePastChats.usedChats(call), current: opener.current,
                                                   chats: opener.chats)
            if !chats.isEmpty {
                HStack(spacing: 6) {
                    Text("Open:").foregroundStyle(Theme.fg2)
                    ForEach(chats, id: \.id) { chat in
                        Button { opener.open(chat.id) } label: { Text(verbatim: chat.title).lineLimit(1) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent.ink(share: 0.75))
                            .help("Open this chat")
                            .accessibilityLabel(Text(verbatim: "Open chat \(chat.title)"))
                    }
                }
                .font(.system(size: 11.5))
            }
        }
    }
}
