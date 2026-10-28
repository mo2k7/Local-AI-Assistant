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

    static func outcomeLabel(_ outcome: String?) -> String { InboxNotifier.outcomeLabel(outcome) }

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
                    SettingsGroup(title: "Running") { BackgroundRunningRows(model: model) }
                }
                ForEach(model.groups.filter { $0.id == "result" }) { group in itemGroup(group) }
                SettingsGroup(title: "New Background Tasks") { BackgroundNewTaskCapRow(caps: caps) }
            }
            .padding(Theme.Spacing.l)
        }
        .background(Theme.panelBackground)
        .task { await model.reload() }
    }

    private func itemGroup(_ group: InboxModel.Group) -> some View {
        SettingsGroup(title: group.title) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                ForEach(group.items) { item in row(item) }
            }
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

    enum ResultAction: Equatable { case dismiss, resume, runAgain }

    /// A result's buttons in order: Resume comes before Run Again when the task can go on.
    static func resultActions(_ result: InboxResultWire?) -> [ResultAction] {
        result?.resumable == true ? [.dismiss, .resume, .runAgain] : [.dismiss, .runAgain]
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
                if let note = result?.note {  // backend-written: plain text, two lines at most
                    Text(verbatim: note)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                EqualButtonRow(Self.resultActions(result).map { action in
                    switch action {
                    case .dismiss:
                        return .init(id: "dismiss", title: "Dismiss", icon: .x, role: .deny) {
                            Task { await model.dismiss(id: item.id) }
                        }
                    case .resume:
                        return .init(id: "resume", title: "Resume", icon: .play) {
                            Task { await model.resume(id: item.id) }
                        }
                    case .runAgain:
                        return .init(id: "again", title: "Run Again", icon: .rerun) {
                            Task { await model.runAgain(id: item.id) }
                        }
                    }
                }, escapeTriggersDeny: false)
            }
            .padding(Theme.Spacing.m)
        }
    }
}
