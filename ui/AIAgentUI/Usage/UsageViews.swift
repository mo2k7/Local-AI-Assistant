//
//  UsageViews.swift
//  AIAgentUI
//
//  Session 6 · The usage meter's views: the one-line meter under a reply (live while it
//  streams), a chat's total for its header, and the Usage page (today and this month, by
//  model and by chat). Theme tokens and SF Symbols only; counts and dollars only.
//

import SwiftUI

/// `usage.summary` / `usage.chat` (UI-only, docs/usage-protocol.md §2).
@MainActor
protocol UsageTransport: AnyObject {
    func sendUsageRPC(method: String, params: [String: AnyCodable]) async throws -> String
}

extension IPCClient: UsageTransport {
    func sendUsageRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        guard method.hasPrefix("usage.") else {
            throw IPCRequestError.invalidPayload("\(method) isn't a usage method")
        }
        return try await sendRunRPC(method: method, params: params)
    }
}

@MainActor
struct UsageClient {
    let transport: any UsageTransport

    func summary(period: String) async throws -> UsageSummary {
        let content = try await transport.sendUsageRPC(method: "usage.summary",
                                                       params: ["period": AnyCodable(period)])
        return try JSONDecoder().decode(UsageSummary.self, from: Data(content.utf8))
    }

    func chatTotal(sessionID: String) async throws -> UsageTotals {
        try await chatUsage(sessionID: sessionID).total
    }

    /// The chat's own total and its helpers' (Session 7).
    func chatUsage(sessionID: String) async throws -> ChatUsageReply {
        let content = try await transport.sendUsageRPC(method: "usage.chat",
                                                       params: ["session_id": AnyCodable(sessionID)])
        return try JSONDecoder().decode(ChatUsageReply.self, from: Data(content.utf8))
    }
}

// MARK: - The meter

/// "1,234 in · 567 out · 890 cached · $0.0123" under a reply; nothing until the first count.
struct UsageMeterLine: View {
    let entry: UsageMeterEntry

    var body: some View {
        if let totals = entry.totals {
            HStack(spacing: 5) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .imageScale(.small)
                Text(verbatim: UsageFormat.line(totals))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.fg2)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Usage"))
            .accessibilityValue(Text(verbatim: UsageFormat.spoken(totals)))
            .help(totals.estimated ? "An estimate: a count was missing or a model isn't in the price table"
                                   : "Tokens and cost of this reply so far")
        }
    }
}

/// A chat's total for its header: "12.3K tokens · $0.05".
struct UsageTotalLabel: View {
    let entry: UsageMeterEntry

    /// Any known total shows, zero included (a new chat reads "0 tokens · $0" from its first
    /// frame); before its first reply an opened chat shows nothing rather than a wrong number.
    static func shows(_ entry: UsageMeterEntry) -> Bool { entry.totals != nil }

    var body: some View {
        if Self.shows(entry), let totals = entry.totals {
            // Session 7: a chat's helpers (delegated agents) are part of what it cost.
            let helpers = entry.helpers
            let all = helpers.map { totals + $0 } ?? totals
            Label {
                Text(verbatim: UsageFormat.chatLabel(totals, helpers: helpers, count: entry.helperCount))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "gauge.with.dots.needle.33percent")
            }
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.fg2)
            .help(Text(verbatim: UsageFormat.chatHelp(totals, helpers: helpers, count: entry.helperCount)))
            .accessibilityLabel(Text("Chat usage"))
            .accessibilityValue(Text(verbatim: UsageFormat.spoken(all)
                + (entry.helperCount > 0 ? ", including \(entry.helperCount) helper agents" : "")))
        }
    }
}

// MARK: - The Usage page

@MainActor @Observable
final class UsagePageModel {
    enum Period: String, CaseIterable, Identifiable {
        case today, month
        var id: String { rawValue }
        var title: String { self == .today ? "Today" : "This Month" }
    }

    var period: Period = .today
    private(set) var summary: UsageSummary?
    private(set) var failure: String?
    private(set) var isLoading = false
    @ObservationIgnored private let client: UsageClient?
    @ObservationIgnored private var lastLoad: ContinuousClock.Instant?

    init(client: UsageClient?, summary: UsageSummary? = nil) {
        self.client = client
        self.summary = summary
    }

    func load(force: Bool = true) async {
        guard let client else { return }
        let now = ContinuousClock.now
        if !force, let lastLoad, now - lastLoad < .seconds(2) { return }
        lastLoad = now
        isLoading = true
        defer { isLoading = false }
        do {
            let next = try await client.summary(period: period.rawValue)
            if next != summary { summary = next }
            failure = nil
        } catch {
            failure = "Usage isn't available right now."
        }
    }
}

