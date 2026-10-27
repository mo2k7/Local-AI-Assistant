#if os(macOS)
import SwiftUI

/// Navigation changes presentation only. Each destination consumes existing stores.
enum AgentWorkspaceSection: String, CaseIterable, Identifiable {
    case timeline, notes, outputs, terminal
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var shortcut: KeyEquivalent {
        switch self {
        case .timeline: return "1"
        case .notes: return "2"
        case .outputs: return "3"
        case .terminal: return "4"
        }
    }
    var symbol: String {
        switch self {
        case .timeline: return "bubble.left.and.bubble.right"
        case .notes: return "note.text"
        case .outputs: return "tray"
        case .terminal: return "terminal"
        }
    }
}

enum DesktopWorkspacePolicy {
    static let sidebarLimit = 50

    /// Settings shares the task surface; a pending decision keeps that surface uncovered.
    @MainActor @discardableResult
    static func openSettings(model: AgentWindowModel, navigation: AppNavigation) -> Bool {
        guard !DesktopTaskPresentation.hasPendingApproval else { return false }
        model.section = .timeline
        navigation.openInlineSettings()
        return true
    }

    /// Native inspectors may present as a sheet at narrow widths. Keep decisions uncovered.
    static func inspectorPresented(requested: Bool, pendingDecision: Bool) -> Bool {
        requested && !pendingDecision
    }

    /// Session 6: a chat that is answering keeps answering when the owner switches away, so
    /// a busy chat never blocks switching. A visible decision still does (it can't be hidden).
    static func canChangeSession(sending: Bool, loadingHistory: Bool, pendingDecision: Bool) -> Bool {
        !sending && !loadingHistory && !pendingDecision
    }

    /// The host already orders sessions. Bound rendered rows without sorting/copying the full list.
    static func sessions(_ items: [SessionListItem], query: String) -> [SessionListItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(items.lazy.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
        }.prefix(sidebarLimit))
    }
}

struct DesktopWorkspaceView: View {
    @ObservedObject var model: AgentWindowModel
    @ObservedObject var appState: AppState
    @ObservedObject private var chat = ChatState.shared
    @ObservedObject private var connection = ConnectionState.shared

