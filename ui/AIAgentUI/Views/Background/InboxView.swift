//
//  InboxView.swift
//  AIAgentUI
//
//  Session 2 · The Inbox: every question, approval and finished result from all agents
//  (docs/skills-inbox-protocol.md §2), grouped Questions · Approvals · Results. An approval is
//  the real approval card (shared with the chat through `ApprovalCardRegistry`, answered with
//  `tool.confirm`, Touch ID for high risk, Esc denies); a question has one equal-weight button
//  per choice; a result offers Run Again and Dismiss. Return presses nothing. Between what needs
//  you and the results, the Running group lists each background task still going with its
//  spend, a Cap menu (`run.budget`) and Stop; the last group sets the cap new background tasks
//  start with (the owner's "routine budgets").
//

import SwiftUI

struct InboxView: View {
    @ObservedObject var model: InboxModel
    var responder: ApprovalResponding?
    @ObservedObject var caps: BackgroundCapStore = .shared

    static let emptyCopy = "Nothing needs you. Questions, approvals and results from your tasks "
        + "show up here."
    static let newTaskCapCopy = "Run in Background starts each task with this cap. When a task "
        + "reaches it, it asks here before spending more."
    /// How often an open Inbox refreshes the Running group's spend.
    static let followInterval: Duration = .seconds(5)

    static func outcomeLabel(_ outcome: String?) -> String { InboxNotifier.outcomeLabel(outcome) }

    static func runningLabel(_ state: String) -> String {
        switch state {
        case "needs_you": return "Needs You"
        case "queued": return "Waiting to Start"
        default: return "Working"
        }
    }

    static func summary(open: Int, running: Int) -> String {
        let needs = open == 0 ? "Nothing needs you" : open == 1 ? "1 needs you" : "\(open) need you"
        let back = running == 0 ? "" : running == 1 ? " · 1 running in the background"
            : " · \(running) running in the background"
        return needs + back
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Inbox")
                        .font(Theme.Fonts.paneTitle)
                        .foregroundStyle(Theme.fg1)
                        .accessibilityAddTraits(.isHeader)
                    Text(Self.summary(open: model.openCount, running: model.runningBackground))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                }
                if let error = model.errorMessage {
                    SettingsNoticeRow(text: error, icon: .warn)
                }
                if model.groups.isEmpty && model.running.isEmpty {
                    SettingsCard { SettingsNoticeRow(text: Self.emptyCopy, icon: .bell) }
                }
                ForEach(model.groups.filter { $0.id != "result" }) { group in itemGroup(group) }
                if !model.running.isEmpty {
                    SettingsGroup(title: "Running") {
                        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                            ForEach(model.running) { task in runningRow(task) }
                        }
                    }
                }
                ForEach(model.groups.filter { $0.id == "result" }) { group in itemGroup(group) }
                SettingsGroup(title: "New Background Tasks") {
                    SettingsFormRow(label: "Cap for new background tasks", sub: Self.newTaskCapCopy) {
                        SettingsMenuPicker(title: "Cap for new background tasks", selection: $caps.cap,
                                           options: BackgroundCap.choices, tag: { $0.usd },
                                           label: { $0.id })
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .background(Theme.panelBackground)
        .task {
            await model.reload()
            await model.followRunning(every: Self.followInterval)
        }
    }

    private func itemGroup(_ group: InboxModel.Group) -> some View {
        SettingsGroup(title: group.title) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                ForEach(group.items) { item in row(item) }
            }
        }
    }

    private func runningRow(_ task: InboxRunningWire) -> some View {
        let needsYou = task.state == "needs_you"
        return SettingsCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(task.title)
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    CapsuleBadge(Self.runningLabel(task.state),
                                 color: needsYou ? Theme.warning : Theme.info,
                                 icon: needsYou ? .bell : .clock, size: .small)
                }
                HStack(spacing: Theme.Spacing.s) {
                    Text(BackgroundCap.spend(cost: task.costUSD, cap: task.budget.maxCostUSD))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    SettingsMenuPicker(
                        title: "Cap for \(task.title)",
                        selection: Binding(
                            get: { task.budget.maxCostUSD },
                            set: { usd in Task { await model.setCap(runID: task.runID, usd: usd) } }),
                        options: BackgroundCap.choices(spent: task.costUSD,
                                                       current: task.budget.maxCostUSD),
                        tag: { $0.usd }, label: { $0.id })
                    Button { Task { await model.stop(runID: task.runID) } } label: {
                        Label("Stop", systemImage: IconKey.stop.systemName)
                    }
                    .buttonStyle(NeutralButtonStyle())
                    .accessibilityLabel("Stop \(task.title)")
                }
            }
            .padding(Theme.Spacing.m)
        }
    }

    @ViewBuilder
    private func row(_ item: InboxItemWire) -> some View {
        switch item.kind {
        case "approval":
            approvalRow(item)
        case "question":
            questionRow(item)
        default:
            resultRow(item)
        }
    }

    private func heading(_ item: InboxItemWire) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(item.title)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(Theme.fg1)
                .lineLimit(2)
            Spacer(minLength: 0)
            if item.background {
                CapsuleBadge("Background", color: Theme.info, icon: .clock, size: .small)
            }
        }
    }

    @ViewBuilder
    private func approvalRow(_ item: InboxItemWire) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            heading(item)
            if let request = InboxModel.approvalRequest(for: item) {
                ApprovalCardHost(
                    model: ApprovalCardRegistry.shared.model(
                        for: request, responder: responder ?? AppState.shared.ipcClientForSkillsInbox),
                    style: .inline)
            }
        }
    }

    private func questionRow(_ item: InboxItemWire) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                heading(item)
                Text(item.question?.text ?? "")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.fg1)
                    .fixedSize(horizontal: false, vertical: true)
                EqualButtonRow((item.question?.choices ?? []).map { choice in
                    EqualButtonRow.Item(id: choice, title: choice,
                                        role: choice == "Stop" ? .deny : .neutral) {
                        Task { await model.answer(id: item.id, choice: choice) }
                    }
                }, escapeTriggersDeny: false)
            }
            .padding(Theme.Spacing.m)
        }
    }

    private func resultRow(_ item: InboxItemWire) -> some View {
        let result = item.result
        let problem = result?.outcome != "done" || result?.error != nil
        return SettingsCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                heading(item)
                HStack(spacing: Theme.Spacing.s) {
                    CapsuleBadge(Self.outcomeLabel(result?.outcome),
                                 color: problem ? Theme.warning : Theme.success,
                                 icon: problem ? .warn : .checkCircle, size: .small)
                    if let retry = result?.retriedBy {
                        Text("Retrying as \(retry.suffix(6))…")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                    }
                }
                if let text = result?.error ?? result?.sentence {
                    Text(text)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(problem ? Theme.fg1 : Theme.fg2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                EqualButtonRow([
                    .init(id: "dismiss", title: "Dismiss", icon: .x, role: .deny) {
                        Task { await model.dismiss(id: item.id) }
                    },
                    .init(id: "again", title: "Run Again", icon: .rerun) {
                        Task { await model.runAgain(id: item.id) }
                    },
                ], escapeTriggersDeny: false)
            }
            .padding(Theme.Spacing.m)
        }
    }
}
