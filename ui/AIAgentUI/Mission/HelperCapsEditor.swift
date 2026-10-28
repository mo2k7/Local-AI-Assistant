//
//  HelperCapsEditor.swift
//  AIAgentUI
//
//  Session 3, lead + workers: the budgets for the agents a chat starts (docs/mission-protocol.md
//  §2 `spend.helper_caps`), edited beside the daily limit. Each agent spends at most the first,
//  all the agents of one chat request together at most the second; both on by default ($0.50
//  and $2.00). Lowering applies at once; raising or turning one off asks for Touch ID first.
//

import SwiftUI

@MainActor
@Observable
final class HelperCapsEditor {
    @ObservationIgnored private let client: MissionClient?
    /// Also says what happened as a toast: the popover may close while Touch ID is up.
    @ObservationIgnored private let onMessage: @MainActor (String) -> Void
    private(set) var caps: HelperCaps?
    private(set) var message: String?
    private(set) var saving = false
    var draftPerHelper: Double?
    var draftPerRequest: Double?

    init(client: MissionClient?, onMessage: @escaping @MainActor (String) -> Void = { _ in }) {
        self.client = client
        self.onMessage = onMessage
    }

    func load() async {
        guard let client, let loaded = try? await client.helperCaps() else { return }
        caps = loaded
        draftPerHelper = loaded.perHelperUSD
        draftPerRequest = loaded.perRequestUSD
    }

    func save() async {
        guard let client, let current = caps, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await client.setHelperCaps(
                HelperCaps(perHelperUSD: draftPerHelper, perRequestUSD: draftPerRequest), current: current)
            caps = HelperCaps(perHelperUSD: saved.perHelperUSD, perRequestUSD: saved.perRequestUSD)
            message = Self.summary(saved)
        } catch {
            draftPerHelper = current.perHelperUSD
            draftPerRequest = current.perRequestUSD
            message = "Nothing changed. The budgets stay as they were."
        }
        if let message { onMessage(message) }
    }

    static let agentsOff = "Agents off: chats won't start helper agents. Set an amount above $0 to allow them."

    /// Why the typed budgets can't be saved, shown beside them; nil when they can. 0 is valid:
    /// the strictest setting (no helper agents). Nothing is ever clamped or silently ignored.
    static func problem(perHelper: Double?, perRequest: Double?) -> String? {
        let bad = [perHelper, perRequest].contains { value in value.map { $0 < 0 || !$0.isFinite } ?? false }
        return bad ? "A budget can't be below $0. Use 0 to turn helper agents off." : nil
    }

    var problem: String? { Self.problem(perHelper: draftPerHelper, perRequest: draftPerRequest) }

    var canSave: Bool { caps != nil && !saving && problem == nil }

    static func summary(_ caps: HelperCaps) -> String {
        if caps.perHelperUSD == 0 || caps.perRequestUSD == 0 { return agentsOff }
        switch (caps.perHelperUSD, caps.perRequestUSD) {
        case (nil, nil):
            return "Agent budgets are off. The daily limit still applies."
        case let (helper?, total?):
            return String(format: "Each agent up to $%.2f, one request's agents up to $%.2f.", helper, total)
        case let (helper?, nil):
            return String(format: "Each agent up to $%.2f, no total per request.", helper)
        case let (nil, total?):
            return String(format: "No budget per agent, one request's agents up to $%.2f.", total)
        }
    }
}

/// The agent budgets, shown in the daily-limit popover below the limit.
struct HelperCapsSection: View {
    @State private var editor: HelperCapsEditor

    init(mission: MissionClient?, onMessage: @escaping @MainActor (String) -> Void = { _ in }) {
        _editor = State(initialValue: HelperCapsEditor(client: mission, onMessage: onMessage))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Agent Budgets").font(Theme.Fonts.sheetTitle).foregroundStyle(Theme.fg1)
            row("Each agent", value: $editor.draftPerHelper)
            row("One request's agents", value: $editor.draftPerRequest)
            Text("For agents the chat starts to split a task. An agent that reaches its budget stops, and the chat says its answer was cut short. 0 turns helper agents off; empty means no budget. Raising or removing a budget asks for Touch ID.")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = editor.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.warning.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let message = editor.message {
                Text(verbatim: message)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Set Budgets") { Task { await editor.save() } }
                .buttonStyle(WorkspaceButtonStyle(small: false))
                .disabled(!editor.canSave)
        }
        .task { await editor.load() }
    }

    private func row(_ title: LocalizedStringKey, value: Binding<Double?>) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Theme.fg2).frame(width: 130, alignment: .leading)
            Text("$").foregroundStyle(Theme.fg2)
            TextField("No budget", value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
        }
        .font(Theme.Fonts.body)
    }
}

#if DEBUG
@MainActor
private final class PreviewBudgetTransport: MissionTransport {
    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        #"{"per_helper_usd": 0.5, "per_request_usd": 2.0}"#
    }
}

@MainActor
private func previewSection() -> some View {
    HelperCapsSection(mission: MissionClient(transport: PreviewBudgetTransport(), ownerAuth: {}))
        .padding(Theme.Spacing.l)
        .frame(width: 300)
        .redesignPreviewCanvas()
}

#Preview("HelperCapsSection · Light") { previewSection().preferredColorScheme(.light) }
#Preview("HelperCapsSection · Dark") { previewSection().preferredColorScheme(.dark) }
#Preview("HelperCapsSection · Reduce Motion") { previewSection().preferredColorScheme(.light).forceReducedMotion() }
#endif
