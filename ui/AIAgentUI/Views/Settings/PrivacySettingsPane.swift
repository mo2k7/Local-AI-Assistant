//
//  PrivacySettingsPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › Privacy: memory (mode and this chat's saved memories), keep
//  task receipts, the audit log, delete history, chats, web browsing and what's sent to
//  Gemini.
//
//  Security (CLAUDE.md, CONFLICTS C11):
//  - The audit log row is read-only status. There is no toggle and no delete: the log is
//    append-only, encrypted and HMAC-chained, and it is never rewritten from the app.
//  - "Delete all history" deletes chats (`session.delete_many`) and never audit entries.
//    Its confirm says so.
//  - "Sent to Gemini" is static and matches this repo: computer-use screenshots cover the
//    target app only with secure fields blacked out (docs/computer-use.md §2.5), and prompts
//    stay out of the audit log unless AI_AGENT_AUDIT_INCLUDE_PROMPT is set (default false).
//  - Session 7 (owner ruling: provider caching and retention are allowed and disclosed here):
//    the caching and retention rows follow ai.google.dev …/caching (2026-10-23: implicit
//    caching is on by default for Gemini 2.5 and newer, no opt-out documented) and the Gemini API
//    terms (2026-04-28: paid prompts and responses aren't used to improve products; logged for a
//    limited time for misuse detection and legal duties). Compaction stores finished results
//    on this Mac (arch.db, encrypted); they're sent again only when the agent reads them back.
//

import SwiftUI

// MARK: - Memory items (memory.list / memory.delete)

@MainActor
protocol MemoryListing: AnyObject {
    func listMemories(sessionId: String, limit: Int) async throws -> [IPCMemoryEntry]
    func deleteMemory(sessionId: String, memoryId: String) async throws -> Bool
}

extension IPCClient: MemoryListing {}

/// One chat's saved memories, read from and removed through the backend.
@MainActor
@Observable
final class MemoryItemsModel {
    struct Item: Identifiable, Equatable, Sendable {
        let id: String
        let sessionID: String
        let text: String
        let kind: String
    }

    enum State: Equatable, Sendable {
        case idle, loading, loaded, unavailable(String), failed(String)
    }

    private(set) var items: [Item] = []
    private(set) var state: State = .idle
    private(set) var sessionID: String?
    private var latestLoad = UUID()
    private let service: (any MemoryListing)?

    init(service: (any MemoryListing)?) {
        self.service = service
    }

    func load(sessionId: String) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        latestLoad = request
        sessionID = sessionId
        items = []
        guard let service else {
            state = .unavailable("Saved memories can’t be listed here yet.")
            return
        }
        guard !sessionId.isEmpty else {
            state = .loaded
            return
        }
        state = .loading
        do {
            let entries = try await service.listMemories(sessionId: sessionId, limit: 100)
            guard request == latestLoad, !Task.isCancelled else { return }
            items = entries.map {
                Item(id: $0.memoryId, sessionID: sessionId, text: $0.content, kind: $0.kind)
            }
            state = .loaded
        } catch {
            guard request == latestLoad, !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    /// Removes one memory, then re-reads the list from the backend.
    func remove(_ item: Item, sessionId: String) async -> Bool {
        guard let service, sessionID == sessionId, item.sessionID == sessionId,
              state == .loaded, items.contains(item) else { return false }
        let request = latestLoad
        state = .loading
        do {
            let deleted = try await service.deleteMemory(sessionId: sessionId, memoryId: item.id)
            if sessionID == sessionId {
                await load(sessionId: sessionId)
            }
            return deleted
        } catch {
            guard request == latestLoad else { return false }
            state = .failed(error.localizedDescription)
            return false
        }
    }
}

// MARK: - Pane

struct PrivacySettingsPane: View {
    @ObservedObject var appState: AppState
    let actions: SettingsActions

    @State private var receiptRetention: ReceiptRetention?
    @State private var memories: MemoryItemsModel
    @State private var showMemories = false
    @State private var memoryRetry = 0
    @State private var showInspector = false
    @State private var sessionTitleDraft = ""
    #if os(iOS)
    @State private var showGrantedFoldersSheet = false
    @State private var showGrantAutoTuneSheet = false
    #endif

