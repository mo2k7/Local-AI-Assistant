//
//  TimelinePastChats.swift
//  AIAgentUI
//
//  Session 4 (Projects). A `search_past_chats` step says which past chats the agent used:
//  "Used: <title>, <title>" from the tool's result (titles only; snippets stay in the details).
//

import Foundation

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
