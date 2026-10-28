//
//  UsageModels.swift
//  AIAgentUI
//
//  Session 6 · The usage meter (docs/usage-protocol.md). The backend's usage ledger counts
//  every model call's input, output and cached tokens and prices them with the one price
//  table; `usage.changed` broadcasts move the meters live and `usage.summary` / `usage.chat`
//  fill the Usage page and chat totals. Counts and dollars only.
//

import Foundation
import Observation

/// One total (docs/usage-protocol.md §1).
struct UsageTotals: Decodable, Equatable, Sendable {
    var calls: Int
    var tokensIn: Int
    var tokensOut: Int
    var tokensThinking: Int
    var tokensCached: Int
    var costUSD: Double
    var estimated: Bool

    static let zero = UsageTotals(calls: 0, tokensIn: 0, tokensOut: 0, tokensThinking: 0,
                                  tokensCached: 0, costUSD: 0, estimated: false)

    enum CodingKeys: String, CodingKey {
        case calls, estimated
        case tokensIn = "tokens_in", tokensOut = "tokens_out", tokensThinking = "tokens_thinking"
        case tokensCached = "tokens_cached", costUSD = "cost_usd"
    }

    static func + (lhs: UsageTotals, rhs: UsageTotals) -> UsageTotals {
        UsageTotals(calls: lhs.calls + rhs.calls, tokensIn: lhs.tokensIn + rhs.tokensIn,
                    tokensOut: lhs.tokensOut + rhs.tokensOut,
                    tokensThinking: lhs.tokensThinking + rhs.tokensThinking,
                    tokensCached: lhs.tokensCached + rhs.tokensCached,
                    costUSD: lhs.costUSD + rhs.costUSD, estimated: lhs.estimated || rhs.estimated)
    }
}

/// `usage.changed` (§3).
struct UsageChangedEvent: Decodable, Equatable, Sendable {
    let sessionID: String
    let requestID: String
    let request: UsageTotals
    let chat: UsageTotals
    let today: UsageTotals
    /// Session 7: the chat's delegated agents, rolled up (absent when it has none).
    var helpers: UsageTotals? = nil
    var helperCount: Int? = nil

    enum CodingKeys: String, CodingKey {
        case request, chat, today, helpers
        case sessionID = "session_id", requestID = "request_id", helperCount = "helper_count"
    }
}

/// `usage.chat` (§2.2): the chat's own total and, when it delegated, its helpers'.
struct ChatUsageReply: Decodable, Equatable, Sendable {
    let total: UsageTotals
    var helpers: UsageTotals? = nil
    var helperCount: Int? = nil

    enum CodingKeys: String, CodingKey {
        case total, helpers
        case helperCount = "helper_count"
    }
}

/// `usage.summary` (§2.1).
struct UsageSummary: Decodable, Equatable, Sendable {
    struct ModelRow: Decodable, Equatable, Sendable, Identifiable {
        let model: String
        let totals: UsageTotals
        var id: String { model }

        init(from decoder: Decoder) throws {
            model = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .model)
            totals = try UsageTotals(from: decoder)
        }
        private enum Key: String, CodingKey { case model }
    }

    struct ChatRow: Decodable, Equatable, Sendable, Identifiable {
        let sessionID: String
        let totals: UsageTotals
        var id: String { sessionID }

        init(from decoder: Decoder) throws {
            sessionID = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .sessionID)
            totals = try UsageTotals(from: decoder)
        }
        private enum Key: String, CodingKey { case sessionID = "session_id" }
    }

    let period: String
    let from: String
    let to: String
    let total: UsageTotals
    /// The part of `total` spent preparing drafts while the owner typed (absent on older backends).
    let speculative: UsageTotals?
    let byModel: [ModelRow]
    let byChat: [ChatRow]
    let pricesAsOf: String
    let cachedPricesAsOf: String

    enum CodingKeys: String, CodingKey {
        case period, from, to, total, speculative
        case byModel = "by_model", byChat = "by_chat"
        case pricesAsOf = "prices_as_of", cachedPricesAsOf = "cached_prices_as_of"
    }
}

