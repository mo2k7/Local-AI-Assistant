//
//  WorkspacePreviews.swift
//  AIAgentUI
//
//  Session 4. Every workspace view in light, dark and Reduce Motion (redesign rule 10), on
//  the demo runs. Previews only; nothing here ships.
//

#if DEBUG
import SwiftUI

@MainActor
enum PreviewWorkspace {
    private final class AllowAuth: OwnerAuthorizing {
        func authorize(reason: String) async -> Bool { true }
    }

    static let store = RunFixtures.demoStore()

    static func environment() -> WorkspaceEnvironment {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth())
        workspaces.addFolder("/Users/owner/Code/Ledger App")
        let env = WorkspaceEnvironment(store: store, client: PreviewRunsClient(), workspaces: workspaces, grantFolder: { _ in })
        env.navigation.destination = .board("ledger-app")
        env.reconcile()
        env.select("run-demo-1")
        return env
    }

    static func steering(target: Bool) -> SteeringController {
        let controller = SteeringController(sender: PreviewSteerSender())
        if target, let entry = store.entry("run-demo-2") { controller.select(RunPresentation.targetInfo(entry.snapshot)) }
        controller.draft = "Prefer refurbished if under $1,300"
        return controller
    }

    static var timeline: [RunTimelineItem] {
        RunPresentation.timeline(events: store.entry("run-demo-1")?.events ?? [], isLive: true)
    }

    static var commandRows: some View {
        let items: [RunTimelineItem] = [
            .tool(id: "start", name: "shell", status: "executing", summary: "swift test --filter InvoiceTests"),
            .tool(id: "end", name: "shell", status: "success", summary: "All 8 invoice tests passed."),
            .tool(id: "failure", name: "shell", status: "failed", summary: "The requested folder is unavailable.")
        ]
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            ForEach(items.compactMap(RunCommandUpdate.init)) { RunCommandUpdateRow(update: $0) }
        }
        .frame(width: 360)
    }

    static func inbox() -> InboxListModel {
        let model = InboxListModel()
        model.update(RunInboxSource.rows(store: store))
        return model
    }

    static func totals() -> MissionTotalsModel {
        let totals = MissionTotalsModel()
        totals.refresh(store: store)
        return totals
    }

    static let comparison = RunComparison(
        a: ComparedRun(runID: "a", task: "Fix failing invoice tests", state: .done, model: nil, tokens: 18_400, costUSD: 0.21,
                       durationMs: 312_000, filesTouched: 3, approvals: 0, steps: 7, answer: "Use Decimal."),
        b: ComparedRun(runID: "b", task: "Fix failing invoice tests", state: .done, model: nil, tokens: 24_100, costUSD: 0.29,
                       durationMs: 401_000, filesTouched: 4, approvals: 1, steps: 9, answer: "Round half up."),
        answerDiff: [AnswerDiffLine(op: .same, text: "The bug is in invoice_total.py."),
                     AnswerDiffLine(op: .removed, text: "Use Decimal."), AnswerDiffLine(op: .added, text: "Round half up.")],
        answerDiffTruncated: false, filesOnlyA: ["invoice_total.py"], filesOnlyB: ["tax.py"], filesBoth: ["tests/test_invoices.py"],
        filesKnown: true)
}

