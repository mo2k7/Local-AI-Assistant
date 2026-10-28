//
//  PaletteLiveHost.swift
//  AIAgentUI
//
//  Redesign T03: the palette as the panel hosts it. Reads the live state
//  (`AppState`, `ChatState`, `ShellState`, `ConnectionState`), builds the catalog
//  and wires every action to an existing app path. T13 places it over the panel
//  content in `MainPanelView` and binds ⌘K to `model.toggle()`
//  (handoff/requests/T03.md).
//

#if os(macOS)
import SwiftUI

struct PaletteLiveHost: View {
    let model: PaletteModel
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    @ObservedObject var shellState: ShellState = .shared
    @ObservedObject var connectionState: ConnectionState = .shared
    /// The panel's live log recorder, so a Stop from the palette reads "Stopped by you"
    /// and the run's start time is the one the header shows.
    var recorder: TimelineRunRecorder?
    /// `PanelPositionManager.shared.currentEdge` (T13 passes it).
    var snappedEdge: EdgeSnapping.Edge = .none
    /// Opens Settings at a pane or tool section. T13 wires the Settings window;
    /// until then Settings and Tools rows are listed as unavailable.
    var openSettings: (@MainActor (SettingsDeepLink) -> Void)?

    var body: some View {
        PaletteOverlay(model: model, catalog: catalog, snappedEdge: snappedEdge)
            // Shared rule 3: a pending approval is never hidden. The palette closes when one
            // arrives and won't stay open over it (the approval card also owns Esc = Deny).
            .onChange(of: model.isOpen && isWaitingOnApproval, initial: true) { _, covering in
                if covering { model.close() }
            }
    }

    /// An approval card or the legacy confirmation alert is waiting for the owner.
    private var isWaitingOnApproval: Bool {
        let pendingCard = TimelineLive.pendingApproval(
            toolCall: chatState.currentToolCall, isCancellationInFlight: chatState.isCancellationInFlight)
        return ComposerAgentState.derive(
            status: chatState.status,
            hasPendingApproval: pendingCard != nil || appState.pendingDestructiveToolCall != nil,
            isSending: appState.isSendingPrompt) == .waiting
    }

    private var catalog: PaletteCatalog {
        // Nothing to list while closed (the overlay only shows a toast then).
        guard model.isOpen else { return PaletteCatalog() }
        let input = PaletteLiveSource.input(appState: appState, chatState: chatState, shellState: shellState,
                                            isConnected: connectionState.isConnected, recorder: recorder)
        let actions = PaletteLiveSource.actions(appState: appState, chatState: chatState, shellState: shellState,
                                                recorder: recorder, openSettings: openSettings)
        return PaletteLiveCatalog.build(input, actions: actions)
    }
}

/// Live state → `PaletteLiveInput`, and the existing app paths → `PaletteActions`.
@MainActor
enum PaletteLiveSource {
    static func input(appState: AppState, chatState: ChatState, shellState: ShellState,
                      isConnected: Bool, recorder: TimelineRunRecorder?, now: Date = Date()) -> PaletteLiveInput {
        let pendingCard = TimelineLive.pendingApproval(
            toolCall: chatState.currentToolCall, isCancellationInFlight: chatState.isCancellationInFlight)
        let agentState = ComposerAgentState.derive(
            status: chatState.status,
            hasPendingApproval: pendingCard != nil || appState.pendingDestructiveToolCall != nil,
            isSending: appState.isSendingPrompt)

        var input = PaletteLiveInput()
        input.agentState = agentState
        input.mode = appState.executionMode
        input.deepThink = appState.deepThinkEnabled
        input.attachmentCount = appState.droppedFilePaths.count
        input.models = appState.modelSelectionOptions
        input.selectedModelId = appState.selectedModelId
        input.sessions = appState.sessions
        input.activeSessionId = appState.activeSessionId
        #if os(macOS)
        Self.addWorkspace(to: &input)
        #endif
        input.notes = appState.notes
        input.now = now

        if let reply = chatState.messageRows.last(where: { $0.role == .assistant }), !reply.isStreaming {
            let text = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
            input.lastReply = text.isEmpty ? nil : text
        }

        if agentState.isBusy {
            let ledger = recorder?.ledger
            let liveRecord = ledger?.liveRowID.flatMap { ledger?.record(for: $0) }
            let status = TimelineHeaderStatus.derive(
                status: chatState.status,
                isConnected: isConnected,
                isCancelling: chatState.isCancellationInFlight,
                hasPendingApproval: pendingCard != nil,
                currentTool: chatState.currentToolCall,
                liveRecord: liveRecord,
                lastRecord: nil)
            let prompt = chatState.messageRows.last(where: { $0.role == .user })
            input.runningTask = PaletteLiveInput.RunningTask(
                title: prompt.map { TimelineFormat.display($0.content, limit: 48) } ?? "",
                startedAt: liveRecord?.startedAt ?? prompt?.timestamp,
                stepLabel: status.label)
        }

        if agentState.isBusy { input.pauseLabel = ChatPause.shared.label(for: appState.currentPromptRequestID) }
        input.shell = shellSummary(shellState)
        return input
    }

    static func shellSummary(_ shell: ShellState) -> PaletteLiveInput.ShellSummary {
        var summary = PaletteLiveInput.ShellSummary()
        let runs = shell.runs
        summary.totalCount = runs.count
        summary.runningCount = runs.filter(\.isRunning).count
        summary.runningCommand = runs.last(where: \.isRunning)?.displayCommand
        if let latest = runs.last {
            summary.latestCommand = TimelineFormat.display(latest.displayCommand, limit: 120)
            if latest.isRunning {
                let lines = latest.displayTail.split(separator: "\n", omittingEmptySubsequences: true).suffix(2)
                summary.latestDetail = lines.isEmpty ? nil : lines.joined(separator: "\n")
            } else {
                summary.latestDetail = latest.statusSummary
            }
        }
        if let finished = runs.last(where: { !$0.isRunning }), case .finished(let outcome) = finished.phase {
            summary.lastExit = outcome.exitCode
        }
        return summary
    }