/// How the meter writes numbers: "1,234", "12.3K", "4.6M"; "$0.0123" under a dollar.
enum UsageFormat {
    static func tokens(_ count: Int) -> String {
        switch count {
        case ..<10_000: return count.formatted(.number.grouping(.automatic))
        case ..<1_000_000: return compact(Double(count) / 1_000, suffix: "K")
        default: return compact(Double(count) / 1_000_000, suffix: "M")
        }
    }

    private static func compact(_ value: Double, suffix: String) -> String {
        let text = value < 100 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + suffix
    }

    static func cost(_ usd: Double, estimated: Bool = false) -> String {
        let text: String
        switch usd {
        case ..<0.00005: text = usd <= 0 ? "$0" : "<$0.0001"
        case ..<1: text = String(format: "$%.4f", usd)
        default: text = String(format: "$%.2f", usd)
        }
        return estimated ? "≈" + text : text
    }

    /// The meter's one line: "1,234 in · 567 out · 890 cached · $0.0123".
    static func line(_ totals: UsageTotals) -> String {
        var parts = ["\(tokens(totals.tokensIn)) in", "\(tokens(totals.tokensOut + totals.tokensThinking)) out"]
        if totals.tokensCached > 0 { parts.append("\(tokens(totals.tokensCached)) cached") }
        parts.append(cost(totals.costUSD, estimated: totals.estimated))
        return parts.joined(separator: " · ")
    }

    /// A chat's total: "12.3K tokens · $0.05"; a new chat reads "0 tokens · $0".
    static func chatTotal(_ totals: UsageTotals) -> String {
        "\(tokens(totals.tokensIn + totals.tokensOut + totals.tokensThinking)) tokens · "
            + cost(totals.costUSD, estimated: totals.estimated)
    }

    /// A chat's header: its own spend plus its helpers', "15.1K tokens · $0.42 · with 2 helpers".
    static func chatLabel(_ own: UsageTotals, helpers: UsageTotals?, count: Int) -> String {
        let all = helpers.map { own + $0 } ?? own
        let text = chatTotal(all)
        guard helpers != nil, count > 0 else { return text }
        return text + " · with \(count) \(count == 1 ? "helper" : "helpers")"
    }

    /// The header's tooltip: the chat's own line, then its helpers'.
    static func chatHelp(_ own: UsageTotals, helpers: UsageTotals?, count: Int) -> String {
        var text = "This chat so far: " + line(own)
        if let helpers, count > 0 {
            text += "\nIts \(count == 1 ? "helper" : "\(count) helpers"): " + line(helpers)
        }
        return text
    }

    /// VoiceOver: whole words, no symbols.
    static func spoken(_ totals: UsageTotals) -> String {
        let cached = totals.tokensCached > 0 ? ", \(totals.tokensCached) of them cached" : ""
        let estimate = totals.estimated ? "about " : ""
        return "\(totals.tokensIn) input tokens\(cached), \(totals.tokensOut + totals.tokensThinking) "
            + "output tokens, cost \(estimate)\(cost(totals.costUSD).replacingOccurrences(of: "≈", with: ""))"
    }
}

/// One meter's numbers; each view observes only its own entry.
@MainActor @Observable
final class UsageMeterEntry {
    fileprivate(set) var totals: UsageTotals?
    /// Session 7: a chat's delegated agents, rolled up; nil when it has none.
    fileprivate(set) var helpers: UsageTotals?
    fileprivate(set) var helperCount = 0

    fileprivate func setHelpers(_ helpers: UsageTotals?, count: Int?) {
        let kept = (count ?? 0) > 0 ? helpers : nil
        if self.helpers != kept { self.helpers = kept }
        let number = kept == nil ? 0 : count ?? 0
        if helperCount != number { helperCount = number }
    }
}

/// The live meters: per prompt (request id), per chat (session id) and per agent run (its
/// prompts summed), plus today's total. Fed synchronously by `SystemEventRouter`.
@MainActor @Observable
final class UsageMeterStore {
    static let shared = UsageMeterStore()
    static let maxRequests = 512

    /// Everyone's usage today, from the newest event.
    private(set) var today: UsageTotals?
    /// Bumps on every event (the Usage page reloads on it, throttled).
    private(set) var revision = 0
    /// The prompt of the chat on screen, while it runs (its reply shows the meter).
    var foregroundRequestID: String?