    init(appState: AppState, actions: SettingsActions) {
        self.appState = appState
        self.actions = actions
        _memories = State(initialValue: MemoryItemsModel(service: appState.memoryService))
    }

    // MARK: Copy

    static let auditSub = "Every tool call, approval and denial, kept on this Mac and never rewritten. Your prompts are left out unless the backend is started with AI_AGENT_AUDIT_INCLUDE_PROMPT."
    static let deleteSub = "Chats, with their messages, notes and memories. The audit log is kept."
    static let sentToGeminiNote = "Only what a task needs, sent to the Gemini model you chose."
    static let sentToGemini: [(icon: IconKey, sent: Bool, text: String)] = [
        (.check, true, "Your messages, and the files, web pages and command output a task reads"),
        (.check, true, "Screenshots of the app it’s operating during Computer Use: that app only, with password fields blacked out"),
        (.check, true, "Saved memories, to find related ones, when Memory is on"),
        (.check, true, "Your draft, after you pause typing, to prepare memory search, when Prepare answers while I type is on. It isn’t stored."),
        (.check, true, "Repeated opening text of your requests may be cached by Google so it’s billed at a lower rate. The app puts its fixed instructions first so this happens more often, and has no setting to turn it off"),
        (.check, true, "With a paid key, Google keeps prompts and answers for a limited time only to catch misuse and meet legal duties, and doesn’t use them to improve its products"),
        (.check, true, "In long tasks, finished results the agent no longer needs are kept on this Mac, encrypted, and sent again only if it reads them back"),
        (.x, false, "Never: other apps’ windows, the contents of password fields, or your audit log"),
    ]

    static func deleteMessage(chats: Int) -> String {
        let noun = chats == 1 ? "1 chat" : "\(chats) chats"
        return "This removes \(noun) from this Mac, with their messages, notes and memories. The audit log is kept: it can’t be deleted from the app."
    }

    private var browseRestrictionProfileBinding: Binding<BrowseRestrictionProfile> {
        Binding(get: { appState.browseRestrictionProfile }, set: { appState.setBrowseRestrictionProfile($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            memorySection
            chatsSection
            webSection
            typingSection
            #if os(iOS)
            folderAccessSection
            #endif
            sentSection
        }
        .onAppear { sessionTitleDraft = appState.activeSessionTitle }
        .onChange(of: appState.activeSessionTitle) { _, newValue in sessionTitleDraft = newValue }
        #if os(macOS)
        .sheet(isPresented: $showInspector) {   // Session 7 (M10): the memory inspector
            MemoryInspectorView(model: MemoryInspectorModel(client: appState.ipcClientForSkillsInbox),
                                onClose: { showInspector = false })
        }
        #endif
        #if os(iOS)
        .sheet(isPresented: $showGrantedFoldersSheet) {
            if #available(iOS 17.0, *) {
                NavigationStack {
                    GrantedFoldersSettingsView()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showGrantedFoldersSheet = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showGrantAutoTuneSheet) {
            if #available(iOS 17.0, *) {
                NavigationStack {
                    GrantAutoTuneAdminView()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showGrantAutoTuneSheet = false }
                            }
                        }
                }
            }
        }
        #endif
    }

    // MARK: Memory and History

