//
//  BackgroundRunningViews.swift
//  AIAgentUI
//
//  Session 2 · The background tasks still going and the cap new ones start with (the owner's
//  "routine budgets"), as pieces any Inbox hosts under its own heading: the Inbox window
//  (`InboxView`) and the workspace sidebar's Inbox (Session 4). Compact enough for a 330 pt
//  list column. While shown, the rows refresh the spend every 5 s (`followRunning`).
//

import SwiftUI

/// Each running background task: title and state, spend, a Cap menu (`run.budget`, other caps
/// kept, never below what it spent) and Stop (`run.stop`). Show it while `model.running` isn't
/// empty; it keeps the spend fresh as long as it is on screen.
struct BackgroundRunningRows: View {
    @ObservedObject var model: InboxModel
    var followInterval: Duration = .seconds(5)

    static func stateLabel(_ state: String) -> String {
        switch state {
        case "needs_you": return "Needs You"
        case "queued": return "Waiting to Start"
        default: return "Working"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            ForEach(model.running) { task in row(task) }
        }
        .task { await model.followRunning(every: followInterval) }
    }

    private func row(_ task: InboxRunningWire) -> some View {
        let needsYou = task.state == "needs_you"
        return SettingsCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Text(task.title)
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    CapsuleBadge(Self.stateLabel(task.state),
                                 color: needsYou ? Theme.warning : Theme.info,
                                 icon: needsYou ? .bell : .clock, size: .small)
                }
                if let note = task.note {  // backend-written: plain text, two lines at most
                    Text(verbatim: note)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                HStack(spacing: Theme.Spacing.s) {
                    Text(BackgroundCap.spend(cost: task.costUSD, cap: task.budget.maxCostUSD))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.fg2)
                        .monospacedDigit()
                        .lineLimit(1)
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
                    .buttonStyle(SmallNeutralButtonStyle())
                    .accessibilityLabel("Stop \(task.title)")
                }
            }
            .padding(Theme.Spacing.m)
        }
    }
}

/// `BackgroundRunningRows` under the host's own header, only while a task runs. It observes the
/// model itself, so it appears and disappears even when the host's own list didn't change.
struct BackgroundRunningSection<Header: View>: View {
    @ObservedObject var model: InboxModel
    @ViewBuilder var header: (_ count: Int) -> Header

    var body: some View {
        if !model.running.isEmpty {
            header(model.running.count)
            BackgroundRunningRows(model: model)
        }
    }
}

/// Hands `content` whether a background task runs, re-rendering when that changes (a host's
/// empty state must not hide a running task). A nil model never runs anything.
struct BackgroundRunningReader<Content: View>: View {
    let model: InboxModel?
    @ViewBuilder var content: (_ hasRunning: Bool) -> Content

    var body: some View {
        if let model {
            Observed(model: model, content: content)
        } else {
            content(false)
        }
    }

    private struct Observed: View {
        @ObservedObject var model: InboxModel
        let content: (Bool) -> Content
        var body: some View { content(!model.running.isEmpty) }
    }
}

/// The cap Run in Background gives each new task (remembered; No Cap by default).
struct BackgroundNewTaskCapRow: View {
    @ObservedObject var caps: BackgroundCapStore

    static let title = "Cap for new background tasks"
    static let copy = "Run in Background starts each task with this cap. When a task reaches it, "
        + "it asks in the Inbox before spending more."

    var body: some View {
        SettingsFormRow(label: Self.title, sub: Self.copy) {
            SettingsMenuPicker(title: Self.title, selection: $caps.cap,
                               options: BackgroundCap.choices, tag: { $0.usd }, label: { $0.id })
        }
    }
}
