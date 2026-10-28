//
//  WorkspaceInboxView.swift
//  AIAgentUI
//
//  Session 4 (Inbox pick A: list + detail). Everything that needs the owner across every
//  agent: questions (one equal button per answer, or a reply), approvals (the approval card
//  1b, unchanged: equal buttons, Esc = Deny, Return does nothing, host-owned 2:00 deny) and
//  finished results (journal sentence, why it failed, Run Again / Open Run / Dismiss). Rows
//  from Session 2's `inbox.list` answer with `inbox.act`; approval cards share one model per
//  approval with every other surface and never offer Always Allow. ↑/↓ move the selection.
//

import SwiftUI

struct InboxActions {
    var onAnswer: @MainActor (InboxRow, String) -> Void = { _, _ in }
    var onOpenRun: @MainActor (String) -> Void = { _ in }
    /// Session 2 runs the task again in the background; without it, a retry of the run.
    var onRunAgain: @MainActor (InboxRow) -> Void = { _ in }
    /// Session 2's Resume: the same task goes on with its whole history.
    var onResume: @MainActor (InboxRow) -> Void = { _ in }
    var onDismiss: @MainActor (InboxRow) -> Void = { _ in }
    /// A legacy `request_permission` note: plain Allow (true) / Deny (false).
    var onConfirm: @MainActor (InboxRow, Bool) -> Void = { _, _ in }
}

enum InboxCopy {
    static let empty = "Nothing needs you."
    static func outcomeTitle(_ outcome: String?) -> String {
        switch outcome {
        case "done": return "Succeeded"
        case "failed": return "Failed"
        case "stopped": return "Stopped by You"
        case "partial": return "Partly Succeeded"
        default: return "Finished"
        }
    }

    static func age(fromMs: Int, nowMs: Int) -> String {
        let seconds = max(nowMs - fromMs, 0) / 1_000
        if seconds < 60 { return "now" }
        if seconds < 3_600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3_600)h" }
        return "\(seconds / 86_400)d"
    }
}

struct WorkspaceInboxView: View {
    @Bindable var model: InboxListModel
    /// The live `tool.confirm` path; nil in previews (the card is drawn read-only).
    let responder: (any ApprovalResponding)?
    let actions: InboxActions
    /// Session 2: the background tasks still going (spend, Cap, Stop) and the cap new ones
    /// start with. nil hides them (previews, no engine).
    var running: InboxModel? = nil
    var caps: BackgroundCapStore? = nil

    static let runningTitle = "Running"

    /// "Nothing needs you." only when nothing is waiting *and* nothing runs.
    static func showsEmptyState(groupsEmpty: Bool, hasRunning: Bool) -> Bool {
        groupsEmpty && !hasRunning
    }

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @Environment(\.workspaceNowMs) private var fixedNowMs