    private var memorySection: some View {
        SettingsGroup(title: "Memory and History") {
            SettingsFormRow(label: "Keep this conversation", sub: "Automatically save messages and action results, including interrupted work.") {
                Toggle("Keep this conversation", isOn: Binding(
                    get: { appState.memoryMode.keepsConversation },
                    set: { appState.setMemoryMode(appState.memoryMode.retainingConversation($0)) }
                ))
                .labelsHidden()
                .accessibilityIdentifier("settings.memory.keepConversation")
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Remember across conversations", sub: "Save and recall relevant memories in other chats. Recalled text is sent to your selected model.") {
                Toggle("Remember across conversations", isOn: Binding(
                    get: { appState.memoryMode.remembersAcrossConversations },
                    set: { appState.setMemoryMode(appState.memoryMode.rememberingAcrossConversations($0)) }
                ))
                .labelsHidden()
                .accessibilityIdentifier("settings.memory.acrossConversations")
            }
            SettingsRowDivider()
            SettingsFormRow(label: "This chat", sub: appState.memoryMode.description) {
                Text(appState.memoryMode.displayName)

            }
            SettingsRowDivider()
            SettingsFormRow(label: "Saved memories", sub: "What it remembers in this chat") {
                Button(showMemories ? "Hide" : "Show") {
                    showMemories.toggle()
                }
                .buttonStyle(SettingsRowButtonStyle())
                .accessibilityIdentifier("settings.memories.toggle")
            }
            if showMemories {
                let sessionID = appState.activeSessionId
                memoryList(sessionID: sessionID)
                    .task(id: memoryRetry) { await memories.load(sessionId: sessionID) }
                    .id(sessionID)
                    .transition(.riseIn())
            }
            if appState.supportsBackendFeature("knowledge.list") {   // Session 7 (M10)
                SettingsRowDivider()
                SettingsFormRow(label: MemoryInspectorCopy.settingsLabel, sub: MemoryInspectorCopy.settingsSub) {
                    Button(MemoryInspectorCopy.review) { showInspector = true }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityIdentifier("settings.memories.inspector")
                }
            }
            SettingsRowDivider()
            // STUB(T11): changing the retention needs privacy.set — BACKEND.md R12.
            SettingsFormRow(label: "Keep task receipts",
                            sub: receiptRetention == nil ? "Undo needs the receipt"
                                : "Undo needs the receipt, for 24 hours after a change") {
                if let receiptRetention {
                    Text(verbatim: receiptRetention.label)
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fg2)
                        .accessibilityIdentifier("settings.receiptRetention")
                } else {
                    SettingsUnavailableCaption()
                }
            }
            .task {
                guard ReceiptFeatures.taskList(),
                      let page = try? await appState.taskService.taskList(sessionID: nil, beforeMs: nil, limit: 1)
                else { return }
                receiptRetention = ReceiptRetention(rawValue: page.retention)
            }
            SettingsRowDivider()
            // Read-only status (C11): no toggle, no delete. STUB(T11): live status — BACKEND.md R12 `audit.status`.
            SettingsFormRow(label: "Audit log", sub: Self.auditSub) {
                CapsuleBadge("READ ONLY", color: Theme.statusIdle, icon: .lock, size: .small)
                    .accessibilityLabel("Read only")
            }
            .accessibilityIdentifier("settings.auditLog")
            SettingsRowDivider()
            SettingsFormRow(label: "Delete all history", sub: Self.deleteSub) {
                Button("Delete…") { confirmDeleteHistory() }
                    .buttonStyle(SettingsRowButtonStyle())
                    .disabled(appState.sessions.isEmpty)
                    .accessibilityIdentifier("settings.deleteHistory")
            }
        }
    }

    @ViewBuilder
    private func memoryList(sessionID: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch memories.sessionID == sessionID ? memories.state : .loading {
            case .loaded where memories.items.isEmpty:
                SettingsNoticeRow(text: "Nothing saved in this chat.")
            case .loaded:
                ForEach(memories.items) { item in
                    SettingsRowDivider()
                    SettingsFormRow(label: item.text, sub: item.kind) {
                        SettingsRemoveButton(accessibilityLabel: "Forget this memory") {
                            Task {
                                guard appState.activeSessionId == sessionID else { return }
                                let removed = await memories.remove(item, sessionId: sessionID)
                                if removed, appState.activeSessionId == sessionID {
                                    actions.toast("Memory removed.")
                                }
                            }
                        }
                    }
                    .padding(.leading, 12)
                }
            case .unavailable(let message):
                SettingsNoticeRow(text: message, icon: .info)
            case .failed(let message):
                SettingsFormRow(icon: .info, label: message) {
                    Button("Retry") { memoryRetry += 1 }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityLabel("Reload saved memories")
                }
            case .idle, .loading:
                SettingsNoticeRow(text: "Loading memories…")
            }
        }
    }

    private func confirmDeleteHistory() {
        let all = appState.sessions
        guard !all.isEmpty else { return }
        actions.confirm(SettingsSheetRequest(
            icon: .trash,
            tone: Theme.warning,
            title: "Delete All History?",
            message: Self.deleteMessage(chats: all.count),
            confirmTitle: "Delete History",
            onConfirm: {
                Task { @MainActor in
                    // Chats only (session.delete_many). The audit log is never touched (C11).
                    await appState.deleteSessions(all)
                    actions.toast(appState.lastError ?? "Selected chats deleted. The audit log was kept.")
                }
            }
        ))
    }

    // MARK: Chats

    private var chatsSection: some View {
        SettingsGroup(title: "Chats", note: "Known sessions: \(appState.sessions.count)") {
            SettingsFormRow(label: "Active Session", sub: appState.activeSessionTitle)
            SettingsRowDivider()
            HStack(spacing: 8) {
                TextField("Session name", text: $sessionTitleDraft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Session name")
                Button("Rename") {
                    let title = sessionTitleDraft
                    Task {
                        await appState.renameActiveSession(to: title)
                        sessionTitleDraft = appState.activeSessionTitle
                    }
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(sessionTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            SettingsRowDivider()
            SettingsFormRow(label: "Sessions") {
                Button("New Session") { Task { await appState.createNewSession() } }
                    .buttonStyle(SettingsRowButtonStyle())
                Button("Refresh") { Task { await appState.refreshSessions() } }
                    .buttonStyle(SettingsRowButtonStyle())
            }
        }
    }

    // MARK: Web

    private var webSection: some View {
        SettingsGroup(title: "Web Browsing") {
            SettingsFormRow(label: "Web browsing", sub: appState.browseRestrictionProfile.description) {
                SettingsMenuPicker(
                    title: "Web browsing",
                    selection: browseRestrictionProfileBinding,
                    options: BrowseRestrictionProfile.allCases,
                    tag: { $0 },
                    label: { $0.displayName }
                )
            }
        }
    }

    // MARK: iOS folder grants

    #if os(iOS)
    private var folderAccessSection: some View {
        SettingsGroup(title: "Folder Access") {
            SettingsFormRow(icon: .folder, iconColor: Theme.accent, label: "Granted Folders") {
                Button("Open") { showGrantedFoldersSheet = true }
                    .buttonStyle(SettingsRowButtonStyle())
                    .accessibilityIdentifier("settings.privacy.grantedFolders")
            }
            SettingsRowDivider()
            SettingsFormRow(icon: .sliders, iconColor: Theme.accent, label: "Grant Cache Tuning") {
                Button("Open") { showGrantAutoTuneSheet = true }
                    .buttonStyle(SettingsRowButtonStyle())
                    .accessibilityIdentifier("settings.privacy.grantAutoTune")
            }
        }
    }
    #endif

    // MARK: While You Type (Session 6)

    static let prepareWhileTypingSub = "Sends your draft to Google for memory search after you pause typing, so the answer starts sooner. Never stored."

    private var typingSection: some View {
        SettingsGroup(title: "While You Type") {
            SettingsFormRow(label: "Prepare answers while I type", sub: Self.prepareWhileTypingSub) {
                Toggle("Prepare answers while I type", isOn: Binding(
                    get: { SpeculativePrep.shared.isEnabled },
                    set: { SpeculativePrep.shared.isEnabled = $0 }))
                    .labelsHidden()
                    .accessibilityIdentifier("settings.privacy.prepareWhileTyping")
            }
        }
    }

    // MARK: Sent to Gemini

    private var sentSection: some View {
        SettingsGroup(title: "Sent to Gemini", note: Self.sentToGeminiNote) {
            ForEach(Array(Self.sentToGemini.enumerated()), id: \.offset) { index, row in
                if index > 0 { SettingsRowDivider() }
                SettingsFormRow(icon: row.icon, iconColor: row.sent ? Theme.success : Theme.danger, label: row.text)
            }
        }
    }
}
