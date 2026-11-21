//
//  PlanReviewSheets.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): the sheets over the window. Touch ID (the system prompt is
//  up; Cancel returns to the review without answering), Applying, the result, and Cancelled.
//  None of them decides anything: the card's model and the backend do.
//

import SwiftUI

struct PlanReviewSheetOverlay: View {
    @ObservedObject var model: PlanReviewModel
    /// Re-renders when the apply's task finishes (Open Receipt).
    @ObservedObject private var tasks = TaskEventRouter.shared
    let sheet: PlanReviewModel.Sheet

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Theme.panelBackground.opacity(0.62))
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                switch sheet {
                case .auth: auth
                case .applying: applying
                case .finished(let outcome): finished(outcome)
                case .declined: declined
                }
            }
            .padding(22)
            .frame(width: PlanReviewMetrics.sheetWidth)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
                .fill(Theme.inputBackground))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
                .strokeBorder(Theme.depthFloatingStroke, lineWidth: Theme.Size.hairline))
            .themeShadow(.floating)
            .themeShadow(PlanReviewMetrics.sheetLiftShadow)
            .transition(.riseIn())
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    // MARK: Touch ID

    private var auth: some View {
        Group {
            VStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.danger.tint(8))
                    Circle().strokeBorder(Theme.danger.tint(45), lineWidth: 1.5)
                    Icon(.finger, size: 30, weight: .regular)
                        .foregroundStyle(Theme.ink(\.danger, share: 0.8))
                }
                .frame(width: 64, height: 64)
                .scanning()
                .accessibilityHidden(true)
                Text(PlanReviewCopy.authTitle(model.plan.count))
                    .font(PlanReviewMetrics.Fonts.sheetTitle)
                Text(PlanReviewCopy.authText(trash: model.plan.trashCount))
                    .font(PlanReviewMetrics.Fonts.sheetText)
                    .foregroundStyle(Theme.fg2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            // The system prompt offers the password itself; this only backs out.
            sheetButtons([
                .init(id: "plan.auth.cancel", title: PlanReviewCopy.cancel, role: .deny) { model.cancelOwnerAuth() },
            ])
        }
    }

    // MARK: Applying

    private var applying: some View {
        Group {
            HStack(spacing: 10) {
                PlanReviewSpinner()
                Text(PlanReviewCopy.applying)
                    .font(PlanReviewMetrics.Fonts.sheetTitle)
                Spacer(minLength: 0)
                Text(PlanReviewCopy.applyingCount(model.plan.count))
                    .font(PlanReviewMetrics.Fonts.sheetCount)
                    .foregroundStyle(Theme.fg2)
            }
            // The backend reports no per-op progress: an indeterminate bar, never a made-up count.
            PlanReviewIndeterminateBar()
            Text(PlanReviewCopy.applyingNow)
                .font(PlanReviewMetrics.Fonts.sheetNow)
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
            if model.onStop != nil {
                sheetButtons([
                    .init(id: "plan.stop", title: PlanReviewCopy.stop, icon: .stop, role: .neutral) { model.stop() },
                ], escapeCancels: false)
            }
        }
    }

    // MARK: Result

    @ViewBuilder
    private func finished(_ outcome: PlanReviewApplyOutcome) -> some View {
        switch outcome.kind {
        case .applied(let counts):
            resultHeader(icon: .checkCircle, size: 18, tone: Theme.success,
                         title: PlanReviewCopy.applied(counts, total: model.plan.count),
                         time: outcome.elapsed.map(PlanReviewCopy.seconds))
            if let counts {
                factGrid(appliedFacts(counts))
                sheetText(counts.failed == 0 && counts.skipped == 0
                          ? PlanReviewCopy.allFinished
                          : PlanReviewCopy.someProblems(failed: counts.failed, skipped: counts.skipped))
            } else {
                sheetText(PlanReviewCopy.countsUnread)
            }
            let receiptTask = Self.receiptTask(outcome, isFinished: tasks.isFinished)
            let undoTask = Self.undoTask(receiptTask: receiptTask, appliedCount: counts?.applied,
                                        supportsUndo: ReceiptFeatures.filesUndo())
            sheetButtons([
                .init(id: "plan.undoAll", title: PlanReviewCopy.undoAll, icon: .undo,
                      isEnabled: undoTask != nil,
                      help: undoTask == nil ? PlanReviewCopy.undoUnavailable : PlanReviewCopy.reviewUndo) {
                    if let undoTask {
                        Task {
                            await ReceiptCenter.shared.openReceipt(taskID: undoTask,
                                                                   state: .init(confirmingUndoAll: true))
                        }
                    }
                },
                .init(id: "plan.receipt", title: PlanReviewCopy.openReceipt, icon: .receipt,
                      isEnabled: receiptTask != nil,
                      help: receiptTask == nil ? PlanReviewCopy.receiptUnavailable : PlanReviewCopy.openReceipt) {
                    if let receiptTask { Task { await ReceiptCenter.shared.openReceipt(taskID: receiptTask) } }
                },
                .init(id: "plan.close", title: PlanReviewCopy.close, role: .deny) { model.close() },
            ])
        case .failed(let message):
            resultHeader(icon: .x, size: 16, tone: Theme.fg2, title: PlanReviewCopy.notApplied,
                         time: outcome.elapsed.map(PlanReviewCopy.seconds))
            if !message.isEmpty { sheetText(ApprovalDisplayText.visible(message)) }
            sheetButtons([
                .init(id: "plan.close", title: PlanReviewCopy.close, role: .deny) { model.close() },
            ])
        }
    }

    /// The task whose receipt Open Receipt shows: only once it finished, on a backend with receipts.
    static func receiptTask(_ outcome: PlanReviewApplyOutcome, isFinished: (UUID) -> Bool,
                            taskForRequest: @MainActor (String) -> UUID? = { TaskEventRouter.shared.taskID(forRequest: $0) }) -> UUID? {
        guard ReceiptFeatures.taskReceipt(), let request = outcome.requestID,
              let id = taskForRequest(request), isFinished(id) else { return nil }
        return id
    }

    static func undoTask(receiptTask: UUID?, appliedCount: Int?, supportsUndo: Bool) -> UUID? {
        guard supportsUndo, appliedCount != 0 else { return nil }
        return receiptTask
    }

    private func appliedFacts(_ counts: PlanReviewApplyOutcome.Counts) -> [(String, String, Color)] {
        guard counts.failed == 0, counts.skipped == 0 else {
            return [
                (PlanReviewCopy.appliedFact, "\(counts.applied)", Theme.fg1),
                (PlanReviewCopy.failedFact, "\(counts.failed)", counts.failed > 0 ? PlanReviewColors.dangerInk : Theme.fg1),
                (PlanReviewCopy.skippedFact, "\(counts.skipped)", counts.skipped > 0 ? PlanReviewColors.warningInk : Theme.fg1),
            ]
        }
        // Every op succeeded, so the plan's own counts are what happened.
        let plan = model.plan
        return [
            (PlanReviewCopy.moved, "\(plan.count(.move) + plan.count(.rename))", Theme.fg1),
            (PlanReviewCopy.renamed, "\(plan.count(.rename))", Theme.fg1),
            (PlanReviewCopy.copied, "\(plan.count(.copy))", Theme.fg1),
            (PlanReviewCopy.toTrash, "\(plan.trashCount)", Theme.fg1),
        ]
    }

    // MARK: Cancelled

    private var declined: some View {
        Group {
            resultHeader(icon: .x, size: 16, tone: Theme.fg2, title: PlanReviewCopy.cancelled, time: nil)
            sheetText(model.applyCard?.deniedByAuthFailure == true
                      ? (model.applyCard?.statusText ?? PlanReviewCopy.cancelledText)
                      : PlanReviewCopy.cancelledText)
            sheetButtons([
                .init(id: "plan.reopen", title: PlanReviewCopy.reopenPlan, role: .neutral) { model.reopen() },
                .init(id: "plan.close", title: PlanReviewCopy.close, role: .deny) { model.close() },
            ])
        }
    }

    // MARK: Pieces

    private func resultHeader(icon: IconKey, size: CGFloat, tone: Color, title: String, time: String?) -> some View {
        HStack(spacing: 10) {
            Icon(icon, size: size, weight: .semibold)
                .foregroundStyle(tone)
            Text(title)
                .font(PlanReviewMetrics.Fonts.sheetTitle)
            Spacer(minLength: 0)
            if let time {
                Text(time)
                    .font(PlanReviewMetrics.Fonts.sheetCount)
                    .foregroundStyle(Theme.fg2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func factGrid(_ facts: [(String, String, Color)]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(facts, id: \.0) { key, value, color in
                GridRow {
                    Text(key).foregroundStyle(Theme.fg2).frame(width: 96, alignment: .leading)
                        .planReviewLineHeight(1.4, size: 12.5)
                    Text(value).foregroundStyle(color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .planReviewLineHeight(1.4, size: 12.5)
                }
            }
        }
        .font(PlanReviewMetrics.Fonts.sheetText)
    }

    private func sheetText(_ text: String) -> some View {
        Text(text)
            .font(PlanReviewMetrics.Fonts.sheetText)
            .foregroundStyle(Theme.fg2)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Equal-weight sheet buttons (30 pt, radius 8, 600 12.5). Esc runs the `.deny` item.
    private func sheetButtons(_ items: [EqualButtonRow.Item], escapeCancels: Bool = true) -> some View {
        EqualButtonRow(items, height: Theme.Size.sheetButton, cornerRadius: 8,
                       font: PlanReviewMetrics.Fonts.sheetButton, spacing: 8,
                       allowsKeyboardActivation: false, escapeTriggersDeny: escapeCancels)
    }
}

/// 14 pt ring spinner (`prSpin .8s`); still under Reduce Motion.
struct PlanReviewSpinner: View {
    @ReducedMotion private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.accent.tint(25), lineWidth: 2)
            Circle().trim(from: 0, to: 0.25)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
        }
        .frame(width: 12, height: 12)
        .padding(1)
        .onAppear {
            guard let loop = Motion.loop(.linear(duration: Motion.spinnerPeriod).repeatForever(autoreverses: false), reduceMotion: reduceMotion) else { return }
            withAnimation(loop) { spinning = true }
        }
        .accessibilityHidden(true)
    }
}

/// The 6 pt progress track with a sliding segment (no progress is reported). Under Reduce
/// Motion the segment stays still.
struct PlanReviewIndeterminateBar: View {
    @ReducedMotion private var reduceMotion
    @State private var phase = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Theme.fg1.opacity(0.08))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: width * 0.3)
                        .offset(x: phase ? width * 0.7 : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
        .frame(height: 6)
        .onAppear {
            guard let loop = Motion.loop(.easeInOut(duration: 1.2).repeatForever(autoreverses: true), reduceMotion: reduceMotion) else { return }
            withAnimation(loop) { phase = true }
        }
        .accessibilityHidden(true)
    }
}
