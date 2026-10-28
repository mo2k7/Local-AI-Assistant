//
//  MainPanelView.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Root container view
//

import SwiftUI
import UniformTypeIdentifiers

/// Main container view for the floating AI Agent panel
struct MainPanelView: View {

    private enum SessionDeleteTarget: Identifiable {
        case single(SessionListItem)
        case batch([SessionListItem])

        var id: String {
            switch self {
            case .single(let session):
                return "single:\(session.sessionId)"
            case .batch(let sessions):
                let ids = sessions.map(\.sessionId).sorted().joined(separator: ",")
                return "batch:\(ids)"
            }
        }
    }
    
    // MARK: - State
    
    @ObservedObject var appState: AppState
    var presentation: DesktopTaskLayout.Presentation = .compactPanel
    @ObservedObject var chatState: ChatState = .shared
    @ObservedObject var themeState: UIThemeState = .shared
    @ObservedObject var connectionState: ConnectionState = .shared
    @ObservedObject var permissionsManager = PermissionsManager.shared
    /// Where surfaces send the owner next: the palette, Settings at a pane / rule, the log (T13).
    @ObservedObject var navigation: AppNavigation = .shared
    @State private var showRenameSessionSheet = false
    @State private var showSessionManagerSheet = false
    @State private var renameSessionDraft = ""
    @State private var isFileDropTargeted = false
    @State private var selectedSessionIdsForBulkDelete: Set<String> = []
    @State private var pendingSessionDeleteTarget: SessionDeleteTarget?
    @State private var isSessionDeleteDialogPresented = false
    @State private var isDeletingSelectedSessions = false
    @State private var isContextPopoverOpen = false
    @State private var showFilePicker = false
    /// What this session saw of each run (tool calls, timings, outcomes) for the live log.
    /// Shared with the full window's Timeline tab (T13).
    @ObservedObject private var recorder: TimelineRunRecorder = .shared

    /// The Settings overlay (`InlineSettingsView`), opened from More, the startup overlay,
    /// the palette and the approval card's "Edit in Settings".
    private var showSettingsSheet: Binding<Bool> {
        Binding(get: { navigation.isInlineSettingsPresented },
                set: { navigation.isInlineSettingsPresented = $0 })
    }
    
    // MARK: - Body

    var body: some View {
        ZStack {
            // Main panel content
            // IMPORTANT: Do NOT use .drawingGroup() on views containing text input!
            // The drawingGroup modifier flattens views into a Metal texture which breaks
            // the macOS Input Method framework, causing the yellow "prohibited input" banner.
            VStack(spacing: 0) {
                // Header (TimelinePanelv2 anatomy, 52 pt): ring, title, live status,
                // context pill, More (every former header and menu action).
                TimelineHeaderView(
                    appState: appState,
                    chatState: chatState,
                    connectionState: connectionState,
                    recorder: recorder,
                    permissionsManager: permissionsManager,
                    isContextPopoverOpen: $isContextPopoverOpen
                ) {
                    moreMenuItems
                }
                .zIndex(2)
                #if os(macOS)
                .disabled(hasPendingDecision)
                #endif

                Rectangle()
                    .fill(Theme.glassStroke)
                    .frame(height: Theme.Size.hairline)

                // The live log (or the welcome state) and the terminal drawer.
                MainContentAreaView(appState: appState, recorder: recorder)

                // Composer (Surface 02 · 1b).
                MainInputAreaView(
                    appState: appState,
                    recorder: recorder,
                    isFileDropTargeted: $isFileDropTargeted,
                    showFilePicker: $showFilePicker,
                    allowsEscapeToStop: allowsEscapeToStop
                )
            }
            // Session 3: Stop on a reply whose helpers are still going asks about them too.
            .chatHelperStopDialog()
            .overlay(alignment: .topTrailing) {
                if isContextPopoverOpen {
                    ZStack(alignment: .topTrailing) {
                        // Click anywhere else to close.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { isContextPopoverOpen = false }
                        TimelineContextPopover(appState: appState, connectionState: connectionState) {
                            isContextPopoverOpen = false
                            showFilePicker = true
                        }
                        .padding(.top, 48)
                        .padding(.trailing, 10)
                        .transition(.riseIn())
                    }
                    #if os(macOS)
                    .onExitCommand { isContextPopoverOpen = false }
                    #endif
                }
            }
            .motionAnimation(Motion.rise, value: isContextPopoverOpen)
            #if os(macOS)
            .modifier(DesktopTaskLayout(presentation: presentation))
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .stroke(
                        isFileDropTargeted ? Theme.accent.tint(65) : Theme.clear,
                        lineWidth: 2
                    )
            )
            #else
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.panelBackground)
            #endif
            .background(
                TimelineRecorderDriver(
                    appState: appState, chatState: chatState,
                    connectionState: connectionState, recorder: recorder)
            )
            .onDrop(
                of: [UTType.fileURL.identifier],
                isTargeted: $isFileDropTargeted,
                perform: handleFileDrop(providers:)
            )
            // REMOVED: .drawingGroup(opaque: false, colorMode: .nonLinear)
            // This was causing the yellow prohibition banner on text input