struct UsagePageView: View {
    @Bindable var model: UsagePageModel
    /// The owner's own name for a chat (its title), or nil when unknown.
    var chatTitle: (String) -> String?
    var store: UsageMeterStore = .shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                Picker("Period", selection: $model.period) {
                    ForEach(UsagePageModel.Period.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
                if let summary = model.summary {
                    totals(summary)
                    table("By Model", rows: summary.byModel.map { ($0.model, $0.totals) })
                    table("By Chat", rows: summary.byChat.map { (chatName($0.sessionID), $0.totals) })
                    Text(verbatim: "Prices as of \(summary.pricesAsOf) (cached input \(summary.cachedPricesAsOf)). "
                         + "≈ marks an estimate.")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.fg3)
                } else if let failure = model.failure {
                    Text(verbatim: failure).font(Theme.Fonts.body).foregroundStyle(Theme.fg2)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(Theme.Spacing.xl)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .task(id: model.period) { await model.load() }
        .onChange(of: store.revision) { Task { await model.load(force: false) } }
    }

    private func chatName(_ sessionID: String) -> String {
        if sessionID.isEmpty { return "Outside a chat" }
        return chatTitle(sessionID).map { ApprovalDisplayText.visible($0) } ?? "Chat \(sessionID.prefix(8))"
    }

    private func totals(_ summary: UsageSummary) -> some View {
        let total = summary.total
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(verbatim: UsageFormat.cost(total.costUSD, estimated: total.estimated))
                .font(Theme.Fonts.windowTitle)
                .foregroundStyle(Theme.fg1)
                .monospacedDigit()
                .contentTransition(.numericText())
            HStack(spacing: Theme.Spacing.l) {
                stat("Input", total.tokensIn)
                stat("Cached", total.tokensCached)
                stat("Output", total.tokensOut)
                stat("Thinking", total.tokensThinking)
                stat("Calls", total.calls)
            }
            Text(verbatim: summary.from == summary.to ? summary.to : "\(summary.from) – \(summary.to)")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
            if let prepared = summary.speculative, prepared.calls > 0 {
                Label {
                    Text(verbatim: "Prepared while you typed: \(UsageFormat.cost(prepared.costUSD, estimated: true)) "
                         + "(\(prepared.calls) \(prepared.calls == 1 ? "draft" : "drafts"))")
                } icon: {
                    Image(systemName: "keyboard")
                }
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg2)
                .help("Drafts embedded for memory search after you paused typing (Settings › Privacy)")
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.depthSurfaceStroke))
        .accessibilityElement(children: .combine)
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(Theme.Fonts.capsLabel).tracking(Theme.Fonts.capsTracking)
                .foregroundStyle(Theme.fg3)
            Text(verbatim: UsageFormat.tokens(value)).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
                .monospacedDigit()
        }
    }

    private func table(_ title: String, rows: [(String, UsageTotals)]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).font(Theme.Fonts.paneTitle).foregroundStyle(Theme.fg1)
            if rows.isEmpty {
                Text("No model calls yet.").font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
            } else {
                Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.l, verticalSpacing: 6) {
                    GridRow {
                        ForEach(["", "Input", "Cached", "Output", "Cost"], id: \.self) { header in
                            Text(header.uppercased()).font(Theme.Fonts.capsLabel)
                                .tracking(Theme.Fonts.capsTracking).foregroundStyle(Theme.fg3)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(verbatim: row.0).font(Theme.Fonts.body).foregroundStyle(Theme.fg1)
                                .lineLimit(1).truncationMode(.middle)
                            number(UsageFormat.tokens(row.1.tokensIn))
                            number(UsageFormat.tokens(row.1.tokensCached))
                            number(UsageFormat.tokens(row.1.tokensOut + row.1.tokensThinking))
                            number(UsageFormat.cost(row.1.costUSD, estimated: row.1.estimated))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: row.0))
                        .accessibilityValue(Text(verbatim: UsageFormat.spoken(row.1)))
                    }
                }
            }
        }
    }

    private func number(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2).monospacedDigit()
            .gridColumnAlignment(.trailing)
    }
}

#if DEBUG
enum UsagePreviewData {
    static let summary: UsageSummary = {
        let json = """
        {"period":"today","from":"2026-10-27","to":"2026-10-27",
         "total":{"calls":42,"tokens_in":1834000,"tokens_out":61200,"tokens_thinking":9100,"tokens_cached":1210000,"cost_usd":0.7342,"estimated":false},
         "by_model":[{"model":"gemini-3.1-pro-preview","calls":12,"tokens_in":900000,"tokens_out":40000,"tokens_thinking":9100,"tokens_cached":700000,"cost_usd":0.6189,"estimated":false},
                     {"model":"gemini-3-flash-preview","calls":30,"tokens_in":934000,"tokens_out":21200,"tokens_thinking":0,"tokens_cached":510000,"cost_usd":0.1153,"estimated":false}],
         "by_chat":[{"session_id":"chat-trip","calls":20,"tokens_in":1200000,"tokens_out":31000,"tokens_thinking":9100,"tokens_cached":900000,"cost_usd":0.52,"estimated":false},
                    {"session_id":"","calls":22,"tokens_in":634000,"tokens_out":30200,"tokens_thinking":0,"tokens_cached":310000,"cost_usd":0.2142,"estimated":true}],
         "prices_as_of":"2026-10-26","cached_prices_as_of":"2026-10-27"}
        """
        return try! JSONDecoder().decode(UsageSummary.self, from: Data(json.utf8))
    }()

    @MainActor static func meter() -> UsageMeterEntry {
        let store = UsageMeterStore()
        store.apply(UsageChangedEvent(sessionID: "chat-trip", requestID: "r1",
                                      request: summary.byModel[0].totals, chat: summary.byChat[0].totals,
                                      today: summary.total))
        return store.request("r1")
    }
}

@MainActor
private func usagePreview() -> some View {
    VStack(alignment: .leading, spacing: 12) {
        UsageMeterLine(entry: UsagePreviewData.meter())
        UsageTotalLabel(entry: UsagePreviewData.meter())
        UsagePageView(model: UsagePageModel(client: nil, summary: UsagePreviewData.summary),
                      chatTitle: { $0 == "chat-trip" ? "Plan the Lisbon trip" : nil })
    }
    .padding(16)
    .frame(width: 760, height: 620)
}

#Preview("Usage · Light") { usagePreview().preferredColorScheme(.light) }
#Preview("Usage · Dark") { usagePreview().preferredColorScheme(.dark) }
#Preview("Usage · Reduce Motion") { usagePreview().forceReducedMotion() }
#endif