    @ObservationIgnored private var requests: [String: UsageMeterEntry] = [:]
    @ObservationIgnored private var requestOrder: [String] = []
    @ObservationIgnored private var chats: [String: UsageMeterEntry] = [:]
    @ObservationIgnored private var runs: [String: UsageMeterEntry] = [:]
    @ObservationIgnored private var runAttempts: [String: [String: UsageTotals]] = [:]
    /// Session 7: live events seen per chat; a `usage.chat` reply asked for before the latest
    /// one is older than it and is dropped (owner-reported: a new chat's header was wrong for
    /// a few seconds until the next update).
    @ObservationIgnored private var chatEvents: [String: Int] = [:]

    func request(_ id: String) -> UsageMeterEntry { entry(id, in: &requests) }
    func chat(_ sessionID: String) -> UsageMeterEntry { entry(sessionID, in: &chats) }
    func run(_ runID: String) -> UsageMeterEntry { entry(runID, in: &runs) }

    /// A chat's lifetime total from `usage.chat` (opening a chat before any event).
    func setChatTotal(_ sessionID: String, _ totals: UsageTotals,
                      helpers: UsageTotals? = nil, helperCount: Int? = nil, since mark: Int? = nil) {
        if let mark, chatMark(sessionID) != mark { return }   // a live event is newer
        let entry = chat(sessionID)
        if entry.totals != totals { entry.totals = totals }
        entry.setHelpers(helpers, count: helperCount)
    }

    /// Where a chat's live events stand; pass it back with that chat's `usage.chat` reply.
    func chatMark(_ sessionID: String) -> Int { chatEvents[sessionID, default: 0] }

    /// A chat just created: exactly zero from its first frame, never another chat's or the
    /// day's numbers. A chat that already has usage keeps it.
    func startChat(_ sessionID: String) {
        guard !sessionID.isEmpty else { return }
        let entry = chat(sessionID)
        if entry.totals == nil { entry.totals = .zero }
    }

    /// The run a prompt id belongs to: `run-<32 hex>` or `run-<32 hex>.<n>` (runs-protocol §1).
    nonisolated static func runID(ofRequest id: String) -> String? {
        let base = id.split(separator: ".", maxSplits: 1).first.map(String.init) ?? id
        guard base.hasPrefix("run-"), base.count == 36,
              base.dropFirst(4).allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return base
    }

    /// `usage.changed`; true when the event was the meter's.
    func receive(_ event: IPCSystemEvent) -> Bool {
        guard event.domain == "usage" else { return false }
        guard event.action == "changed", JSONSerialization.isValidJSONObject(event.payload),
              let data = try? JSONSerialization.data(withJSONObject: event.payload),
              let change = try? JSONDecoder().decode(UsageChangedEvent.self, from: data) else { return true }
        apply(change)
        return true
    }

    func apply(_ change: UsageChangedEvent) {
        if !change.requestID.isEmpty {
            let entry = request(change.requestID)
            if entry.totals != change.request { entry.totals = change.request }
            requestOrder.removeAll { $0 == change.requestID }
            requestOrder.append(change.requestID)
            while requestOrder.count > Self.maxRequests { requests.removeValue(forKey: requestOrder.removeFirst()) }
            if let runID = Self.runID(ofRequest: change.requestID) {
                runAttempts[runID, default: [:]][change.requestID] = change.request
                let sum = runAttempts[runID, default: [:]].values.reduce(UsageTotals.zero, +)
                let entry = run(runID)
                if entry.totals != sum { entry.totals = sum }
            }
        }
        if !change.sessionID.isEmpty {
            chatEvents[change.sessionID, default: 0] &+= 1
            let entry = chat(change.sessionID)
            if entry.totals != change.chat { entry.totals = change.chat }
            entry.setHelpers(change.helpers, count: change.helperCount)
        }
        if today != change.today { today = change.today }
        revision &+= 1
    }

    private func entry(_ key: String, in table: inout [String: UsageMeterEntry]) -> UsageMeterEntry {
        if let existing = table[key] { return existing }
        let created = UsageMeterEntry()
        table[key] = created
        return created
    }
}
