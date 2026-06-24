//
//  IOSPromptRouter.swift
//  AIAgentUI
//
//  Routes prompts through IOSGeminiService for standalone iOS mode.
//  Replaces the IPC path (ipcClient.send) when no Mac backend is connected.
//

#if os(iOS)

import Foundation
import os.log

/// Routes prompts through IOSGeminiService for standalone iOS mode.
///
/// Replaces the IPC path (ipcClient.send) when no Mac backend is connected.
/// Responsibilities:
/// 1. Construct PromptConfiguration with system instruction + tools
/// 2. Stream response via IOSGeminiService
/// 3. Drive ChatState updates (streaming text, tool calls, status)
/// 4. Persist user + assistant messages as MessageRowModels
/// 5. Handle cancellation
@MainActor
final class IOSPromptRouter {
    static let shared = IOSPromptRouter()

    private let logger = Logger(subsystem: "com.aiagent", category: "PromptRouter")

    private var currentTask: Task<Void, Never>?

    /// Monotonic generation token. Incremented on every new send so that events
    /// arriving from an older (cancelled but still-suspended) stream can be
    /// detected and dropped before they mutate the singleton `ChatState.shared`
    /// now owned by a newer send (M-11).
    private var generation: Int = 0

    private init() {}

    // MARK: - Public API

    /// Stream a prompt response through ChatState.
    ///
    /// **Important:** The caller (`AppState.sendPrompt()`) has already added the
    /// user message and a streaming assistant placeholder to `chatState.messageRows`.
    /// This method must NOT add them again.
    ///
    /// - Parameters:
    ///   - prompt: User's text prompt
    ///   - sessionId: Active session ID
    ///   - model: Selected Gemini model name
    ///   - assistantRow: The existing assistant placeholder row (already in messageRows)
    ///   - chatState: ChatState to drive with streaming updates
    ///   - geminiService: The GeminiServiceProtocol instance (IOSGeminiService)
    ///   - appState: AppState for configuration (verbosity, mode, etc.)
    func sendPrompt(
        prompt: String,
        sessionId: String,
        model: String,
        assistantRow: MessageRowModel,
        chatState: ChatState,
        geminiService: any GeminiServiceProtocol,
        appState: AppState
    ) {
        // Cancel any in-flight request
        currentTask?.cancel()

        // Bump generation so any in-flight (now-cancelled) send stops mutating
        // ChatState.shared the moment this new send takes ownership (M-11).
        generation &+= 1
        let thisGeneration = generation

        // Capture the task locally so the unconditional `currentTask = nil` at the
        // end of executeSend only clears the property when *this* task is still the
        // active one. Otherwise a cancelled task A finishing after B started would
        // clobber B's handle, making cancel() a silent no-op (H-9).
        var thisTask: Task<Void, Never>!
        thisTask = Task { @MainActor in
            await executeSend(
                prompt: prompt,
                sessionId: sessionId,
                model: model,
                assistantRow: assistantRow,
                chatState: chatState,
                geminiService: geminiService,
                appState: appState,
                generation: thisGeneration
            )
            // Only clear the property if THIS task is still the active one. A
            // cancelled task A finishing after a newer task B started must not
            // clobber B's handle, which would make cancel() a silent no-op (H-9).
            // Task is Equatable by identity.
            if self.currentTask == thisTask {
                self.currentTask = nil
            }
        }
        currentTask = thisTask
    }

    /// Cancel the current in-flight request.
    func cancel() {
        currentTask?.cancel()
        currentTask = nil
    }

    // MARK: - Private

