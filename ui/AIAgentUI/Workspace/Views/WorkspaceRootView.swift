//
//  WorkspaceRootView.swift
//  AIAgentUI
//
//  Session 4 (Canvas pick A). The workspace window: sidebar (Inbox, Mission Control,
//  Workspaces → Run Board / History, Skills, Settings), the destination with the composer
//  under the board, and the selected run in a resizable inspector. ⌘1–⌘9 jump to a live run,
//  Esc lets go of the steer target, ⌘N starts a run, ⌘⇧F focuses one agent, ⌘. interrupts.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct WorkspaceRootView: View {
    @Bindable var env: WorkspaceEnvironment
    /// The existing inline Settings (needs the app state, so the window passes it in).
    var settings: (() -> AnyView)?
    /// Projects (Session 4): the existing chat surface for a chat (the window passes it in).
    var chat: ((String) -> AnyView)?
    var terminal: (() -> AnyView)?

    @Environment(\.staticSnapshotRendering) private var staticRendering
    @ReducedMotion private var reduceMotion
    @State private var columns: NavigationSplitViewVisibility = .all
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        Group {
            if staticRendering {
                staticCanvas
            } else {
                liveCanvas
            }
        }
        .onChange(of: env.index.revision) { env.reconcile() }
        .onChange(of: env.index.liveIDs) { env.reconcile() }
        .onChange(of: env.navigation.destination) { env.steering.workspaceName = env.workspaceName(env.currentWorkspaceID) }
        .onAppear { env.reconcile(); env.undoManager = undoManager }
        .onChange(of: undoManager) { env.undoManager = undoManager }
        .overlay(alignment: .bottom) { toastView }
        .background { shortcuts }
    }

    // MARK: Live

    private var liveCanvas: some View {
        NavigationSplitView(columnVisibility: $columns) {
            WorkspaceSidebar(env: env)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            detail
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: inspectorShown) {
            inspector
                .inspectorColumnWidth(min: 340, ideal: 410, max: 680)
        }
        .toolbar { WorkspaceToolbar(env: env) }
        .sheet(isPresented: $env.isNewRunSheetPresented) {
            NewRunSheet(draft: $env.newRunDraft, workspaceName: env.workspaceName(env.currentWorkspaceID),
                        availableSkills: env.skills.rows.filter { SkillsShelfModel.canToggle($0.status) }.map(\.name),
                        bestOfAvailable: env.bestOfAvailable,
                        backgroundAvailable: env.skillsInboxAvailable,
                        isStarting: env.isStartingRun, startError: env.newRunStartError,
                        onCancel: { env.isNewRunSheetPresented = false },
                        onStart: { draft in Task { await env.startNewRun(draft) } },
                        estimate: { n in try? await env.mission?.bestOfEstimate(n: n, model: nil) })
        }
        .sheet(item: $env.landReview) { review in   // Session 3: land a version's changes
            BestOfLandSheet(review: review, onLand: { Task { await env.landVariant(review) } },
                            onCancel: { env.landReview = nil })
        }
        .sheet(item: $env.review) { review in
            RunReviewSheet(review: review,
                           onKeep: { group, run in
                               env.review = nil
                               Task { await env.chooseVariant(group: group, run: run) }
                           },
                           onClose: { env.review = nil })
        }
        .onChange(of: env.navigation.focusMode) { _, focused in
            withAnimation(WorkspaceMotion.layout(reduceMotion: reduceMotion)) { columns = focused ? .detailOnly : .all }
        }
        .task {
            while !Task.isCancelled {
                await env.refreshSpend()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await env.sync()
            }
        }
    }

    private var inspectorShown: Binding<Bool> {
        Binding(get: { env.navigation.inspectorVisible && !env.navigation.focusMode && showsBoard },
                set: { env.navigation.inspectorVisible = $0 })
    }

    private var showsBoard: Bool {
        if case .board = env.navigation.destination { return true }
        if case .mission = env.navigation.destination { return true }
        return false
    }

    private var title: String {
        switch env.navigation.destination {
        case .inbox: return "Inbox"
        case .mission: return "Mission Control"
        case .board(let id), .history(let id): return env.workspaceName(id)
        case .skills: return "Skills"
        case .settings: return "Settings"
        case .project(let id): return env.projectName(id)
        case .chat(let id): return env.sidebarChats.first { $0.id == id }?.title ?? "Chat"
        case .allChats(let id): return id.map { env.projectName($0) } ?? "Recents"
        case .terminal: return "Terminal"
        case .usage: return "Usage"
        }
    }

    private var subtitle: String {
        let tally = env.index.liveIDs.count
        let needs = env.inbox.badgeCount
        return "\(tally) working · \(needs) need you"
    }

    @ViewBuilder private var detail: some View {
        if env.navigation.focusMode, let id = env.navigation.selectedRunID, let entry = env.store.entry(id) {
            VStack(spacing: 0) {
                RunInspectorView(entry: entry, layout: env.layout, actions: inspectorActions(entry), wide: true)
                composer
            }
        } else {
            switch env.navigation.destination {
            case .board(let id):
                VStack(spacing: 0) {
                    WorkspaceBoardView(index: env.index, store: env.store, workspaceID: id, navigation: env.navigation,
                                       onStop: { runID in Task { await env.stop(runID) } },
                                       onResume: { runID in Task { await env.resume(runID) } })
                    composer
                }
            case .mission:
                VStack(spacing: 0) {
                    MissionControlView(index: env.index, store: env.store, totals: env.totals, spend: env.spend,
                                       workspaceName: env.workspaceName, navigation: env.navigation,
                                       onStop: { runID in Task { await env.stop(runID) } },
                                       bestOfGroups: env.bestOfGroups,
                                       bestOfActions: BestOfActions(
                                           onReview: { group in Task { await env.reviewBestOf(group) } },
                                           onCancel: { group in Task { await env.cancelBestOf(group) } },
                                           onExport: { group, pdf in Task { await exportGroupReport(group.groupID, pdf: pdf) } }))
                        .task {
                            while !Task.isCancelled {
                                await env.refreshBestOf()
                                try? await Task.sleep(for: .seconds(5))
                            }
                        }
                    composer
                }
            case .history(let id):
                WorkspaceHistoryView(workspaceID: id, index: env.index, store: env.store, legacySessions: env.legacySessions,
                                     onOpenRun: { env.openRun($0) },
                                     onContinueSession: { sessionID in
                                         let title = env.legacySessions.first { $0.sessionId == sessionID }?.title ?? ""
                                         Task { await env.continueSession(sessionID, title: title) }
                                     })
            case .inbox:
                WorkspaceInboxView(model: env.inbox, responder: env.approvalResponder, actions: inboxActions,
                                   running: env.inboxFeed, caps: env.skillsInboxAvailable ? .shared : nil)
            case .skills:
                if let library = env.skillsLibrary {
                    WorkspaceSkillsHost(env: env, library: library)
                } else {
                    SkillsLibraryView(model: env.skills, workspaceID: env.currentWorkspaceID,
                                      workspaceName: env.workspaceName(env.currentWorkspaceID),
                                      engineAvailable: env.skillsEngineAvailable, actions: SkillsActions())
                }
            case .settings:
                if let settings { settings() } else { Text("Settings").foregroundStyle(Theme.fg2) }
            case .project(let id):
                ProjectPageView(env: env, projectID: id).id(id)
            case .chat(let id):
                if let chat { chat(id) } else { Text("This chat opens in the chat window.").foregroundStyle(Theme.fg2) }
            case .allChats(let id):
                AllChatsView(env: env, projectID: id).id(id)
            case .terminal:
                terminal?()
            case .usage:
                UsagePageView(model: env.usage, chatTitle: { id in
                    env.legacySessions.first { $0.sessionId == id }?.title
                })
            }
        }
    }

    private var composer: some View {
        SteeringComposerView(controller: env.steering, onOptions: { env.isNewRunSheetPresented = true })
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.m)
    }

    @ViewBuilder private var inspector: some View {
        if let id = env.navigation.selectedRunID, let entry = env.store.entry(id) {
            RunInspectorView(entry: entry, layout: env.layout, actions: inspectorActions(entry))
        } else {
            Text("Select a run to see its timeline.")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.fg2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func inspectorActions(_ entry: RunEntry) -> RunInspectorActions {
        let id = entry.id
        return RunInspectorActions(
            onSteerTarget: { env.select(id) },
            onRewind: { checkpoint in Task { await env.rewind(id, checkpoint: checkpoint) } },
            onAnswer: { question, choice in Task { await env.answer(id, questionID: question, choice: choice) } },
            onAddRule: {
                env.select(id)
                env.toast = "Type the rule, then press Pin as Rule."
            },
            onUnpin: { ruleID in Task { await env.unpin(id, ruleID: ruleID) } },
            onFocus: { env.navigation.focusMode.toggle() },
            onStop: { Task { await env.stop(id) } },
            onResume: { Task { await env.resume(id) } },
            onTogglePause: { Task { await env.togglePause(id) } },
            compareCandidates: env.mission == nil ? [] : env.index.allIDs.compactMap { other in
                guard other != id, let run = env.store.entry(other), run.snapshot.state.isTerminal else { return nil }
                return (id: other, title: run.snapshot.spec.task)
            },
            onCompare: { other in Task { await env.compare(id, with: other) } },
            canExport: env.mission != nil && entry.snapshot.state.isTerminal,
            onExport: { pdf in Task { await exportReport(id, pdf: pdf) } },
            canMoveToBackground: env.skillsInboxAvailable && !entry.snapshot.background
                && RunPresentation.isLive(entry.snapshot.state),
            onMoveToBackground: { Task { await env.moveToBackground(id) } },
            approvalResponder: env.approvalResponder,
            onConfirm: { approval, approved in Task { await env.confirm(approvalID: approval, approved: approved) } })
    }

    /// Saves the run's report (journal-built Markdown, or Session 3's PDF of it).
    private func exportReport(_ id: RunID, pdf: Bool) async {
        guard let document = await env.report(id) else { return }
        save(document, pdf: pdf)
    }

    /// Session 3: a best-of-N group as one report.
    private func exportGroupReport(_ group: String, pdf: Bool) async {
        guard let document = await env.groupReport(group) else { return }
        save(document, pdf: pdf)
    }

    private func save(_ document: RunReportDocument, pdf: Bool) {
        #if os(macOS)
        let panel = NSSavePanel()
        let base = (document.filename as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + (pdf ? ".pdf" : ".md")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = pdf ? try RunReportPDF.render(document) : Data(document.markdown.utf8)
            try data.write(to: url, options: .atomic)
            env.toast = "Saved the report."
        } catch {
            env.toast = "Couldn't save the report."
        }
        #endif
    }

    private var inboxActions: InboxActions {
        InboxActions(
            onAnswer: { row, choice in Task { await env.answerInbox(row, choice: choice) } },
            onOpenRun: { env.openRun($0) },
            onRunAgain: { row in Task { await env.runAgain(row) } },
            onResume: { row in Task { await env.resumeInbox(row) } },
            onDismiss: { row in Task { await env.dismissInbox(row) } },
            onConfirm: { row, approved in Task { await env.confirmInbox(row, approved: approved) } })
    }

    // MARK: Keyboard

    private var shortcuts: some View {
        ZStack {
            ForEach(1...9, id: \.self) { number in
                Button("Run \(number)") { env.commandNumber(number) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            Button("New Run") { env.isNewRunSheetPresented = true }
                .keyboardShortcut("n", modifiers: .command)
            Button("Focus Mode") { if env.navigation.selectedRunID != nil { env.navigation.focusMode.toggle() } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Interrupt") { Task { await env.steering.handle(.period, modifiers: .command) } }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(env.steering.target?.isLive != true)
            Button("Pause or Continue") { Task { await env.togglePauseOfTarget() } }  // Session 1
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(env.steering.target?.isLive != true)
            Button("Let Go") { _ = env.navigation.escape() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(env.steering.target == nil && !env.navigation.focusMode)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var toastView: some View {
        if let undo = env.undo {
            HStack(spacing: 12) {
                Text(verbatim: undo.message).font(Theme.Fonts.toast).foregroundStyle(Theme.fg1)
                Button("Undo") { env.undoLast() }
                    .buttonStyle(WorkspaceButtonStyle(fill: false))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.toast))
            .shadow(color: Theme.palette(for: .light).depthFloatingShadow.color.color, radius: 8, y: 4)
            .padding(.bottom, 96)
            .transition(reduceMotion ? .opacity : .offset(y: 8).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        } else if let toast = env.toast {
            Text(verbatim: toast)
                .font(Theme.Fonts.toast)
                .foregroundStyle(Theme.fg1)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.inputBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.toast))
                .shadow(color: Theme.palette(for: .light).depthFloatingShadow.color.color, radius: 8, y: 4)
                .padding(.bottom, 96)
                .transition(reduceMotion ? .opacity : .offset(y: 8).combined(with: .opacity))
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(3))
                    if env.toast == toast { env.toast = nil }
                }
        }
    }

    // MARK: Static (snapshot renders: no split view or toolbar)

    private var staticCanvas: some View {
        HStack(spacing: 0) {
            WorkspaceSidebar(env: env)
                .frame(width: 210)
                .background(Theme.insetFill)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if env.navigation.inspectorVisible {
                Divider()
                inspector.frame(width: 400)
            }
        }
    }
}