            #if os(macOS)
            // Command palette (⌘K, Surface 03 · 1b): above the panel content, below the
            // permissions, startup, timeout and settings overlays. Its preview card is a
            // child window. ⌘K reaches it through `PanelHotkeyRouter` (the Carbon hotkey
            // consumes the key before any window sees it).
            PaletteLiveHost(
                model: navigation.palette,
                appState: appState,
                recorder: recorder,
                snappedEdge: PanelPositionManager.shared.currentEdge,
                openSettings: { link in navigation.openInlineSettings(link) }
            )
            #endif

            // Permissions overlay (rendered in ZStack instead of .sheet() because
            // .sheet() on NSPanel with hidden titlebar is invisible but modal)
            if permissionsManager.showPermissionsModal {
                PermissionsOverlayView(permissionsManager: permissionsManager)
            }

            // Startup overlay (shown during initialization — on top of permissions)
            StartupOverlay(appState: appState, onOpenSettings: {
                navigation.openInlineSettings()
            })

            if let timeoutNotice = appState.requestTimeoutNotice {
                timeoutOverlay(timeoutNotice)
            }

            // Settings overlay (ZStack instead of .sheet() — NSPanel .sheet() can be invisible)
            if navigation.isInlineSettingsPresented {
                OverlayContainer(isPresented: showSettingsSheet, showsCloseButton: false) {
                    // T11 Q2: a deep link (Edit in Settings, palette rows) lands on its pane,
                    // scrolls to the rule or tool and pulses a rule.
                    InlineSettingsView(appState: appState, isPresented: showSettingsSheet,
                                       deepLink: $navigation.inlineSettingsDeepLink)
                }
            }

            // "Show Log" on a failed run: the app's backend log, read only.
            if navigation.isLogPresented {
                OverlayContainer(isPresented: $navigation.isLogPresented) {
                    BackendLogView(appState: appState)
                }
            }

            #if os(macOS)
            // One-time "Touch ID for sudo" setup (overlay, not .sheet: see above)
            if chatState.isSudoSetupSheetPresented {
                OverlayContainer(
                    isPresented: $chatState.isSudoSetupSheetPresented, showsCloseButton: false
                ) {
                    SudoTouchIDSetupSheet(
                        onDismiss: { chatState.isSudoSetupSheetPresented = false },
                        onDontShowAgain: { appState.sudoSetupPolicy.dontShowAgain() }
                    )
                }
                // D1: however the sheet closes, report a Touch ID set up meanwhile.
                .onDisappear {
                    Task { @MainActor in await appState.refreshDeviceRegistration() }
                }
            }
            #endif

            // Rename session overlay
            if showRenameSessionSheet {
                OverlayContainer(isPresented: $showRenameSessionSheet) {
                    renameSessionSheet
                }
            }