#Preview("WorkspaceRootView · Light") {
    WorkspaceRootView(env: PreviewWorkspace.environment()).frame(width: 1512, height: 860)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceRootView · Dark") {
    WorkspaceRootView(env: PreviewWorkspace.environment()).frame(width: 1512, height: 860)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceRootView · Reduce Motion") {
    WorkspaceRootView(env: PreviewWorkspace.environment()).frame(width: 1512, height: 860)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceSidebar · Light") {
    WorkspaceSidebar(env: PreviewWorkspace.environment()).frame(width: 220, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceSidebar · Dark") {
    WorkspaceSidebar(env: PreviewWorkspace.environment()).frame(width: 220, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceSidebar · Reduce Motion") {
    WorkspaceSidebar(env: PreviewWorkspace.environment()).frame(width: 220, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceBoardView · Light") {
    WorkspaceBoardView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, workspaceID: "ledger-app", navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 980, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceBoardView · Dark") {
    WorkspaceBoardView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, workspaceID: "ledger-app", navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 980, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceBoardView · Reduce Motion") {
    WorkspaceBoardView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, workspaceID: "ledger-app", navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 980, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("AgentRunCard · Light") {
    AgentRunCard(entry: PreviewWorkspace.store.entry("run-demo-1")!, number: 1, isTarget: true, isSelected: true, onSelect: {}, onSteer: {}, onStop: {}).frame(width: 240)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("AgentRunCard · Dark") {
    AgentRunCard(entry: PreviewWorkspace.store.entry("run-demo-1")!, number: 1, isTarget: true, isSelected: true, onSelect: {}, onSteer: {}, onStop: {}).frame(width: 240)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("AgentRunCard · Reduce Motion") {
    AgentRunCard(entry: PreviewWorkspace.store.entry("run-demo-1")!, number: 1, isTarget: true, isSelected: true, onSelect: {}, onSteer: {}, onStop: {}).frame(width: 240)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("SteeringComposerView · Light") {
    SteeringComposerView(controller: PreviewWorkspace.steering(target: true), onOptions: {}).frame(width: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("SteeringComposerView · Dark") {
    SteeringComposerView(controller: PreviewWorkspace.steering(target: true), onOptions: {}).frame(width: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("SteeringComposerView · Reduce Motion") {
    SteeringComposerView(controller: PreviewWorkspace.steering(target: true), onOptions: {}).frame(width: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunInspectorView · Light") {
    RunInspectorView(entry: PreviewWorkspace.store.entry("run-demo-1")!, layout: LocalLayoutProvider(), actions: RunInspectorActions()).frame(width: 410, height: 720)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunInspectorView · Dark") {
    RunInspectorView(entry: PreviewWorkspace.store.entry("run-demo-1")!, layout: LocalLayoutProvider(), actions: RunInspectorActions()).frame(width: 410, height: 720)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunInspectorView · Reduce Motion") {
    RunInspectorView(entry: PreviewWorkspace.store.entry("run-demo-1")!, layout: LocalLayoutProvider(), actions: RunInspectorActions()).frame(width: 410, height: 720)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunPanelCard · Light") {
    RunPanelCard(kind: "sources") { RunEmptyPanel(kind: "sources") }.frame(width: 360, height: 120)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunPanelCard · Dark") {
    RunPanelCard(kind: "sources") { RunEmptyPanel(kind: "sources") }.frame(width: 360, height: 120)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunPanelCard · Reduce Motion") {
    RunPanelCard(kind: "sources") { RunEmptyPanel(kind: "sources") }.frame(width: 360, height: 120)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunEmptyPanel · Light") {
    RunEmptyPanel(kind: "diff").frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunEmptyPanel · Dark") {
    RunEmptyPanel(kind: "diff").frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunEmptyPanel · Reduce Motion") {
    RunEmptyPanel(kind: "diff").frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunTerminalPanel · Light") {
    RunTerminalPanel(items: PreviewWorkspace.timeline).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunTerminalPanel · Dark") {
    RunTerminalPanel(items: PreviewWorkspace.timeline).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunTerminalPanel · Reduce Motion") {
    RunTerminalPanel(items: PreviewWorkspace.timeline).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunCommandUpdateRow · Light") {
    PreviewWorkspace.commandRows.redesignPreviewCanvas().preferredColorScheme(.light)
}

#Preview("RunCommandUpdateRow · Dark") {
    PreviewWorkspace.commandRows.redesignPreviewCanvas().preferredColorScheme(.dark)
}

#Preview("RunCommandUpdateRow · Reduce Motion") {
    PreviewWorkspace.commandRows.redesignPreviewCanvas().preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunTimelinePanel · Light") {
    RunTimelinePanel(items: PreviewWorkspace.timeline, runIsLive: true, actions: RunInspectorActions()).frame(width: 380, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunTimelinePanel · Dark") {
    RunTimelinePanel(items: PreviewWorkspace.timeline, runIsLive: true, actions: RunInspectorActions()).frame(width: 380, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunTimelinePanel · Reduce Motion") {
    RunTimelinePanel(items: PreviewWorkspace.timeline, runIsLive: true, actions: RunInspectorActions()).frame(width: 380, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunTimelineRow · Light") {
    RunTimelineRow(item: .you(id: "y", text: "Use Decimal, not float", how: "next_step"), runIsLive: true, actions: RunInspectorActions()).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunTimelineRow · Dark") {
    RunTimelineRow(item: .you(id: "y", text: "Use Decimal, not float", how: "next_step"), runIsLive: true, actions: RunInspectorActions()).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunTimelineRow · Reduce Motion") {
    RunTimelineRow(item: .you(id: "y", text: "Use Decimal, not float", how: "next_step"), runIsLive: true, actions: RunInspectorActions()).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunAnswerText · Light") {
    RunAnswerText(text: "The rounding bug is in `invoice_total.py`.\n\nTotals used **round()** on floats.", isStreaming: true).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunAnswerText · Dark") {
    RunAnswerText(text: "The rounding bug is in `invoice_total.py`.\n\nTotals used **round()** on floats.", isStreaming: true).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunAnswerText · Reduce Motion") {
    RunAnswerText(text: "The rounding bug is in `invoice_total.py`.\n\nTotals used **round()** on floats.", isStreaming: true).frame(width: 360)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("NewRunSheet · Light") {
    NewRunSheet(draft: .constant(NewRunDraft(task: "Find why the CSV import drops rows")), workspaceName: "Ledger App", availableSkills: ["csv-tools", "python-testing"], bestOfAvailable: true, onCancel: {}, onStart: { _ in })
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("NewRunSheet · Dark") {
    NewRunSheet(draft: .constant(NewRunDraft(task: "Find why the CSV import drops rows")), workspaceName: "Ledger App", availableSkills: ["csv-tools", "python-testing"], bestOfAvailable: true, onCancel: {}, onStart: { _ in })
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("NewRunSheet · Reduce Motion") {
    NewRunSheet(draft: .constant(NewRunDraft(task: "Find why the CSV import drops rows")), workspaceName: "Ledger App", availableSkills: ["csv-tools", "python-testing"], bestOfAvailable: true, onCancel: {}, onStart: { _ in })
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceInboxView · Light") {
    WorkspaceInboxView(model: PreviewWorkspace.inbox(), responder: nil, actions: InboxActions()).frame(width: 900, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceInboxView · Dark") {
    WorkspaceInboxView(model: PreviewWorkspace.inbox(), responder: nil, actions: InboxActions()).frame(width: 900, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceInboxView · Reduce Motion") {
    WorkspaceInboxView(model: PreviewWorkspace.inbox(), responder: nil, actions: InboxActions()).frame(width: 900, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("MissionControlView · Light") {
    MissionControlView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, totals: PreviewWorkspace.totals(), spend: SpendInfo(spentUSD: 1.35, limitUSD: nil, blocked: false), workspaceName: { $0 }, navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 900, height: 600)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("MissionControlView · Dark") {
    MissionControlView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, totals: PreviewWorkspace.totals(), spend: SpendInfo(spentUSD: 1.35, limitUSD: nil, blocked: false), workspaceName: { $0 }, navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 900, height: 600)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("MissionControlView · Reduce Motion") {
    MissionControlView(index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, totals: PreviewWorkspace.totals(), spend: SpendInfo(spentUSD: 1.35, limitUSD: nil, blocked: false), workspaceName: { $0 }, navigation: PreviewWorkspace.environment().navigation, onStop: { _ in }).frame(width: 900, height: 600)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("SkillsLibraryView · Light") {
    SkillsLibraryView(model: SkillsShelfModel(source: EmptySkillSource()), workspaceID: "ledger-app", workspaceName: "Ledger App", engineAvailable: false, actions: SkillsActions()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("SkillsLibraryView · Dark") {
    SkillsLibraryView(model: SkillsShelfModel(source: EmptySkillSource()), workspaceID: "ledger-app", workspaceName: "Ledger App", engineAvailable: false, actions: SkillsActions()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("SkillsLibraryView · Reduce Motion") {
    SkillsLibraryView(model: SkillsShelfModel(source: EmptySkillSource()), workspaceID: "ledger-app", workspaceName: "Ledger App", engineAvailable: false, actions: SkillsActions()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceHistoryView · Light") {
    WorkspaceHistoryView(workspaceID: "ledger-app", index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, legacySessions: [], onOpenRun: { _ in }, onContinueSession: { _ in }).frame(width: 900, height: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceHistoryView · Dark") {
    WorkspaceHistoryView(workspaceID: "ledger-app", index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, legacySessions: [], onOpenRun: { _ in }, onContinueSession: { _ in }).frame(width: 900, height: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceHistoryView · Reduce Motion") {
    WorkspaceHistoryView(workspaceID: "ledger-app", index: PreviewWorkspace.environment().index, store: PreviewWorkspace.store, legacySessions: [], onOpenRun: { _ in }, onContinueSession: { _ in }).frame(width: 900, height: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("AccessModePill · Light") {
    AccessModePill(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("AccessModePill · Dark") {
    AccessModePill(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("AccessModePill · Reduce Motion") {
    AccessModePill(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunActivityStatus · Light") {
    RunActivityStatus(working: 4).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunActivityStatus · Dark") {
    RunActivityStatus(working: 4).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunActivityStatus · Reduce Motion") {
    RunActivityStatus(working: 4).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("SpendLimitControl · Light") {
    SpendLimitControl(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("SpendLimitControl · Dark") {
    SpendLimitControl(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("SpendLimitControl · Reduce Motion") {
    SpendLimitControl(env: PreviewWorkspace.environment()).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("QuickCaptureView · Light") {
    QuickCaptureView(env: PreviewWorkspace.environment(), onOpenWorkspace: {}).frame(width: 420, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("QuickCaptureView · Dark") {
    QuickCaptureView(env: PreviewWorkspace.environment(), onOpenWorkspace: {}).frame(width: 420, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("QuickCaptureView · Reduce Motion") {
    QuickCaptureView(env: PreviewWorkspace.environment(), onOpenWorkspace: {}).frame(width: 420, height: 640)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunComparisonView · Light") {
    RunComparisonView(comparison: PreviewWorkspace.comparison, onClose: {}).frame(width: 760, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunComparisonView · Dark") {
    RunComparisonView(comparison: PreviewWorkspace.comparison, onClose: {}).frame(width: 760, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunComparisonView · Reduce Motion") {
    RunComparisonView(comparison: PreviewWorkspace.comparison, onClose: {}).frame(width: 760, height: 520)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunReviewSheet · Light") {
    RunReviewSheet(review: RunReview(title: "Compare", group: nil, comparisons: [PreviewWorkspace.comparison]), onKeep: { _, _ in }, onClose: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunReviewSheet · Dark") {
    RunReviewSheet(review: RunReview(title: "Compare", group: nil, comparisons: [PreviewWorkspace.comparison]), onKeep: { _, _ in }, onClose: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunReviewSheet · Reduce Motion") {
    RunReviewSheet(review: RunReview(title: "Compare", group: nil, comparisons: [PreviewWorkspace.comparison]), onKeep: { _, _ in }, onClose: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("StopConfirmButton · Light") {
    StopConfirmButton(task: "Compare M4 laptop prices", onStop: {}).frame(width: 120).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("StopConfirmButton · Dark") {
    StopConfirmButton(task: "Compare M4 laptop prices", onStop: {}).frame(width: 120).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("StopConfirmButton · Reduce Motion") {
    StopConfirmButton(task: "Compare M4 laptop prices", onStop: {}).frame(width: 120).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceChip · Light") {
    WorkspaceChip(SteerChip.chip(status: "applied", step: 3)!).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceChip · Dark") {
    WorkspaceChip(SteerChip.chip(status: "applied", step: 3)!).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceChip · Reduce Motion") {
    WorkspaceChip(SteerChip.chip(status: "applied", step: 3)!).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("KeyHint · Light") {
    KeyHint(text: "⌘1").padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("KeyHint · Dark") {
    KeyHint(text: "⌘1").padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("KeyHint · Reduce Motion") {
    KeyHint(text: "⌘1").padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("LiveDot · Light") {
    LiveDot(color: Theme.accent, live: true).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("LiveDot · Dark") {
    LiveDot(color: Theme.accent, live: true).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("LiveDot · Reduce Motion") {
    LiveDot(color: Theme.accent, live: true).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("StepStrip · Light") {
    StepStrip(count: 5, live: true).frame(width: 200).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("StepStrip · Dark") {
    StepStrip(count: 5, live: true).frame(width: 200).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("StepStrip · Reduce Motion") {
    StepStrip(count: 5, live: true).frame(width: 200).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceSpinner · Light") {
    WorkspaceSpinner().padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceSpinner · Dark") {
    WorkspaceSpinner().padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceSpinner · Reduce Motion") {
    WorkspaceSpinner().padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunApprovalsSection · Light") {
    RunApprovalsSection(entry: PreviewWorkspace.store.entry("run-demo-4")!, responder: nil, onConfirm: { _, _ in }).frame(width: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunApprovalsSection · Dark") {
    RunApprovalsSection(entry: PreviewWorkspace.store.entry("run-demo-4")!, responder: nil, onConfirm: { _, _ in }).frame(width: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunApprovalsSection · Reduce Motion") {
    RunApprovalsSection(entry: PreviewWorkspace.store.entry("run-demo-4")!, responder: nil, onConfirm: { _, _ in }).frame(width: 400)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("WorkspaceSkillsHost · Light") {
    WorkspaceSkillsHost(env: PreviewWorkspace.environment(), library: SkillsLibraryModel()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("WorkspaceSkillsHost · Dark") {
    WorkspaceSkillsHost(env: PreviewWorkspace.environment(), library: SkillsLibraryModel()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("WorkspaceSkillsHost · Reduce Motion") {
    WorkspaceSkillsHost(env: PreviewWorkspace.environment(), library: SkillsLibraryModel()).frame(width: 900, height: 500)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("SkillLinkSheet · Light") {
    SkillLinkSheet(link: .constant("https://github.com/acme/skills/tree/main/lab-report"), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("SkillLinkSheet · Dark") {
    SkillLinkSheet(link: .constant("https://github.com/acme/skills/tree/main/lab-report"), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("SkillLinkSheet · Reduce Motion") {
    SkillLinkSheet(link: .constant("https://github.com/acme/skills/tree/main/lab-report"), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("NewSkillSheet · Light") {
    NewSkillSheet(draft: .constant(SkillDraft(name: "lab-report", description: "Writing a lab report from measurements", modes: ["research"], instructions: "Use the department template.")), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("NewSkillSheet · Dark") {
    NewSkillSheet(draft: .constant(SkillDraft(name: "lab-report", description: "Writing a lab report from measurements", modes: ["research"], instructions: "Use the department template.")), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("NewSkillSheet · Reduce Motion") {
    NewSkillSheet(draft: .constant(SkillDraft(name: "lab-report", description: "Writing a lab report from measurements", modes: ["research"], instructions: "Use the department template.")), onCancel: {}, onPreview: {})
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("RunLandingsSection · Light") {
    let store = LandingStore()
    store.record(LandingEvent.parse(["run_id": "shell-1", "request_id": "run-demo-1", "session_id": "s", "workspace_id": "ledger-app",
                                     "summary": "Edited README", "landed": [["root": "/Users/me/ledger-app", "relative": "README.md",
                                                                            "action": "modified", "undo_token": "land-1"]]])!)
    return RunLandingsSection(runID: "run-demo-1", store: store).frame(width: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("RunLandingsSection · Dark") {
    let store = LandingStore()
    store.record(LandingEvent.parse(["run_id": "shell-1", "request_id": "run-demo-1", "session_id": "s", "workspace_id": "ledger-app",
                                     "summary": "Edited README", "landed": [["root": "/Users/me/ledger-app", "relative": "README.md",
                                                                            "action": "modified", "undo_token": "land-1"]]])!)
    return RunLandingsSection(runID: "run-demo-1", store: store).frame(width: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("RunLandingsSection · Reduce Motion") {
    let store = LandingStore()
    store.record(LandingEvent.parse(["run_id": "shell-1", "request_id": "run-demo-1", "session_id": "s", "workspace_id": "ledger-app",
                                     "summary": "Edited README", "landed": [["root": "/Users/me/ledger-app", "relative": "README.md",
                                                                            "action": "modified", "undo_token": "land-1"]]])!)
    return RunLandingsSection(runID: "run-demo-1", store: store).frame(width: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("ProjectPageView · Light") {
    ProjectPageView(env: PreviewWorkspace.environment(), projectID: "ledger-app").frame(width: 760, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("ProjectPageView · Dark") {
    ProjectPageView(env: PreviewWorkspace.environment(), projectID: "ledger-app").frame(width: 760, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("ProjectPageView · Reduce Motion") {
    ProjectPageView(env: PreviewWorkspace.environment(), projectID: "ledger-app").frame(width: 760, height: 560)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("AllChatsView · Light") {
    AllChatsView(env: PreviewWorkspace.environment(), projectID: nil).frame(width: 760, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("AllChatsView · Dark") {
    AllChatsView(env: PreviewWorkspace.environment(), projectID: nil).frame(width: 760, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("AllChatsView · Reduce Motion") {
    AllChatsView(env: PreviewWorkspace.environment(), projectID: nil).frame(width: 760, height: 420)
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("ChatListRow · Light") {
    ChatListRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment()).frame(width: 420).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("ChatListRow · Dark") {
    ChatListRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment()).frame(width: 420).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("ChatListRow · Reduce Motion") {
    ChatListRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment()).frame(width: 420).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("ChatActionsMenu · Light") {
    Menu("Chat") { ChatActionsMenu(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), renaming: .constant(false), newTitle: .constant("")) }.padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("ChatActionsMenu · Dark") {
    Menu("Chat") { ChatActionsMenu(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), renaming: .constant(false), newTitle: .constant("")) }.padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("ChatActionsMenu · Reduce Motion") {
    Menu("Chat") { ChatActionsMenu(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), renaming: .constant(false), newTitle: .constant("")) }.padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#Preview("SidebarChatRow · Light") {
    SidebarChatRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), indent: true).frame(width: 240).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light)
}

#Preview("SidebarChatRow · Dark") {
    SidebarChatRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), indent: true).frame(width: 240).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.dark)
}

#Preview("SidebarChatRow · Reduce Motion") {
    SidebarChatRow(chat: SidebarChat(id: "chat-1", title: "Plan the Q3 review", projectID: "ledger-app", lastActivity: 1_793_000_000), env: PreviewWorkspace.environment(), indent: true).frame(width: 240).padding()
        .redesignPreviewCanvas()
        .preferredColorScheme(.light).forceReducedMotion()
}

#endif