    private func executeSend(
        prompt: String,
        sessionId: String,
        model: String,
        assistantRow: MessageRowModel,
        chatState: ChatState,
        geminiService: any GeminiServiceProtocol,
        appState: AppState,
        generation thisGeneration: Int
    ) async {
        // User message and assistant placeholder are already in chatState.messageRows
        // (added by AppState.sendPrompt). We just drive the streaming updates.

        // True only while this send still owns ChatState.shared. A newer send bumps
        // `generation`, after which an event from this (now-superseded) stream must
        // NOT mutate shared state (M-11).
        func ownsSharedState() -> Bool { generation == thisGeneration }

        await IOSSessionStore.shared.appendMessage(
            sessionId: sessionId,
            role: MessageRole.user.rawValue,
            content: prompt
        )

        // -- Step 1: Build conversation history -----------------------------------
        // Gather recent user/assistant messages (excluding the just-added ones)
        // to provide context to Gemini.
        let history = buildHistory(from: chatState.messageRows, excludingLast: 2)

        // -- Step 5: Build system instruction --------------------------------------
        let systemInstruction = buildSystemInstruction(appState: appState)

        // -- Step 6: Build PromptConfiguration and call service --------------------
        let config = PromptConfiguration(
            text: prompt,
            model: model,
            sessionId: sessionId,
            executionMode: appState.executionMode.rawValue,
            history: history,
            systemInstruction: systemInstruction,
            tools: ToolRegistry.allIOSTools(),
            inputPaths: appState.droppedFilePaths,
            verbosity: appState.responseVerbosity.rawValue,
            deepThink: appState.deepThinkEnabled
        )

        logger.info("Sending prompt: model=\(model) session=\(sessionId) history=\(history.count)")

        let stream = geminiService.sendPrompt(config)

        // -- Step 7: Consume stream events and drive ChatState --------------------
        if ownsSharedState() {
            chatState.status = .streaming
            chatState.streamingText = ""
        }
        var didPersistAssistantMessage = false

        func persistAssistantMessageIfNeeded(_ content: String) async {
            guard !didPersistAssistantMessage else { return }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }

            var storedToolCalls: [StoredToolCall]? = nil
            if let toolCall = chatState.currentToolCall {
                let arguments = serializeToolArguments(toolCall.arguments)
                storedToolCalls = [
                    StoredToolCall(
                        name: toolCall.name,
                        arguments: arguments,
                        result: toolCall.result,
                        status: toolCall.status == .failed ? "failed" : "success"
                    )
                ]
            }

            _ = await IOSSessionStore.shared.appendMessage(
                sessionId: sessionId,
                role: MessageRole.assistant.rawValue,
                content: trimmed,
                toolCalls: storedToolCalls
            )
            didPersistAssistantMessage = true
        }