    var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: 330)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inbox")
    }

    private var nowMs: Int { fixedNowMs ?? Int(Date().timeIntervalSince1970 * 1_000) }

    private var list: some View {
        VStack(spacing: 0) {
            BackgroundRunningReader(model: running) { hasRunning in
                if Self.showsEmptyState(groupsEmpty: model.groups.isEmpty, hasRunning: hasRunning) {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.fg3)
                        Text(InboxCopy.empty).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if staticRendering {
                    rows
                } else {
                    ScrollView { rows }
                        .focusable()
                        .onKeyPress(.downArrow) { move(1); return .handled }
                        .onKeyPress(.upArrow) { move(-1); return .handled }
                }
            }
            if let caps {
                BackgroundNewTaskCapRow(caps: caps).padding(8)
            }
        }
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(model.groups.filter { $0.kind != .result }) { group in groupRows(group) }
            if let running {
                BackgroundRunningSection(model: running) { count in
                    groupHeader(Self.runningTitle, count: count)
                }
            }
            ForEach(model.groups.filter { $0.kind == .result }) { group in groupRows(group) }
        }
        .padding(8)
    }

    @ViewBuilder private func groupRows(_ group: InboxGroup) -> some View {
        groupHeader(group.kind.groupTitle, count: group.rows.count)
        ForEach(group.rows) { row in
            rowView(row)
        }
    }

    private func groupHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title.uppercased())
            Spacer()
            Text(verbatim: "\(count)")
        }
        .font(Theme.Fonts.capsLabel)
        .tracking(Theme.Fonts.capsTracking)
        .foregroundStyle(Theme.fg3)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func rowView(_ row: InboxRow) -> some View {
        let selected = model.selectedID == row.id
        let style = Self.badge(row)
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: style.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(style.color)
                .frame(width: 24, height: 24)
                .background(style.color.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1).lineLimit(1)
                Text(verbatim: row.from).font(Theme.Fonts.caption).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(verbatim: InboxCopy.age(fromMs: row.createdMs, nowMs: nowMs))
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.fg3)
        }
        .padding(8)
        .background(selected ? Theme.accent.opacity(0.12) : Theme.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = row.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    static func badge(_ row: InboxRow) -> (symbol: String, color: Color) {
        switch row.kind {
        case .question: return ("questionmark.bubble", Theme.accent)
        case .approval:
            switch row.approvalCard?.risk.rawValue ?? row.approvalNote?.risk {
            case "high"?: return ("touchid", Theme.danger)
            case "low"?: return ("lock.shield", Theme.accent)
            default: return ("exclamationmark.triangle", Theme.warning)
            }
        case .result:
            switch row.outcome {
            case "done": return ("checkmark", Theme.success)
            case "failed": return ("xmark", Theme.danger)
            case "partial": return ("exclamationmark.triangle", Theme.warning)
            default: return ("stop.fill", Theme.statusIdle)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let row = model.selected {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: Self.heading(row)).font(Theme.Fonts.panelTitle).foregroundStyle(Theme.fg1)
                    HStack(spacing: 8) {
                        Label { Text(verbatim: row.workspaceID) } icon: { Image(systemName: "folder") }
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                        if row.background { WorkspaceChip("Background", color: Theme.info, symbol: "clock") }
                    }
                }
                switch row.kind {
                case .question: question(row)
                case .approval: approval(row)
                case .result: result(row)
                }
            }
            .padding(Theme.Spacing.l)
            .id(row.id)
        } else {
            Text(InboxCopy.empty).font(Theme.Fonts.body).foregroundStyle(Theme.fg2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func heading(_ row: InboxRow) -> String {
        switch row.kind {
        case .question: return "\(row.from) has a question"
        case .approval: return "\(row.from) needs approval"
        case .result: return row.from
        }
    }

    private func question(_ row: InboxRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: row.title)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.fg1)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.hoverBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.group))
            if !row.choices.isEmpty {
                HStack(spacing: 8) {
                    ForEach(row.choices, id: \.self) { choice in
                        Button(choice) { actions.onAnswer(row, choice) }
                            .buttonStyle(WorkspaceButtonStyle(small: false))
                    }
                }
            }
            openRun(row)
        }
    }

    /// Each approval answers on its own path: an approval-port card on the approval card
    /// (owner auth, Esc = Deny, host-owned 2:00 deny); a `request_permission` note with plain
    /// equal Deny / Allow; anything else (a computer-use task) on its own panel.
    @ViewBuilder private func approval(_ row: InboxRow) -> some View {
        if let card = row.approvalCard {
            if let responder, !staticRendering {
                ApprovalCardHost(model: WorkspaceApprovalCards.model(for: card, responder: responder), style: .inline)
                    .id(card.approvalId)
            } else {
                approvalSummary(title: card.title, detail: card.detail, risk: card.risk.rawValue, row: row)
            }
        } else if let note = row.approvalNote {
            approvalSummary(title: note.title, detail: note.detail, risk: note.risk, row: row)
            if note.boardCanAnswer {
                HStack(spacing: 8) {
                    Button("Deny") { actions.onConfirm(row, false) }
                        .buttonStyle(WorkspaceButtonStyle(small: false))
                    Button("Allow") { actions.onConfirm(row, true) }
                        .buttonStyle(WorkspaceButtonStyle(small: false))
                }
            } else {
                Text("Answer it on its approval card.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg2)
            }
        }
        openRun(row)
    }

    private func approvalSummary(title: String, detail: String, risk: String, row: InboxRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceChip(risk.uppercased(), color: Self.badge(row).color, symbol: Self.badge(row).symbol)
            Text(verbatim: ApprovalDisplayText.visible(title)).font(Theme.Fonts.rowTitle).foregroundStyle(Theme.fg1)
            if !detail.isEmpty {
                Text(verbatim: ApprovalDisplayText.visible(detail)).font(Theme.Fonts.mono).foregroundStyle(Theme.fg1)
                    .lineLimit(6)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            }
        }
        .padding(12)
        .modifier(WorkspaceCardSurface())
    }

    private func result(_ row: InboxRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceChip(InboxCopy.outcomeTitle(row.outcome), color: Self.badge(row).color, symbol: Self.badge(row).symbol)
            if let sentence = row.sentence {
                Text(verbatim: sentence).font(Theme.Fonts.body).foregroundStyle(Theme.fg1).textSelection(.enabled)
            }
            if let error = row.error, !error.isEmpty {
                Text(verbatim: ApprovalDisplayText.visible(error))
                    .font(Theme.Fonts.secondaryBody)
                    .foregroundStyle(Theme.fg2)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.insetFill, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            }
            if let note = row.note, !note.isEmpty {
                Text(verbatim: note).font(Theme.Fonts.secondaryBody).foregroundStyle(Theme.fg2)
                    .lineLimit(2).truncationMode(.tail)
            }
            HStack(spacing: 8) {
                if row.resumable {
                    Button { actions.onResume(row) } label: { Label("Resume", systemImage: "play") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                        .help("Goes on with the same task and its whole history")
                }
                if Self.offersRunAgain(row) {
                    Button { actions.onRunAgain(row) } label: { Label("Run Again", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                        .help(row.inboxBacked ? "Runs the same task again in the background" : "Runs the same task again")
                }
                if let runID = row.runID {
                    Button { actions.onOpenRun(runID) } label: { Label("Open Run", systemImage: "arrow.right") }
                        .buttonStyle(WorkspaceButtonStyle(fill: false))
                }
                Button("Dismiss") { actions.onDismiss(row) }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
            }
        }
    }

    /// Session 2's Run Again applies to any result; a run's own retry only to a failure.
    static func offersRunAgain(_ row: InboxRow) -> Bool {
        row.kind == .result && (row.inboxBacked || row.outcome == "failed")
    }

    @ViewBuilder private func openRun(_ row: InboxRow) -> some View {
        if let runID = row.runID {
            Button { actions.onOpenRun(runID) } label: { Label("Open Run", systemImage: "arrow.right") }
                .buttonStyle(WorkspaceButtonStyle(fill: false))
        }
    }

    private func move(_ delta: Int) {
        let ids = model.groups.flatMap(\.rows).map(\.id)
        guard !ids.isEmpty else { return }
        let current = model.selectedID.flatMap { ids.firstIndex(of: $0) } ?? 0
        model.selectedID = ids[min(max(current + delta, 0), ids.count - 1)]
    }
}