    static func actions(appState: AppState, chatState: ChatState, shellState: ShellState,
                        recorder: TimelineRunRecorder?,
                        openSettings: (@MainActor (SettingsDeepLink) -> Void)?) -> PaletteActions {
        var actions = baseActions(appState: appState, chatState: chatState, shellState: shellState,
                                  recorder: recorder, openSettings: openSettings)
        if appState.supportsBackendFeature("prompt.steer") {
            actions.correct = { text, done in
                guard let requestID = appState.currentPromptRequestID else { return done(false) }
                Task { @MainActor in
                    do {
                        try await ChatCorrections.shared.send(
                            text, how: .nextStep, requestID: requestID, client: appState.promptSteering,
                            recorder: recorder ?? .shared)
                        done(true)
                    } catch {
                        done(false)
                    }
                }
            }
            actions.focusComposer = { chatState.requestComposerFocus() }
        }
        if appState.supportsBackendFeature("prompt.pause") {
            func control(_ pause: Bool) -> @MainActor (@escaping @MainActor (Bool) -> Void) -> Void {
                { done in
                    guard let requestID = appState.currentPromptRequestID else { return done(false) }
                    Task { @MainActor in
                        do {
                            if pause {
                                try await ChatPause.shared.pause(requestID: requestID, client: appState.promptPausing)
                            } else {
                                try await ChatPause.shared.resume(requestID: requestID, client: appState.promptPausing)
                            }
                            done(true)
                        } catch {
                            done(false)
                        }
                    }
                }
            }
            actions.pause = control(true)
            actions.continueTask = control(false)
        }
        #if os(macOS)
        if appState.supportsBackendFeature("context.compact") {
            actions.compactNow = { done in
                ContextCompactNow.run(client: appState.ipcClientForSkillsInbox,
                                      runningRequestID: appState.currentPromptRequestID,
                                      sessionID: appState.activeSessionId, done: done)
            }
        }
        #endif
        return actions
    }

    private static func baseActions(appState: AppState, chatState: ChatState, shellState: ShellState,
                                    recorder: TimelineRunRecorder?,
                                    openSettings: (@MainActor (SettingsDeepLink) -> Void)?) -> PaletteActions {
        PaletteActions(
            ask: { text, mode in
                Task { @MainActor in
                    await send(text, mode: mode, appState: appState, chatState: chatState)
                }
            },
            stop: {
                recorder?.noteStopRequested()
                // The palette can't show the helpers question: its default, Stop All, applies.
                Task { await appState.stopChat(askFirst: false) }
            },
            setMode: { appState.setExecutionMode($0) },
            setDeepThink: { appState.setDeepThinkEnabled($0) },
            selectModel: { appState.setSelectedModel($0) },
            newSession: { Task { await appState.createNewSession() } },
            switchSession: { session in Task { await appState.switchSession(session) } },
            openNotes: {
                if !appState.isNotesPanelVisible { appState.toggleNotesPanel() }
            },
            noteFromReply: { done in
                guard let reply = chatState.messageRows.last(where: { $0.role == .assistant }), !reply.isStreaming
                else { return }
                let text = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                appState.createNote(content: text) { note in
                    MainActor.assumeIsolated { done(note.title) }
                }
            },
            openTerminal: { AppNavigation.shared.openFullWindow(tab: .terminal) },
            clearMessages: { appState.clearMessages() },
            openSettings: openSettings)
    }

    /// "Ask the Agent": the composer's own call (`AppState.sendPrompt`, which reads the
    /// field). The owner's unsent draft is put back once the sentence is on its way.
    static func send(_ text: String, mode: ExecutionMode?, appState: AppState, chatState: ChatState) async {
        // Never as a new prompt while a run is active (that is a correction: `actions.correct`).
        guard !chatState.status.isBusy, !appState.isSendingPrompt else { return }
        if let mode { appState.setExecutionMode(mode) }
        let draft = chatState.currentInput
        chatState.currentInput = text
        await appState.sendPrompt()
        if chatState.currentInput.isEmpty || !draft.isEmpty {
            // Sent (the field was cleared), or not sent and the owner had a draft: keep the draft.
            chatState.currentInput = draft
        }
        // Not sent with no draft: the sentence stays in the field so nothing is lost.
    }
}
#endif

#if os(macOS)
extension PaletteLiveSource {
    /// Session 4: the workspace window's live agents (by ⌘ number) and skills.
    @MainActor
    static func addWorkspace(to input: inout PaletteLiveInput) {
        let env = AgentWindowController.shared.workspace
        guard env.availability.isAvailable else { return }
        input.agentRuns = env.index.missionOrder.compactMap { id -> PaletteAgentRun? in
            guard let entry = env.store.entry(id), !entry.snapshot.state.isTerminal else { return nil }
            let snapshot = entry.snapshot
            return PaletteAgentRun(id: id, number: env.navigation.numbering.number(for: id), title: snapshot.spec.task,
                                   detail: RunCardFacts.stepLine(snapshot),
                                   workspace: env.workspaceName(snapshot.spec.workspaceID),
                                   open: {
                                       AgentWindowController.shared.show(tab: .timeline)
                                       env.openRun(id)
                                   })
        }
        input.skillNames = env.skills.rows.map(\.name)
        input.openSkills = {
            AgentWindowController.shared.show(tab: .timeline)
            env.navigation.destination = .skills
        }
    }
}
#endif