        do {
            for try await event in stream {
                try Task.checkCancellation()

                // If a newer send has taken ownership of ChatState.shared, this
                // (now-superseded) stream must stop mutating it. Cancellation is
                // cooperative, so an event can still arrive here after the switch
                // to a newer generation — drop it (M-11).
                guard ownsSharedState() else { continue }

                switch event {
                case .text(let delta):
                    chatState.streamingText += delta
                    assistantRow.appendContent(delta)

                case .toolCall(let toolCallEvent):
                    chatState.status = .callingTool(toolName: toolCallEvent.name)
                    chatState.statusDetail = "Executing \(toolCallEvent.name)..."

                    // Convert AnySendable arguments to ArgumentValue for ToolCall model.
                    var argValues: [String: ArgumentValue] = [:]
                    for (key, anySendable) in toolCallEvent.arguments {
                        if let argVal = ArgumentValue.from(anySendable.value) {
                            argValues[key] = argVal
                        }
                    }
                    let toolCall = ToolCall(
                        name: toolCallEvent.name,
                        arguments: argValues,
                        status: .executing
                    )
                    chatState.currentToolCall = toolCall

                case .toolResult(let name, let content):
                    // Tool completed, model will continue generating.
                    chatState.statusDetail = "\(name) completed"
                    chatState.status = .streaming
                    // Update tool call status if it matches.
                    if var tc = chatState.currentToolCall, tc.name == name {
                        tc.status = .success
                        tc.result = content
                        chatState.currentToolCall = tc
                    }

                case .statusUpdate(let status, let detail):
                    chatState.statusDetail = detail ?? status

                case .complete(let finalContent):
                    let responseText = finalContent ?? chatState.streamingText
                    chatState.streamingText = ""
                    chatState.status = .complete
                    chatState.statusDetail = ""

                    // Finalize the assistant row.
                    assistantRow.replaceContent(responseText)
                    assistantRow.isStreaming = false
                    await persistAssistantMessageIfNeeded(responseText)

                    logger.info("Prompt complete: \(responseText.prefix(80))...")

                case .error(let message):
                    chatState.status = .error(message: message)
                    chatState.statusDetail = message
                    assistantRow.isStreaming = false
                    if assistantRow.content.isEmpty {
                        assistantRow.replaceContent("Error: \(message)")
                    }
                    await persistAssistantMessageIfNeeded(assistantRow.content)
                    logger.error("Stream error: \(message)")

                case .cancelled:
                    chatState.status = .idle
                    chatState.statusDetail = ""
                    chatState.streamingText = ""
                    let existingContent = assistantRow.content
                    assistantRow.isStreaming = false
                    if assistantRow.content.isEmpty {
                        assistantRow.replaceContent("(Cancelled)")
                    }
                    await persistAssistantMessageIfNeeded(existingContent)
                }
            }

            // Stream ended without explicit .complete — finalize if still streaming.
            if assistantRow.isStreaming {
                let text = ownsSharedState() ? chatState.streamingText : ""
                if !text.isEmpty {
                    assistantRow.replaceContent(text)
                }
                assistantRow.isStreaming = false
                if ownsSharedState() {
                    chatState.streamingText = ""
                    if chatState.status == .streaming {
                        chatState.status = .complete
                        chatState.statusDetail = ""
                    }
                }
                await persistAssistantMessageIfNeeded(assistantRow.content)
            }

        } catch is CancellationError {
            if ownsSharedState() {
                chatState.status = .idle
                chatState.statusDetail = ""
                chatState.streamingText = ""
            }
            let existingContent = assistantRow.content
            assistantRow.isStreaming = false
            if assistantRow.content.isEmpty {
                assistantRow.replaceContent("(Cancelled)")
            }
            await persistAssistantMessageIfNeeded(existingContent)
            logger.info("Prompt cancelled by user")
        } catch {
            if ownsSharedState() {
                chatState.status = .error(message: error.localizedDescription)
                chatState.statusDetail = error.localizedDescription
            }
            assistantRow.isStreaming = false
            if assistantRow.content.isEmpty {
                assistantRow.replaceContent("Error: \(error.localizedDescription)")
            }
            await persistAssistantMessageIfNeeded(assistantRow.content)
            logger.error("Prompt failed: \(error.localizedDescription)")
        }
    }

    // MARK: - History Building

    /// Builds conversation history from existing message rows, excluding the
    /// last N rows (typically the just-appended user + assistant placeholders).
    private func buildHistory(
        from rows: [MessageRowModel],
        excludingLast count: Int
    ) -> [ChatMessage] {
        let eligible = rows.dropLast(count)
        // Take the most recent 20 turns to keep context within limits.
        let recent = eligible.suffix(20)
        return recent.compactMap { row in
            let chatRole: ChatRole
            switch row.role {
            case .user:
                chatRole = .user
            case .assistant:
                chatRole = .model
            case .system:
                // Skip system messages in history sent to Gemini.
                return nil
            }
            guard !row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return ChatMessage(
                role: chatRole,
                content: row.content,
                timestamp: row.timestamp
            )
        }
    }

    // MARK: - System Instruction

    /// Builds a lean system instruction for standalone iOS mode.
    private func buildSystemInstruction(appState: AppState) -> String {
        let verbosity = appState.responseVerbosity.rawValue

        return """
        You are an AI assistant running on an iOS device in standalone mode. \
        You help users find files, read documents, browse the web, manage notes, \
        and automate tasks on their device.

        Guidelines:
        - Be helpful, concise, and accurate.
        - Response verbosity preference: \(verbosity). \
        Adjust detail level accordingly (brief = short answers, medium = balanced, verbose = thorough).
        - When the user asks to find or open files, use the available tools.
        - When browsing the web, respect the user's browse restriction profile.
        - For file operations on iOS, the user must grant folder access first. \
        If a search returns no results, suggest using grant_folder_access to add folders.
        - Format responses in Markdown when appropriate.
        - If a tool call fails, explain the error clearly and suggest alternatives.
        """
    }

    private func serializeToolArguments(_ arguments: [String: ArgumentValue]) -> String {
        let raw = arguments.mapValues(\.rawValue)
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

#endif
