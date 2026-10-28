//
//  RunUsage.swift
//  AIAgentUI
//
//  Session 7 (spec §21.2): what one run cost, in its inspector, from the backend's per-call
//  journal (`arch.run_usage`, protocol §5). Measured and estimated amounts stay apart; a call
//  whose cost isn't known is counted, never shown as free; a call that may have been charged
//  says so. Only the open run's inspector asks, when its state or its cost changes.
//

import SwiftUI

struct RunUsage: Decodable, Equatable, Sendable {
    struct ModelShare: Decodable, Equatable, Sendable {
        let model: String
        let calls: Int
        let usd: Decimal
    }

    let runID: String
    let calls: Int
    let measuredUSD: Decimal
    let estimatedUSD: Decimal
    let possiblyCharged: Int
    let unpriced: Int
    let models: [ModelShare]

    enum CodingKeys: String, CodingKey {
        case calls, models
        case runID = "run_id"
        case measuredUSD = "measured_usd"
        case estimatedUSD = "estimated_usd"
        case possiblyCharged = "possibly_charged_calls"
        case unpriced = "unpriced_calls"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runID = try c.decode(String.self, forKey: .runID)
        calls = try c.decode(Int.self, forKey: .calls)
        measuredUSD = try Self.amount(c, .measuredUSD)
        estimatedUSD = try Self.amount(c, .estimatedUSD)
        possiblyCharged = try c.decodeIfPresent(Int.self, forKey: .possiblyCharged) ?? 0
        unpriced = try c.decodeIfPresent(Int.self, forKey: .unpriced) ?? 0
        models = try c.decodeIfPresent([ModelShare].self, forKey: .models) ?? []
    }

    /// Amounts travel as exact decimal strings ("0.0042"), never as floats.
    private static func amount(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Decimal {
        let text = try c.decode(String.self, forKey: key)
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "not an amount")
        }
        return value
    }
}

extension RunUsage.ModelShare {
    enum CodingKeys: String, CodingKey { case model, calls, usd }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decode(String.self, forKey: .model)
        calls = try c.decode(Int.self, forKey: .calls)
        let text = try c.decode(String.self, forKey: .usd)
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(forKey: .usd, in: c, debugDescription: "not an amount")
        }
        usd = value
    }
}

enum RunUsageCopy {
    static let title = "USAGE"
    static let none = "No model calls yet."

    static func money(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        // Small runs cost fractions of a cent: show enough digits that they don't read as $0.
        let small = number.compare(NSDecimalNumber(value: 1)) == .orderedAscending
        formatter.minimumFractionDigits = small ? 4 : 2
        formatter.maximumFractionDigits = small ? 4 : 2
        return "$" + (formatter.string(from: number) ?? number.stringValue)
    }

    static func summary(_ usage: RunUsage) -> String {
        guard usage.calls > 0 else { return none }
        var parts = ["\(usage.calls) model \(usage.calls == 1 ? "call" : "calls")",
                     "\(money(usage.measuredUSD)) measured"]
        if usage.estimatedUSD > 0 { parts.append("about \(money(usage.estimatedUSD)) estimated") }
        return parts.joined(separator: " · ")
    }

    static func possiblyCharged(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 call ended early and may have been charged."
            : "\(count) calls ended early and may have been charged."
    }

    static func unpriced(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 call has no known cost, so the total leaves it out."
            : "\(count) calls have no known cost, so the total leaves them out."
    }

    /// One line per model, only when the run used more than one.
    static func byModel(_ usage: RunUsage) -> [String] {
        guard usage.models.count > 1 else { return [] }
        return usage.models.map {
            "\($0.model) · \($0.calls) \($0.calls == 1 ? "call" : "calls") · \(money($0.usd))"
        }
    }
}

@MainActor
protocol RunUsageClient: AnyObject {
    func runUsageRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String
}

#if os(macOS)
extension IPCClient: RunUsageClient {
    func runUsageRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        try await sendRunRPC(method: method, params: params)
    }
}
#endif

/// Set once by the Workspaces window's live services; nil in previews and tests.
@MainActor
enum RunUsageSource {
    static weak var client: RunUsageClient?
}

@MainActor
@Observable
final class RunUsageModel {
    private(set) var usage: RunUsage?
    private let client: RunUsageClient?

    init(client: RunUsageClient?) { self.client = client }

    /// A backend without `arch.run_usage`, or any failure, leaves the section hidden: the
    /// header's cost chip still shows the run's total.
    func load(_ runID: RunID) async {
        guard let client else { return }
        guard let content = try? await client.runUsageRPC("arch.run_usage", ["run_id": AnyCodable(runID)]),
              let decoded = try? JSONDecoder().decode(RunUsage.self, from: Data(content.utf8)),
              decoded.runID == runID else { return }
        if usage != decoded { usage = decoded }
    }
}

struct RunUsageSection: View {
    let runID: RunID
    /// Changes when the run moves on (its state or its cost): the only times it asks again.
    let refreshKey: String
    @State private var model: RunUsageModel

    @MainActor
    init(runID: RunID, refreshKey: String, client: RunUsageClient? = RunUsageSource.client) {
        self.runID = runID
        self.refreshKey = refreshKey
        _model = State(initialValue: RunUsageModel(client: client))
    }

    var body: some View {
        Group {
            if let usage = model.usage {
                VStack(alignment: .leading, spacing: 4) {
                    Text(RunUsageCopy.title)
                        .font(Theme.Fonts.capsLabel)
                        .tracking(Theme.Fonts.capsTracking)
                        .foregroundStyle(Theme.fg3)
                    Text(RunUsageCopy.summary(usage))
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.fg1)
                    ForEach(RunUsageCopy.byModel(usage), id: \.self) { line in
                        Text(verbatim: line).font(Theme.Fonts.footnote).foregroundStyle(Theme.fg2)
                    }
                    ForEach([RunUsageCopy.possiblyCharged(usage.possiblyCharged),
                             RunUsageCopy.unpriced(usage.unpriced)].compactMap { $0 }, id: \.self) { line in
                        Label { Text(line) } icon: { Image(systemName: "exclamationmark.circle") }
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.ink(\.warning))
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Usage")
            }
        }
        .task(id: "\(runID)|\(refreshKey)") { await model.load(runID) }
    }
}

#if DEBUG
@MainActor
private final class PreviewRunUsage: RunUsageClient {
    func runUsageRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        #"{"run_id":"run-demo-1","calls":14,"measured_usd":"0.0412","estimated_usd":"0.0031","possibly_charged_calls":1,"unpriced_calls":1,"models":[{"model":"gemini-3.6-flash","calls":12,"usd":"0.0398"},{"model":"gemini-embedding-001","calls":2,"usd":"0.0014"}]}"#
    }
}

#Preview("Run usage · light") {
    RunUsageSection(runID: "run-demo-1", refreshKey: "1", client: PreviewRunUsage())
        .frame(width: 410).redesignPreviewCanvas().preferredColorScheme(.light)
}

#Preview("Run usage · dark") {
    RunUsageSection(runID: "run-demo-1", refreshKey: "1", client: PreviewRunUsage())
        .frame(width: 410).redesignPreviewCanvas().preferredColorScheme(.dark)
}

#Preview("Run usage · Reduce Motion") {
    RunUsageSection(runID: "run-demo-1", refreshKey: "1", client: PreviewRunUsage())
        .frame(width: 410).redesignPreviewCanvas().forceReducedMotion()
}
#endif
