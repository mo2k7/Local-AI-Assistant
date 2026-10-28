//
//  MainInputAreaView.swift
//  AIAgentUI
//
//  Redesign T02: hosts the composer (Surface 02 · 1b) and wires it to the
//  existing app paths. Isolated from `MainPanelView` so typing and streaming
//  don't re-render the panel root.
//

import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct MainInputAreaView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var chatState: ChatState = .shared
    /// Session 6: the draft has its own observable (typing redraws the composer only).
    @ObservedObject private var draft: ComposerDraft = .shared
    @ObservedObject var recorder: TimelineRunRecorder
    /// Session 2: the chat's skill-mode pill.
    @ObservedObject private var skillModes: SkillModeStore = .shared
    @Binding var isFileDropTargeted: Bool
    @Binding var showFilePicker: Bool
    /// Esc may also stop a run (false while an overlay, alert or popover owns Esc).
    var allowsEscapeToStop: Bool = false

    var body: some View {
        ComposerView(
            text: $draft.text,
            state: agentState,
            mode: appState.executionMode,
            deepThink: appState.deepThinkEnabled,
            skillMode: skillModes.mode(for: appState.activeSessionId),
            attachments: attachments,
            context: context,
            isInputBlocked: appState.isSessionHistoryLoading,
            allowsEscapeToStop: allowsEscapeToStop,
            hostBanner: hostBanner,
            onDismissHostBanner: isFileDropTargeted ? nil : { appState.lastError = nil },
            actions: actions,
            externalFocusRequest: chatState.composerFocusRequest,
            pausedLabel: chatState.status.isBusy ? ChatPause.shared.label(for: appState.currentPromptRequestID) : nil
        )
        // A pause ends with its own prompt (AppState.installChatPause), not when the chat on
        // screen goes idle: switching to another chat leaves a paused one paused.
        #if os(iOS)
        .padding(.bottom, ThemeConstants.spacingXS) // Extra clearance above the home indicator
        #endif
    }

    // MARK: State

    private var agentState: ComposerAgentState {
        let pendingCard = TimelineLive.pendingApproval(
            toolCall: chatState.currentToolCall, isCancellationInFlight: chatState.isCancellationInFlight)
        return ComposerAgentState.derive(
            status: chatState.status,
            hasPendingApproval: pendingCard != nil || appState.pendingDestructiveToolCall != nil,
            isSending: appState.isSendingPrompt)
    }

    private var attachments: [ComposerAttachment] {
        appState.droppedFilePaths.map { path in
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            return ComposerAttachment(
                id: path, label: URL(fileURLWithPath: path).lastPathComponent,
                isFolder: exists && isDirectory.boolValue)
        }
    }

    private var lastUserRow: MessageRowModel? {
        chatState.messageRows.last { $0.role == .user }
    }

    private var lastReply: String? {
        guard let row = chatState.messageRows.last(where: { $0.role == .assistant }), !row.isStreaming
        else { return nil }
        let text = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var context: ComposerContext {
        let last = lastUserRow
        return ComposerContext(
            mode: appState.executionMode,
            deepThink: appState.deepThinkEnabled,
            agentState: agentState,
            lastMessage: last?.content,
            lastMessageAge: last.map { ComposerCopy.age(of: $0.timestamp) },
            clipboardPreview: nil,
            hasReplyToSave: lastReply != nil,
            canCompact: appState.supportsBackendFeature("context.compact"))
    }

    private var hostBanner: ComposerBanner? {
        if isFileDropTargeted { return .dropTarget("Drop files to attach them to this request") }
        if let error = appState.lastError, chatState.status.isError { return .error(error) }
        return nil
    }

    // MARK: Actions (existing app paths only)

    private var actions: ComposerActions {
        ComposerActions(
            send: { edited in
                if edited { recorder.noteNextRunIsEdit() }
                Task { await appState.sendPrompt() }
            },
            stop: {
                // Asks first when its helpers are still going; notes the stop when it happens.
                Task { await appState.stopChat() }
            },
            setMode: { appState.setExecutionMode($0) },
            toggleDeepThink: { appState.setDeepThinkEnabled(!appState.deepThinkEnabled) },
            removeAttachment: { appState.removeDroppedFile(path: $0) },
            chooseFiles: { showFilePicker = true },
            clipboardText: {
                #if os(macOS)
                NSPasteboard.general.string(forType: .string)
                #else
                UIPasteboard.general.string
                #endif
            },
            openTerminal: { AppNavigation.shared.openFullWindow(tab: .terminal) },
            noteFromReply: { done in
                guard let reply = lastReply else { return }
                appState.createNote(content: reply) { note in
                    MainActor.assumeIsolated { done(note.title) }
                }
            },
            steer: steerAction,
            setSkillMode: { skillModes.set($0, for: appState.activeSessionId) },
            sendToBackground: {
                #if os(macOS)
                let task = chatState.currentInput
                let files = appState.droppedFilePaths
                let mode = skillModes.mode(for: appState.activeSessionId)
                let client = appState.ipcClientForSkillsInbox
                let cap = BackgroundCapStore.shared.cap
                chatState.currentInput = ""
                Task { @MainActor in
                    do {
                        _ = try await BackgroundTaskLauncher.start(task: task, attachments: files,
                                                                   mode: mode, cap: cap,
                                                                   runs: client, transport: client)
                        // Only after the start: a refusal leaves the files on the draft.
                        appState.droppedFilePaths = BackgroundTaskLauncher.remaining(
                            current: appState.droppedFilePaths, sent: files)
                        await InboxModel.shared.reload()
                    } catch {
                        if chatState.currentInput.isEmpty { chatState.currentInput = task }
                        appState.lastError = error.skillsInboxMessage
                    }
                }
                #endif
            },
            continueTask: continueAction,
            togglePause: togglePauseAction,
            compactNow: compactNowAction
        )
    }

    /// Session 1, ⌘⌥P: pause the chat prompt after this step, or let it go on.
    private var togglePauseAction: (@MainActor () -> Void)? {
        guard appState.supportsBackendFeature("prompt.pause") else { return nil }
        return {
            guard let requestID = appState.currentPromptRequestID else { return }
            let pausing = ChatPause.shared.phase(for: requestID) == nil
            Task { @MainActor in
                do {
                    try await ChatPause.shared.toggle(requestID: requestID, client: appState.promptPausing)
                } catch {
                    appState.lastError = pausing ? PaletteLiveCopy.pauseNotSent : PaletteLiveCopy.continueNotSent
                }
            }
        }
    }

    /// Session 7: Compact Now. A running prompt stores its finished results at its next step;
    /// an idle chat starts a fresh context from its next message.
    private var compactNowAction: (@MainActor (_ done: @escaping @MainActor (Bool, String) -> Void)
                                   -> Void)? {
        #if os(macOS)
        guard appState.supportsBackendFeature("context.compact") else { return nil }
        return { done in
            ContextCompactNow.run(client: appState.ipcClientForSkillsInbox,
                                  runningRequestID: appState.currentPromptRequestID,
                                  sessionID: appState.activeSessionId, done: done)
        }
        #else
        return nil
        #endif
    }

    /// Session 1: the paused chat prompt goes on (`prompt.continue`), when the backend can.
    private var continueAction: (@MainActor () -> Void)? {
        guard appState.supportsBackendFeature("prompt.continue") else { return nil }
        return {
            guard let requestID = appState.currentPromptRequestID else { return }
            Task { @MainActor in
                do {
                    try await ChatPause.shared.resume(requestID: requestID, client: appState.promptPausing)
                } catch {
                    appState.lastError = PaletteLiveCopy.continueNotSent
                }
            }
        }
    }

    /// Corrections while it runs, when the backend takes them.
    private var steerAction: (@MainActor (String, SteerHow) async -> ComposerSteerResult)? {
        guard appState.supportsBackendFeature("prompt.steer") else { return nil }
        return { text, how in await steerCurrentPrompt(text, how: how) }
    }

    /// A correction to the running prompt (`prompt.steer`). While its approval card waits, the
    /// correction is the answer: the card is denied through its own Deny path and the agent
    /// revises before asking again (Surface 02: waiting → "tell it what to change").
    private func steerCurrentPrompt(_ text: String, how: SteerHow) async -> ComposerSteerResult {
        guard let requestID = appState.currentPromptRequestID else { return .notSent }
        let waiting = agentState == .waiting
        let card = TimelineLive.pendingApproval(
            toolCall: chatState.currentToolCall, isCancellationInFlight: chatState.isCancellationInFlight)
        do {
            try await ChatCorrections.shared.send(text, how: how, requestID: requestID,
                                                  client: appState.promptSteering, recorder: recorder)
        } catch {
            return .notSent
        }
        guard waiting else { return .sent }
        if let card, let model = ApprovalCardRegistry.shared.existingModel(for: card.approvalId),
           model.buttonsEnabled {
            model.choose(.deny)
            return .revising
        }
        return .afterCard
    }
}