    private var canChangeSession: Bool {
        DesktopWorkspacePolicy.canChangeSession(sending: appState.isSendingPrompt,
            loadingHistory: appState.isSessionHistoryLoading,
            pendingDecision: DesktopTaskPresentation.hasPendingApproval)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        } detail: {
            destination
                .navigationTitle(model.section.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Settings", systemImage: "gearshape") {
                    guard !DesktopTaskPresentation.hasPendingApproval else { return }
                    AgentWindowController.shared.showSettings(appState: appState)
                }
                .labelStyle(.iconOnly)
                .disabled(DesktopTaskPresentation.hasPendingApproval)
                .accessibilityLabel("Settings")
                .help(DesktopTaskPresentation.hasPendingApproval
                    ? "Answer the visible decision before opening Settings"
                    : "Open Settings in this workspace")
            }
        }
        .inspector(isPresented: Binding(
            get: { DesktopWorkspacePolicy.inspectorPresented(requested: model.showsInspector,
                pendingDecision: DesktopTaskPresentation.hasPendingApproval) },
            set: { model.showsInspector = $0 }
        )) {
            DesktopContextInspector(appState: appState)
                .inspectorColumnWidth(min: 220, ideal: 260, max: 320)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List {
                Section("Workspace") {
                    ForEach(AgentWorkspaceSection.allCases) { section in
                        Button {
                            guard !DesktopTaskPresentation.hasPendingApproval else { return }
                            model.section = section
                        } label: {
                            Label(section.title, systemImage: section.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(section.shortcut, modifiers: [.command, .option])
                        .listRowBackground(model.section == section ? Theme.hoverBackground : Theme.clear)
                        .accessibilityAddTraits(model.section == section ? [.isSelected] : [])
                        .disabled(DesktopTaskPresentation.hasPendingApproval && section != .timeline)
                    }
                }
                Section {
                    TextField("Search Sessions", text: $model.sessionQuery)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Search Sessions")
                    let sessions = DesktopWorkspacePolicy.sessions(appState.sessions, query: model.sessionQuery)
                    if sessions.isEmpty {
                        Text(model.sessionQuery.isEmpty ? "No sessions loaded" : "No matching sessions")
                            .foregroundStyle(Theme.fg2)
                    }
                    ForEach(sessions) { session in
                        Button {
                            guard canChangeSession else { return }
                            model.section = .timeline
                            Task { await appState.switchSession(session) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: session.sessionId == appState.activeSessionId
                                    ? "bubble.left.fill" : "bubble.left")
                                Text(verbatim: ApprovalDisplayText.visible(session.title))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ChatActivityDot(entry: ParallelChats.shared.entry(session.sessionId))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canChangeSession)
                        .contextMenu {
                            // Session 6: stop a chat that is answering, without opening it.
                            let activity = ParallelChats.shared.activity(session.sessionId)
                            if activity == .working || activity == .needsYou {
                                Button("Stop Answering", systemImage: "stop.circle") {
                                    Task { await appState.stopChat(session.sessionId) }
                                }
                            }
                        }
                        .accessibilityAddTraits(session.sessionId == appState.activeSessionId ? [.isSelected] : [])
                        .help(canChangeSession ? ApprovalDisplayText.visible(session.title) : "Answer the visible decision before switching sessions")
                    }
                    if appState.sessions.count > DesktopWorkspacePolicy.sidebarLimit {
                        Text("Showing up to 50 matches. Search to find another session.")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                    }
                } header: {
                    HStack {
                        Text("Sessions")
                        Spacer()
                        Button("Refresh Sessions", systemImage: "arrow.clockwise") {
                            Task { await appState.refreshSessions() }
                        }
                        .labelStyle(.iconOnly)
                        .disabled(!canChangeSession || !connection.isConnected)
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            Button("New Session", systemImage: "plus") {
                guard canChangeSession else { return }
                model.section = .timeline
                Task { await appState.createNewSession() }
            }
            .disabled(!canChangeSession || !connection.isConnected)
            .keyboardShortcut("n", modifiers: .command)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    @ViewBuilder private var destination: some View {
        switch model.section {
        case .timeline:
            DesktopTaskSurface(surface: .workspace, appState: appState)
        case .notes:
            NotesPanelView(appState: appState, onClose: { model.section = .timeline })
                .id(appState.activeSessionId)
        case .outputs:
            DesktopSessionOutputs(appState: appState, navigate: { model.section = $0 })
        case .terminal:
            TerminalPanelView(state: .shared, chat: chat,
                approvalResponder: appState.approvalResponder, executionMode: appState.executionMode,
                sessionId: appState.activeSessionId,
                onOpenShellRules: { AgentWindowController.shared.showSettings(link: .pane(.withoutAsking)) })
        }
    }
}

/// Read-only metadata, never an independent task/approval surface or filesystem inspector.
private struct DesktopContextInspector: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var connection = ConnectionState.shared
    @ObservedObject private var chat = ChatState.shared

    var body: some View {
        Form {
            Section("Current Session") {
                LabeledContent("Title") { Text(verbatim: ApprovalDisplayText.visible(appState.activeSessionTitle)) }
                LabeledContent("Status", value: chat.status.shortText)
                LabeledContent("Mode", value: ComposerModeStyle.label(appState.executionMode))
                LabeledContent("Memory", value: appState.memoryMode.displayName)
            }
            Section("Context for Next Request") {
                if appState.droppedFilePaths.isEmpty {
                    Text("No files attached").foregroundStyle(Theme.fg2)
                }
                ForEach(Array(appState.droppedFilePaths.prefix(50)), id: \.self) { path in
                    Text(verbatim: ApprovalDisplayText.visible(path))
                        .font(Theme.Fonts.caption)
                        .textSelection(.enabled)
                }
                if appState.droppedFilePaths.count > 50 {
                    Text("More attachments are available in the composer.")
                        .foregroundStyle(Theme.fg2)
                }
                Text("Attachments provide context. They do not grant file access or approve changes.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg2)
            }
            Section("Connection") {
                LabeledContent("Agent Host", value: connection.isConnected ? "Connected" : "Disconnected")
                LabeledContent("Model") { Text(verbatim: appState.selectedModel.resolvedDisplayName) }
            }
            Section("Availability") {
                Text("Receipts and undo need backend task journal support. Live steering is not available.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.fg2)
            }
        }
        .formStyle(.grouped)
        .accessibilityLabel("Task Details")
    }
}

/// Uses actual session notes and engine-reported command runs. No model-derived receipts.
private struct DesktopSessionOutputs: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var shell = ShellState.shared
    let navigate: (AgentWorkspaceSection) -> Void

    var body: some View {
        List {
            Section("Session Notes") {
                if appState.notes.isEmpty {
                    Text("No notes loaded for this session.").foregroundStyle(Theme.fg2)
                }
                ForEach(Array(appState.notes.prefix(50))) { note in
                    Label(ApprovalDisplayText.visible(note.displayTitle), systemImage: "note.text")
                }
                Button("Open Notes") { navigate(.notes) }
            }
            Section("Commands Observed in This App Session") {
                let runs = Array(shell.runs.reversed().lazy.filter {
                    $0.sessionId == appState.activeSessionId
                }.prefix(50))
                if runs.isEmpty {
                    Text("No command runs observed for this session.").foregroundStyle(Theme.fg2)
                }
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: run.displayCommand).lineLimit(2)
                        Text(verbatim: ApprovalDisplayText.visible(run.statusSummary))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                    }
                }
                Button("Open Terminal") { navigate(.terminal) }
            }
            Section("Task Receipts") {
                Text("Task receipts and file undo are unavailable until the backend provides a task journal. Notes and command runs above are existing session data.")
                    .foregroundStyle(Theme.fg2)
            }
        }
        .onAppear { appState.loadNotes() }
    }
}
#endif