            // Session manager overlay
            if showSessionManagerSheet {
                OverlayContainer(isPresented: $showSessionManagerSheet) {
                    sessionManagerSheet
                }
            }
        }
        #if os(macOS)
        .onChange(of: hasPendingDecision, initial: true) { _, pending in
            guard pending else { return }
            PlanReviewWindowController.shared.revealPendingDecision()
            navigation.palette.close()
            navigation.isInlineSettingsPresented = false
            navigation.isLogPresented = false
            isContextPopoverOpen = false
            showRenameSessionSheet = false
            showSessionManagerSheet = false
        }
        #endif
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                appState.addDroppedFiles(urls: urls)
            case .failure(let error):
                let message = "Failed to select files: \(error.localizedDescription)"
                appState.lastError = message
                // The error banner is gated on `chatState.status.isError`,
                // so also flip the status into an error state — otherwise
                // setting `lastError` alone never surfaces the banner (M-9).
                chatState.status = .error(message: message)
            }
        }
        .alert(
            appState.pendingDestructiveToolCall?.name == "request_permission"
                ? "Allow This Tool?"
                : "Approve Destructive Operation",
            isPresented: Binding(
                get: { appState.pendingDestructiveToolCall != nil },
                set: { isPresented in
                    if !isPresented {
                        Task {
                            await appState.respondToDestructiveToolConfirmation(approved: false)
                        }
                    }
                }
            )
        ) {
            Button("Deny", role: .destructive) {
                Task {
                    await appState.respondToDestructiveToolConfirmation(approved: false)
                }
            }
            Button("Approve") {
                Task {
                    await appState.respondToDestructiveToolConfirmation(approved: true)
                }
            }
        } message: {
            if let pending = appState.pendingDestructiveToolCall, pending.name == "request_permission" {
                // The model's own words, shown verbatim (spec: purpose/consequence).
                let tool = pending.arguments["tool"]?.displayValue ?? "a tool"
                let action = pending.arguments["action"]?.displayValue ?? ""
                let purpose = pending.arguments["purpose"]?.displayValue ?? ""
                let consequence = pending.arguments["consequence"]?.displayValue ?? ""
                Text(
                    "The agent wants to use `\(tool)`\(action.isEmpty ? "" : " to \(action)").\n\n"
                        + "Why: \(purpose)\n\nIf you deny: \(consequence)\n\n"
                        + "Allowing covers this tool for the rest of the session."
                )
            } else if let pending = appState.pendingDestructiveToolCall {
                Text(
                    "Tool `\(pending.name)` wants to modify files.\n\nArguments: \(pending.argumentsSummary)"
                )
            } else {
                Text("Approve this file operation?")
            }
        }
    }

    private var hasPendingDecision: Bool {
        TimelineLive.pendingApproval(toolCall: chatState.currentToolCall,
            isCancellationInFlight: chatState.isCancellationInFlight) != nil
            || appState.pendingDestructiveToolCall != nil
    }

    /// Esc stops a running task only when nothing else on screen owns Esc.
    private var allowsEscapeToStop: Bool {
        !(navigation.isInlineSettingsPresented || showRenameSessionSheet || showSessionManagerSheet
          || isContextPopoverOpen || navigation.isLogPresented
          || permissionsManager.showPermissionsModal || chatState.isSudoSetupSheetPresented
          || appState.pendingDestructiveToolCall != nil || appState.requestTimeoutNotice != nil
          || navigation.palette.isOpen)
    }

    // MARK: - More menu

    /// Everything the old header and its menu offered, now behind More.
    @ViewBuilder
    private var moreMenuItems: some View {
        #if os(macOS)
        Button(action: { AppNavigation.shared.openFullWindow(tab: .timeline) }) {
            Label("Open Workspace", systemImage: "macwindow")
        }
        #endif
        Button(action: { appState.toggleNotesPanel() }) {
            Label(appState.isNotesPanelVisible ? "Hide Notes" : "Show Notes", systemImage: "note.text")
        }

        Divider()

        sessionAndSettingsItems
    }

    @ViewBuilder
    private var sessionAndSettingsItems: some View {
            Button(action: { Task { await appState.createNewSession() } }) {
                Label("New Session", systemImage: "plus.rectangle.on.rectangle")
            }

            Menu {
                if appState.sessions.isEmpty {
                    Text("No sessions yet")
                } else {
                    ForEach(Array(appState.sessions.prefix(15))) { session in
                        Button(action: {
                            Task {
                                await appState.switchSession(session)
                            }
                        }) {
                            HStack {
                                Text(session.shortLabel)
                                if session.sessionId == appState.activeSessionId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Label("Switch Session", systemImage: "rectangle.stack")
            }

            Button(action: {
                showSessionManagerSheet = true
            }) {
                Label("Manage Sessions", systemImage: "square.stack.3d.down.right")
            }

            Menu {
                ForEach(SessionMemoryMode.allCases) { mode in
                    Button(action: { appState.setMemoryMode(mode) }) {
                        HStack {
                            Text(mode.displayName)
                            if appState.memoryMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Memory: \(appState.memoryMode.displayName)", systemImage: "memorychip")
            }

            Button(action: { Task { await appState.refreshSessions() } }) {
                Label("Refresh Sessions", systemImage: "arrow.clockwise")
            }

            Button(action: {
                renameSessionDraft = appState.activeSessionTitle
                showRenameSessionSheet = true
            }) {
                Label("Rename Active Session", systemImage: "pencil")
            }

            Divider()

            // Model submenu for quick selection
            Menu {
                ForEach(appState.modelSelectionOptions) { model in
                    Button(action: {
                        appState.setSelectedModel(model.id)
                    }) {
                        HStack {
                            Text(model.resolvedDisplayName)
                            if appState.selectedModelId == model.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label(currentModelDisplayName, systemImage: "cpu")
            }

            Menu {
                ForEach(ResponseVerbosity.allCases) { verbosity in
                    Button(action: {
                        appState.setResponseVerbosity(verbosity)
                    }) {
                        HStack {
                            Text(verbosity.displayName)
                            if appState.responseVerbosity == verbosity {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Verbosity: \(appState.responseVerbosity.displayName)", systemImage: "text.alignleft")
            }

            Button(action: {
                appState.setDeepThinkEnabled(!appState.deepThinkEnabled)
            }) {
                HStack {
                    Label("Deep Think", systemImage: "brain")
                    if appState.deepThinkEnabled {
                        Image(systemName: "checkmark")
                    }
                }
            }

            Menu {
                ForEach(ResponsePresentationStyle.allCases) { style in
                    Button(action: {
                        themeState.responsePresentationStyle = style
                    }) {
                        HStack {
                            Text(style.displayName)
                            if themeState.responsePresentationStyle == style {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Divider()

                Button(action: {
                    themeState.readableProHighContrastEnabled.toggle()
                }) {
                    HStack {
                        Text("Readable Pro High Contrast")
                        if themeState.readableProHighContrastEnabled {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .disabled(themeState.responsePresentationStyle != .readablePro)
            } label: {
                Label("Format: \(themeState.responsePresentationStyle.displayName)", systemImage: "textformat")
            }

            Menu {
                ForEach(StreamingAnimationStyle.allCases) { style in
                    Button(action: {
                        themeState.streamingAnimationStyle = style
                    }) {
                        HStack {
                            Text(style.displayName)
                            if themeState.streamingAnimationStyle == style {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Animation: \(themeState.streamingAnimationStyle.displayName)", systemImage: "sparkles")
            }

            Menu {
                ForEach(BrowseRestrictionProfile.allCases) { profile in
                    Button(action: {
                        appState.setBrowseRestrictionProfile(profile)
                    }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.displayName)
                                Text(profile.quickMenuDescription)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            if appState.browseRestrictionProfile == profile {
                                Spacer(minLength: ThemeConstants.spacingS)
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Web Browsing: \(appState.browseRestrictionProfile.displayName)", systemImage: "globe")
            }

            Menu {
                ForEach(ExecutionMode.allCases) { mode in
                    Button(action: {
                        appState.setExecutionMode(mode)
                    }) {
                        HStack {
                            Text(mode.displayName)
                            if appState.executionMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Execution: \(appState.executionMode.displayName)", systemImage: "checklist")
            }
            
            Divider()
            
            Button(action: { Task { await appState.reconnect() } }) {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
            
            Button(action: { appState.clearMessages() }) {
                Label("Clear Messages", systemImage: "trash")
            }
            
            Divider()
            
            #if os(macOS)
            // Session 2: the Inbox and the Skills library.
            Button(action: { BackgroundWindows.shared.showInbox() }) {
                Label(BackgroundEntryPoints.inboxTitle(openCount: InboxModel.shared.openCount),
                      systemImage: BackgroundEntryPoints.inboxSymbol(openCount: InboxModel.shared.openCount))
            }
            Button(action: { BackgroundWindows.shared.showSkills() }) {
                Label("Skills...", systemImage: BackgroundEntryPoints.skillsSymbol)
            }
            #endif

            Button(action: { permissionsManager.showPermissionsModal = true }) {
                Label("Permissions...", systemImage: "lock.shield")
            }
            
            Button(action: { navigation.openInlineSettings() }) {
                Label("Settings...", systemImage: "gearshape")
            }
    }

    private var currentModelDisplayName: String {
        appState.selectedModel.resolvedDisplayName
    }

    private var renameSessionSheet: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            Text("Rename Session")
                .font(.headline)

            TextField("Session name", text: $renameSessionDraft)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") {
                    showRenameSessionSheet = false
                }
                Button("Save") {
                    let newTitle = renameSessionDraft
                    Task {
                        await appState.renameActiveSession(to: newTitle)
                        showRenameSessionSheet = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(renameSessionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(ThemeConstants.spacingL)
        .frame(minWidth: 360)
    }

    private var sessionManagerSheet: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            HStack {
                Text("Sessions")
                    .font(.headline)
                if !appState.sessions.isEmpty {
                    Text("\(selectedSessionIdsForBulkDelete.count) selected")
                        .font(.caption)
                        .foregroundColor(.textSecondary)
                }
                Spacer()
                Button("Done") {
                    showSessionManagerSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }

            if !appState.sessions.isEmpty {
                HStack(spacing: ThemeConstants.spacingS) {
                    Button("Select All") {
                        selectedSessionIdsForBulkDelete = Set(appState.sessions.map(\.sessionId))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isDeletingSelectedSessions)

                    Button("Clear Selection") {
                        selectedSessionIdsForBulkDelete.removeAll()
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedSessionIdsForBulkDelete.isEmpty || isDeletingSelectedSessions)

                    Spacer()

                    Button("Delete Selected", role: .destructive) {
                        requestDeleteSelectedSessions()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedSessionIdsForBulkDelete.isEmpty || isDeletingSelectedSessions)
                }
            }

            if appState.sessions.isEmpty {
                Text("No sessions yet")
                    .font(.subheadline)
                    .foregroundColor(.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(spacing: ThemeConstants.spacingXS) {
                        ForEach(appState.sessions) { session in
                            SessionManagerRow(
                                session: session,
                                isActive: session.sessionId == appState.activeSessionId,
                                isSelectedForDeletion: selectedSessionIdsForBulkDelete.contains(session.sessionId),
                                onSelect: {
                                    Task {
                                        await appState.switchSession(session)
                                        showSessionManagerSheet = false
                                    }
                                },
                                onToggleSelection: {
                                    toggleSessionSelection(sessionId: session.sessionId)
                                },
                                onDelete: {
                                    guard !isDeletingSelectedSessions else { return }
                                    pendingSessionDeleteTarget = .single(session)
                                    isSessionDeleteDialogPresented = true
                                }
                            )
                        }
                    }
                }
            }

            HStack(spacing: ThemeConstants.spacingS) {
                Button("New Session") {
                    Task {
                        await appState.createNewSession()
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("Refresh") {
                    Task {
                        await appState.refreshSessions()
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .onChange(of: appState.sessions.map(\.sessionId)) { _, updatedIds in
            let available = Set(updatedIds)
            selectedSessionIdsForBulkDelete = selectedSessionIdsForBulkDelete.intersection(available)
        }
        .onChange(of: isSessionDeleteDialogPresented) { _, isPresented in
            if !isPresented && !isDeletingSelectedSessions {
                pendingSessionDeleteTarget = nil
            }
        }
        .confirmationDialog(
            sessionDeleteDialogTitle,
            isPresented: $isSessionDeleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button(sessionDeleteConfirmButtonTitle, role: .destructive) {
                let target = pendingSessionDeleteTarget
                Task {
                    await performSessionDeletion(target)
                    pendingSessionDeleteTarget = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingSessionDeleteTarget = nil
            }
        } message: {
            Text(sessionDeleteDialogMessage)
        }
        .padding(ThemeConstants.spacingL)
        .frame(minWidth: 520, minHeight: 380)
    }
    
    // MARK: - Content Area & Input Area Extracted
    // The implementations of contentArea and inputArea have been moved to isolated structs
    // to prevent ChatState high-frequency updates from invalidating the root MainPanelView.



    private func timeoutOverlay(_ notice: RequestTimeoutNotice) -> some View {
        VStack {
            Spacer()
            HStack(spacing: ThemeConstants.spacingS) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Request Timed Out")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.textPrimary)
                    Text(notice.userMessage)
                        .font(.caption)
                        .foregroundColor(.textSecondary)
                        .lineLimit(3)
                    Text("Phase: \(notice.phase)  •  Operation: \(notice.operation)")
                        .font(.caption2)
                        .foregroundColor(.textTertiary)
                }
                Spacer()
                Button("Dismiss") {
                    appState.dismissRequestTimeoutNotice()
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundColor(.primaryBlue)
            }
            .padding(ThemeConstants.spacingM)
            .background(Color.cardBackground.opacity(0.95))
            .clipShape(RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall))
            .overlay(
                RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall)
                    .stroke(Color.statusError.opacity(0.35), lineWidth: 1)
            )
            .padding(.horizontal, ThemeConstants.spacingM)
            .padding(.bottom, ThemeConstants.spacingM)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .animation(AnimationConstants.standard, value: notice.id)
    }



    private var sessionDeleteDialogTitle: String {
        guard let target = pendingSessionDeleteTarget else {
            return "Delete session?"
        }
        switch target {
        case .single:
            return "Delete this session?"
        case .batch(let sessions):
            return "Delete \(sessions.count) sessions?"
        }
    }

    private var sessionDeleteConfirmButtonTitle: String {
        guard let target = pendingSessionDeleteTarget else {
            return "Delete"
        }
        switch target {
        case .single:
            return "Delete Session"
        case .batch(let sessions):
            return "Delete \(sessions.count) Sessions"
        }
    }

    private var sessionDeleteDialogMessage: String {
        guard let target = pendingSessionDeleteTarget else {
            return ""
        }
        switch target {
        case .single(let session):
            return "Session \"\(session.title)\" and all its stored chat data will be permanently removed."
        case .batch(let sessions):
            let activeIncluded = sessions.contains { $0.sessionId == appState.activeSessionId }
            if activeIncluded {
                return "Selected sessions, including the active one, will be permanently removed from storage."
            }
            return "Selected sessions and their stored chat data will be permanently removed."
        }
    }

    private func toggleSessionSelection(sessionId: String) {
        if selectedSessionIdsForBulkDelete.contains(sessionId) {
            selectedSessionIdsForBulkDelete.remove(sessionId)
            return
        }
        selectedSessionIdsForBulkDelete.insert(sessionId)
    }

    private func requestDeleteSelectedSessions() {
        guard !isDeletingSelectedSessions else { return }
        let selected = appState.sessions.filter { selectedSessionIdsForBulkDelete.contains($0.sessionId) }
        guard !selected.isEmpty else { return }
        pendingSessionDeleteTarget = .batch(selected)
        isSessionDeleteDialogPresented = true
    }

    private func performSessionDeletion(_ target: SessionDeleteTarget?) async {
        guard let target else { return }
        isDeletingSelectedSessions = true
        defer { isDeletingSelectedSessions = false }

        switch target {
        case .single(let session):
            await appState.deleteSession(session)
            selectedSessionIdsForBulkDelete.remove(session.sessionId)
        case .batch(let sessions):
            let requestedIds = Set(sessions.map(\.sessionId))
            await appState.deleteSessions(sessions)
            selectedSessionIdsForBulkDelete.subtract(requestedIds)
        }
    }
    
    // MARK: - Actions

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
                continue
            }
            accepted = true
            provider.loadItem(
                forTypeIdentifier: UTType.fileURL.identifier,
                options: nil
            ) { item, _ in
                var urls: [URL] = []
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls = [url]
                } else if let url = item as? URL {
                    urls = [url]
                } else if let text = item as? String,
                          let url = URL(string: text) {
                    urls = [url]
                }
                guard !urls.isEmpty else { return }
                Task { @MainActor in
                    appState.addDroppedFiles(urls: urls)
                }
            }
        }
        return accepted
    }

    /// Opens the Settings window
    private func openSettings() {
        navigation.openInlineSettings()
    }
}

private struct SessionManagerRow: View {
    let session: SessionListItem
    let isActive: Bool
    let isSelectedForDeletion: Bool
    let onSelect: () -> Void
    let onToggleSelection: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: ThemeConstants.spacingS) {
            Button(action: onToggleSelection) {
                Image(systemName: isSelectedForDeletion ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelectedForDeletion ? .primaryBlue : .textTertiary)
                    .font(.system(size: 16))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isSelectedForDeletion ? "Unselect for deletion" : "Select for deletion")

            Button(action: onSelect) {
                HStack(spacing: ThemeConstants.spacingS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(session.sessionId)
                            .font(.caption2.monospaced())
                            .foregroundColor(.textTertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: ThemeConstants.spacingS)

                    if isActive {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primaryBlue.opacity(0.16))
                            .foregroundColor(.primaryBlue)
                            .clipShape(Capsule())
                    }
                }
            }
            .buttonStyle(.plain)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.caption)
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(.statusError)
            #if os(macOS)
            .opacity(isHovered ? 1 : 0)
            #else
            .opacity(0.7)
            #endif
            .help("Delete session")
        }
        .padding(.horizontal, ThemeConstants.spacingS)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall)
                .fill(isActive ? Color.primaryBlue.opacity(0.1) : Color.cardBackground.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall)
                #if os(macOS)
                .stroke(isHovered ? Color.primaryBlue.opacity(0.35) : Color.clear, lineWidth: 1)
                #else
                .stroke(isActive ? Color.primaryBlue.opacity(0.2) : Color.clear, lineWidth: 1)
                #endif
        )
        .contentShape(Rectangle())
        #if os(macOS)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        #endif
    }
}

// MARK: - Compact Panel View

/// A more compact version of the panel for smaller displays
struct CompactPanelView: View {
    
    @ObservedObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState = .shared
    @ObservedObject var chatState: ChatState = .shared
    /// Session 6: the draft has its own observable (typing redraws the composer only).
    @ObservedObject private var draft: ComposerDraft = .shared
    
    var body: some View {
        VStack(spacing: 0) {
            // Minimal header
            HStack {
                Image(systemName: "brain")
                    .foregroundColor(.primaryBlue)
                
                Spacer()
                
                InlineStatusView(status: chatState.status, isConnected: connectionState.isConnected)
            }
            .padding(.horizontal, ThemeConstants.spacingS)
            .padding(.vertical, ThemeConstants.spacingXS)
            
            // Messages (limited height)
            if !chatState.messageRows.isEmpty {
                ScrollView {
                    LazyVStack(spacing: ThemeConstants.spacingS) {
                        ForEach(chatState.messageRows.suffix(3)) { row in
                            ResponseBubble(row: row, animate: row.isStreaming)
                        }
                    }
                    .padding(.horizontal, ThemeConstants.spacingS)
                }
                .frame(maxHeight: 200)
            }
            
            // Input
            SimpleInputField(
                text: $draft.text,
                placeholder: "Ask...",
                isDisabled: chatState.status.isBusy || appState.isSendingPrompt || appState.isSessionHistoryLoading,
                onSubmit: {
                    Task {
                        await appState.sendPrompt()
                    }
                }
            )
            .padding(ThemeConstants.spacingS)
        }
        .frame(width: 300, height: 300)
        .liquidGlass(cornerRadius: ThemeConstants.cornerRadiusMedium)
    }
}

// MARK: - Preview

#if DEBUG
struct MainPanelViewPreview: View {
    var body: some View {
        ZStack {
            // Background to show glass effect
            LinearGradient(
                colors: [.blue.opacity(0.2), .purple.opacity(0.2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            MainPanelView(appState: .preview)
                .frame(width: 400, height: 600)
        }
        .frame(width: 500, height: 700)
    }
}

struct MainPanelStreamingPreview: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.blue.opacity(0.2), .purple.opacity(0.2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            MainPanelView(appState: .previewStreaming)
                .frame(width: 400, height: 600)
        }
        .frame(width: 500, height: 700)
    }
}

struct MainPanelToolCallPreview: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.blue.opacity(0.2), .purple.opacity(0.2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            MainPanelView(appState: .previewWithToolCall)
                .frame(width: 400, height: 600)
        }
        .frame(width: 500, height: 700)
    }
}

struct MainPanelView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            MainPanelViewPreview()
                .previewDisplayName("Main Panel")
            
            MainPanelStreamingPreview()
                .previewDisplayName("Streaming")
            
            MainPanelToolCallPreview()
                .previewDisplayName("Tool Call")
            
            ZStack {
                LinearGradient(
                    colors: [.blue.opacity(0.2), .purple.opacity(0.2)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                
                CompactPanelView(appState: .preview)
            }
            .frame(width: 400, height: 400)
            .previewDisplayName("Compact")
        }
    }
}
#endif
