//
//  SiriAgentEngine.swift
//  AIAgentUI
//
//  Bridge between Siri App Intents and the full iOS Gemini runtime.
//  Siri uses the same tool-calling loop as the main iPhone agent so
//  file search, browsing, notes, and document work execute end-to-end.
//  Conversation history is persisted via AppGroupStorage.
//

#if os(iOS)

import Foundation

/// Immutable snapshot of the current Siri agent state.
struct AgentSnapshot: Sendable {
    let status: SiriAgentStatus
    let currentQuery: String?
    let responseText: String
    let activeToolCall: ToolCallInfo?
    let permissionPrompt: PermissionPromptInfo?
    let documentPreview: DocumentInfo?
    let suggestedFollowUps: [String]
    let hasError: Bool
    let errorMessage: String?
}

enum SiriAgentStatus: String, Sendable {
    case idle
    case thinking
    case toolRunning
    case complete
    case error
}

struct ToolCallInfo: Sendable {
    let name: String
    let status: String
}

struct PermissionPromptInfo: Sendable {
    let kind: String
    let title: String
    let message: String
    let buttonTitle: String
    let reason: String?
}

struct DocumentInfo: Sendable {
    let path: String
    let title: String
}

private struct SiriExecutionPreferences: Sendable {
    let model: String
    let executionMode: String
    let verbosity: String
    let browseProfile: String
    let deepThink: Bool
}

private final class SiriTimeoutRaceState: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false

    func claimResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard !didResume else { return false }
        didResume = true
        return true
    }
}

/// Engine that drives AI conversations from Siri intents.
///
/// Siri uses the same `IOSGeminiService` tool-calling runtime as the main
/// iPhone app, while persisting enough state into `AppGroupStorage` for the
/// Siri snippet to show the current prompt, tool execution, and final result.
final class SiriAgentEngine: Sendable {

    static let shared = SiriAgentEngine()

    private init() {}

    // MARK: - Query Submission

    /// Maximum time Siri allows for intent execution before killing it.
    /// We use 12s to leave headroom for snapshot building and dialog construction.
    private static let siriTimeoutSeconds: UInt64 = 12

    /// Submits a query using the full iOS Gemini runtime with tool calling.
    /// Wraps execution in a timeout so Siri doesn't kill the intent silently.
    func submitQuery(_ query: String) async -> String {
        await executeWithTimeout(query)
    }

    /// Submits a query using the same streaming runtime as `submitQuery`.
    func submitQueryStreaming(_ query: String) async -> String {
        await executeWithTimeout(query)
    }

    private func executeWithTimeout(_ query: String) async -> String {
        let normalizedQuery = normalizeVoiceQuery(query)
        let raceState = SiriTimeoutRaceState()

        return await withCheckedContinuation { continuation in
            let queryTask = Task(priority: .userInitiated) { [self] in
                let result = await executeQuery(normalizedQuery)
                guard raceState.claimResume() else { return }
                continuation.resume(returning: result)
            }

            Task(priority: .utility) { [self] in
                try? await Task.sleep(nanoseconds: Self.siriTimeoutSeconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                guard raceState.claimResume() else { return }

                let timeoutResult = finalizeTimedOutQuery(query: normalizedQuery)
                continuation.resume(returning: timeoutResult)
                queryTask.cancel()
            }
        }
    }

    /// Prepares the Siri surface for a launch-only invocation so Siri can
    /// present suggestions without opening the app.
    func prepareVoiceLaunch() -> AgentSnapshot {
        AppGroupStorage.shared.resetSiriSnippetState()
        AppGroupStorage.shared.siriSuggestedFollowUps = launchSuggestions
        return currentSnapshot()
    }

    // MARK: - Document Loading

    /// Loads a document for preview tracking.
    func loadDocument(path: String) {
        AppGroupStorage.shared.siriDocumentPath = path
        AppGroupStorage.shared.siriDocumentTitle = URL(fileURLWithPath: path).lastPathComponent
    }

    // MARK: - State

    /// Short dialog summary for Siri's spoken response.
    func currentDialogSummary() -> String {
        let response = AppGroupStorage.shared.siriSnippetResponse ?? ""
        if response.isEmpty { return "I couldn't generate a response." }
        return response.count > 300 ? String(response.prefix(300)) + "…" : response
    }

    /// Builds a snapshot of the current Siri surface state for snippet rendering.
    func currentSnapshot() -> AgentSnapshot {
        let storage = AppGroupStorage.shared
        let status: SiriAgentStatus
        if storage.siriHasError {
            status = .error
        } else if storage.agentIsExecuting,
                  let toolName = storage.siriActiveToolName,
                  !toolName.isEmpty {
            status = .toolRunning
        } else if storage.agentIsExecuting {
            status = .thinking
        } else if let response = storage.siriSnippetResponse, !response.isEmpty {
            status = .complete
        } else {
            status = .idle
        }

        let activeTool: ToolCallInfo?
        if let name = storage.siriActiveToolName, !name.isEmpty {
            activeTool = ToolCallInfo(
                name: name,
                status: storage.siriActiveToolStatus ?? "Running"
            )
        } else {
            activeTool = nil
        }

        let documentPreview: DocumentInfo?
        if let path = storage.siriDocumentPath,
           let title = storage.siriDocumentTitle,
           !path.isEmpty,
           !title.isEmpty {
            documentPreview = DocumentInfo(path: path, title: title)
        } else {
            documentPreview = nil
        }

        let permissionPrompt: PermissionPromptInfo?
        if let kind = storage.siriPermissionKind,
           let title = storage.siriPermissionTitle,
           let message = storage.siriPermissionMessage,
           let buttonTitle = storage.siriPermissionButtonTitle,
           !kind.isEmpty,
           !title.isEmpty,
           !message.isEmpty,
           !buttonTitle.isEmpty {
            permissionPrompt = PermissionPromptInfo(
                kind: kind,
                title: title,
                message: message,
                buttonTitle: buttonTitle,
                reason: storage.siriPermissionReason
            )
        } else {
            permissionPrompt = nil
        }

        return AgentSnapshot(
            status: status,
            currentQuery: storage.siriCurrentQuery,
            responseText: storage.siriSnippetResponse ?? "",
            activeToolCall: activeTool,
            permissionPrompt: permissionPrompt,
            documentPreview: documentPreview,
            suggestedFollowUps: storage.siriSuggestedFollowUps,
            hasError: storage.siriHasError,
            errorMessage: storage.siriErrorMessage
        )
    }

    /// Clears conversation history for a fresh start.
    func clearHistory() {
        AppGroupStorage.shared.resetSiriSnippetState()
    }

    /// Requests folder access directly from the Siri snippet so the user can
    /// keep the workflow inside the AI Agent surface.
    @MainActor
    func requestFolderAccess(reason: String?) async -> String {
        let resolvedReason = normalizedPermissionReason(reason)
        AppGroupStorage.shared.siriHasError = false
        AppGroupStorage.shared.siriErrorMessage = nil
        AppGroupStorage.shared.siriActiveToolName = "grant_folder_access"
        AppGroupStorage.shared.currentToolName = "grant_folder_access"
        AppGroupStorage.shared.siriActiveToolStatus = "Waiting for approval"
        AppGroupStorage.shared.agentIsExecuting = true
        AppGroupStorage.shared.siriSnippetResponse = "AI Agent is requesting folder access so it can continue here in Siri."

        let result = await IOSToolExecutor.shared.execute(
            name: "grant_folder_access",
            arguments: [
                "action": "add",
                "reason": resolvedReason,
            ]
        )

        AppGroupStorage.shared.agentIsExecuting = false
        AppGroupStorage.shared.siriActiveToolStatus = nil
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.currentToolName = nil

        let status = (result["status"] as? String ?? "failed").lowercased()
        switch status {
        case "success":
            clearPermissionPrompt()
            let folderName = result["folder_name"] as? String
            let response = folderName.map {
                "Folder access granted for \($0). AI Agent can continue the task from this Siri panel."
            } ?? "Folder access granted. AI Agent can continue the task from this Siri panel."
            AppGroupStorage.shared.siriSnippetResponse = response
            AppGroupStorage.shared.siriSuggestedFollowUps = followUpsAfterPermissionGranted()
            return response

        case "cancelled":
            let response = "Folder access was cancelled. You can grant it again below without leaving Siri."
            AppGroupStorage.shared.siriSnippetResponse = response
            AppGroupStorage.shared.siriSuggestedFollowUps = launchSuggestions
            setFolderAccessPermissionPrompt(reason: resolvedReason)
            return response

        default:
            let rawError = (result["error"] as? String) ?? ""
            let trimmedError = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
            let response = trimmedError.isEmpty
                ? "Folder access could not be completed."
                : trimmedError
            AppGroupStorage.shared.siriHasError = true
            AppGroupStorage.shared.siriErrorMessage = response
            AppGroupStorage.shared.siriSnippetResponse = response
            AppGroupStorage.shared.siriSuggestedFollowUps = launchSuggestions
            setFolderAccessPermissionPrompt(reason: resolvedReason)
            return response
        }
    }

    // MARK: - Private

    /// Resolves the API key from process-safe sources.
    private func resolveAPIKey() -> String {
        // App Group storage (shared with widgets, Siri, extensions).
        if let key = AppGroupStorage.shared.apiKey, !key.isEmpty {
            return key
        }
        // Fallback to standard UserDefaults.
        if let key = UserDefaults.standard.string(forKey: "gemini_api_key"), !key.isEmpty {
            return key
        }
        return ""
    }

    private func executeQuery(_ query: String) async -> String {
        let apiKey = resolveAPIKey()

        guard !apiKey.isEmpty else {
            AppGroupStorage.shared.siriCurrentQuery = query
            AppGroupStorage.shared.siriHasError = true
            AppGroupStorage.shared.siriErrorMessage = "API key missing. Open the AI Agent app and add it in Settings."
            AppGroupStorage.shared.siriSnippetResponse = nil
            AppGroupStorage.shared.siriSuggestedFollowUps = launchSuggestions
            return "API key is missing. Please open the AI Agent app and configure your Gemini API key in Settings."
        }

        let priorStoredHistory = AppGroupStorage.shared.siriConversationHistory
        let preferences = resolveExecutionPreferences()
        let config = PromptConfiguration(
            text: query,
            model: preferences.model,
            executionMode: preferences.executionMode,
            history: buildHistory(from: priorStoredHistory),
            systemInstruction: buildSystemInstruction(preferences: preferences),
            tools: ToolRegistry.allIOSTools(),
            verbosity: preferences.verbosity,
            browseProfile: preferences.browseProfile,
            deepThink: preferences.deepThink
        )

        resetStateForNewQuery(query)
        AppGroupStorage.shared.addRecentQuery(query)

        var storedHistory = priorStoredHistory
        storedHistory.append(["role": "user", "content": query])
        AppGroupStorage.shared.siriConversationHistory = storedHistory

        let service = await IOSGeminiService(apiKey: apiKey)

        return await withTaskCancellationHandler(operation: {
            let stream = await service.sendPrompt(config)

            var responseText = ""
            var encounteredError: String?
            var toolStep = 0

            // Always clean up execution state, even if cancelled mid-stream.
            defer {
                AppGroupStorage.shared.agentIsExecuting = false
                AppGroupStorage.shared.siriActiveToolName = nil
                AppGroupStorage.shared.siriActiveToolStatus = nil
                AppGroupStorage.shared.currentToolName = nil
            }

            do {
                for try await event in stream {
                    try Task.checkCancellation()
                    switch event {
                    case .text(let delta):
                        responseText += delta
                        AppGroupStorage.shared.siriSnippetResponse = responseText
                        AppGroupStorage.shared.siriActiveToolStatus = responseText.isEmpty
                            ? "Working"
                            : "Responding"

                    case .toolCall(let toolCall):
                        toolStep += 1
                        AppGroupStorage.shared.siriActiveToolName = toolCall.name
                        AppGroupStorage.shared.currentToolName = toolCall.name
                        AppGroupStorage.shared.siriActiveToolStatus = humanReadableStatus(
                            toolCall.status,
                            fallback: "Executing step \(toolStep)"
                        )

                    case .toolResult(let name, let content):
                        AppGroupStorage.shared.siriActiveToolName = name
                        AppGroupStorage.shared.currentToolName = name
                        AppGroupStorage.shared.siriActiveToolStatus = "Completed"
                        // Show a human-readable status, NOT the raw tool JSON.
                        if responseText.isEmpty {
                            let summary = humanReadableToolSummary(tool: name, content: content)
                            AppGroupStorage.shared.siriSnippetResponse = summary
                        }
                        capturePermissionPrompt(fromTool: name, content: content)
                        captureDocumentPreview(from: content)

                    case .statusUpdate(_, let detail):
                        if let detail, !detail.isEmpty {
                            AppGroupStorage.shared.siriActiveToolStatus = detail
                        }

                    case .complete(let finalContent):
                        if let finalContent, !finalContent.isEmpty {
                            responseText = finalContent
                        } else if responseText.isEmpty,
                                  let partial = AppGroupStorage.shared.siriSnippetResponse,
                                  !partial.isEmpty {
                            responseText = partial
                        }

                        return finalizeSuccessfulQuery(
                            query: query,
                            responseText: responseText.isEmpty
                                ? "The agent finished, but no text was returned."
                                : responseText,
                            history: storedHistory
                        )

                    case .error(let message):
                        encounteredError = message
                        throw NSError(domain: "SiriAgentEngine", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: message,
                        ])

                    case .cancelled:
                        encounteredError = "The request was cancelled."
                        throw CancellationError()
                    }
                }
            } catch is CancellationError {
                if Task.isCancelled {
                    return finalizeTimedOutQuery(query: query)
                }

                return finalizeFailedQuery(
                    query: query,
                    history: storedHistory,
                    message: encounteredError ?? "The request was cancelled."
                )
            } catch {
                return finalizeFailedQuery(
                    query: query,
                    history: storedHistory,
                    message: encounteredError ?? error.localizedDescription
                )
            }

            return finalizeSuccessfulQuery(
                query: query,
                responseText: responseText.isEmpty
                    ? "The agent finished, but no text was returned."
                    : responseText,
                history: storedHistory
            )
        }, onCancel: {
            Task {
                await service.cancelCurrentRequest()
            }
        })
    }

    private func resetStateForNewQuery(_ query: String) {
        AppGroupStorage.shared.siriHasError = false
        AppGroupStorage.shared.siriErrorMessage = nil
        AppGroupStorage.shared.siriCurrentQuery = query
        AppGroupStorage.shared.siriSnippetResponse = nil
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.siriActiveToolStatus = "Thinking"
        AppGroupStorage.shared.currentToolName = nil
        AppGroupStorage.shared.agentIsExecuting = true
        AppGroupStorage.shared.lastQueryTime = Date()
        clearPermissionPrompt()
    }

    private func finalizeSuccessfulQuery(
        query: String,
        responseText: String,
        history: [[String: String]]
    ) -> String {
        AppGroupStorage.shared.siriSnippetResponse = responseText
        AppGroupStorage.shared.siriSuggestedFollowUps = suggestedFollowUps(for: query, response: responseText)
        AppGroupStorage.shared.siriActiveToolStatus = nil
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.currentToolName = nil
        AppGroupStorage.shared.agentIsExecuting = false
        AppGroupStorage.shared.lastResponse = String(responseText.prefix(500))
        AppGroupStorage.shared.lastQueryTime = Date()

        var updatedHistory = history
        updatedHistory.append(["role": "model", "content": responseText])
        AppGroupStorage.shared.siriConversationHistory = updatedHistory
        return responseText
    }

    private func finalizeFailedQuery(
        query: String,
        history: [[String: String]],
        message: String
    ) -> String {
        AppGroupStorage.shared.siriHasError = true
        AppGroupStorage.shared.siriErrorMessage = message
        AppGroupStorage.shared.siriSuggestedFollowUps = launchSuggestions
        AppGroupStorage.shared.siriActiveToolStatus = nil
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.currentToolName = nil
        AppGroupStorage.shared.agentIsExecuting = false
        AppGroupStorage.shared.siriConversationHistory = history

        if let partial = AppGroupStorage.shared.siriSnippetResponse, !partial.isEmpty {
            return partial
        }
        return "Error: \(message)"
    }

    private func finalizeTimedOutQuery(query: String) -> String {
        let partial = (AppGroupStorage.shared.siriSnippetResponse ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let response = partial.isEmpty
            ? "AI Agent is still working on this. Open the app to see the full result."
            : partial

        AppGroupStorage.shared.siriHasError = false
        AppGroupStorage.shared.siriErrorMessage = nil
        AppGroupStorage.shared.siriSnippetResponse = response
        AppGroupStorage.shared.siriActiveToolStatus = nil
        AppGroupStorage.shared.siriActiveToolName = nil
        AppGroupStorage.shared.currentToolName = nil
        AppGroupStorage.shared.agentIsExecuting = false
        AppGroupStorage.shared.lastResponse = String(response.prefix(500))
        AppGroupStorage.shared.lastQueryTime = Date()

        if AppGroupStorage.shared.siriSuggestedFollowUps.isEmpty {
            AppGroupStorage.shared.siriSuggestedFollowUps = suggestedFollowUps(
                for: query,
                response: response
            )
        }

        return response
    }

    private func capturePermissionPrompt(fromTool name: String, content: String) {
        let normalized = content.lowercased()

        if name == "search_files",
           normalized.contains("grant_folder_access"),
           (normalized.contains("action_needed")
            || normalized.contains("cannot see the user's files due to sandboxing")
            || normalized.contains("must now call")) {
            setFolderAccessPermissionPrompt(reason: folderAccessReasonForCurrentQuery())
            if AppGroupStorage.shared.siriSnippetResponse?.isEmpty ?? true {
                AppGroupStorage.shared.siriSnippetResponse =
                    "AI Agent needs folder access before it can search your files on iPhone. Grant access below and the task can continue here in Siri."
            }
            return
        }

        if name == "grant_folder_access" {
            if normalized.contains("\"status\": \"success\"") {
                clearPermissionPrompt()
            } else if normalized.contains("\"status\": \"cancelled\"") {
                setFolderAccessPermissionPrompt(reason: normalizedPermissionReason(nil))
            }
        }
    }

    private func setFolderAccessPermissionPrompt(reason: String?) {
        AppGroupStorage.shared.siriPermissionKind = "folder_access"
        AppGroupStorage.shared.siriPermissionTitle = "Folder access needed"
        AppGroupStorage.shared.siriPermissionMessage =
            "AI Agent needs permission to search your files on this iPhone. Grant access here and the work can continue inside the Siri panel."
        AppGroupStorage.shared.siriPermissionButtonTitle = "Grant Folder Access"
        AppGroupStorage.shared.siriPermissionReason = normalizedPermissionReason(reason)
    }

    private func clearPermissionPrompt() {
        AppGroupStorage.shared.siriPermissionKind = nil
        AppGroupStorage.shared.siriPermissionTitle = nil
        AppGroupStorage.shared.siriPermissionMessage = nil
        AppGroupStorage.shared.siriPermissionButtonTitle = nil
        AppGroupStorage.shared.siriPermissionReason = nil
    }

    private func normalizedPermissionReason(_ reason: String?) -> String {
        let trimmedReason = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedReason.isEmpty {
            return trimmedReason
        }
        return folderAccessReasonForCurrentQuery()
    }

    private func folderAccessReasonForCurrentQuery() -> String {
        let currentQuery = (AppGroupStorage.shared.siriCurrentQuery ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentQuery.isEmpty {
            return "AI Agent needs folder access to complete: \(currentQuery)"
        }
        return "AI Agent needs folder access to search your files on iPhone."
    }

    private func followUpsAfterPermissionGranted() -> [String] {
        var suggestions: [String] = []
        if let query = AppGroupStorage.shared.siriCurrentQuery,
           !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            suggestions.append(query)
        }
        suggestions.append(contentsOf: launchSuggestions)

        var seen = Set<String>()
        let deduped = suggestions.filter { seen.insert($0).inserted }
        return Array(deduped.prefix(3))
    }

    private func resolveExecutionPreferences() -> SiriExecutionPreferences {
        let defaults = UserDefaults.standard
        let selectedModel = (defaults.string(forKey: "selectedModel") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let verbosity = defaults.string(forKey: "responseVerbosity") ?? "medium"
        let browseProfile = defaults.string(forKey: "browseRestrictionProfile") ?? "standard"
        let executionMode = defaults.string(forKey: "executionMode") ?? "direct"
        let deepThink = defaults.bool(forKey: "deepThinkEnabled")

        return SiriExecutionPreferences(
            model: selectedModel.isEmpty ? "gemini-2.5-flash" : selectedModel,
            executionMode: executionMode,
            verbosity: verbosity,
            browseProfile: browseProfile,
            deepThink: deepThink
        )
    }

    private func buildHistory(from storedHistory: [[String: String]]) -> [ChatMessage] {
        storedHistory.suffix(20).compactMap { entry in
            guard let roleValue = entry["role"],
                  let content = entry["content"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty,
                  let role = ChatRole(rawValue: roleValue)
            else {
                return nil
            }

            return ChatMessage(role: role, content: content)
        }
    }

    private func buildSystemInstruction(preferences: SiriExecutionPreferences) -> String {
        """
        You are AI Agent running on iPhone through Siri.

        Core behavior:
        - Treat the spoken prompt as the exact working task. Do not narrate it as “the user said”.
        - Use available tools when the task requires real file search, document reading, web browsing, note management, folder access, or on-device actions.
        - Prefer actually doing the work over describing how the user could do it manually.
        - Keep the response concise enough for Siri, but still complete and useful.

        Device guidance:
        - Response verbosity preference: \(preferences.verbosity).
        - Execution mode: \(preferences.executionMode).
        - Browse restriction profile: \(preferences.browseProfile).
        - Deep think enabled: \(preferences.deepThink ? "true" : "false").
        - On iOS, if file search is blocked by sandbox access, call grant_folder_access instead of asking the user to figure it out manually.
        - When you find a likely resume, CV, or document match, explain the result directly and clearly.
        """
    }

    private func normalizeVoiceQuery(_ rawQuery: String) -> String {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let lowercased = trimmed.lowercased()
        let removablePrefixes = [
            "ask ai agent to ",
            "ask ai agent ",
            "tell ai agent to ",
            "tell ai agent ",
            "search with ai agent for ",
            "search with ai agent ",
            "use ai agent to ",
            "use ai agent ",
            "launch ai agent and ",
            "open ai agent and ",
        ]

        for prefix in removablePrefixes where lowercased.hasPrefix(prefix) {
            let index = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
            return String(trimmed[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return trimmed
    }

    /// Converts raw tool result JSON into a short human-readable summary.
    /// Prevents JSON like `{"candidates_scanned": 8, ...}` from appearing in the UI.
    private func humanReadableToolSummary(tool: String, content: String) -> String {
        // Try to extract useful info from JSON tool results
        if let data = content.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {

            // search_files result
            if tool == "search_files" {
                let count = json["candidates_scanned"] as? Int
                    ?? (json["results"] as? [[String: Any]])?.count
                    ?? 0
                let status = json["status"] as? String ?? ""
                if status == "success" && count > 0 {
                    return "Found \(count) file\(count == 1 ? "" : "s"). Analyzing results\u{2026}"
                } else if status == "action_needed" {
                    return "Folder access needed to search your files."
                }
                return "File search completed. Processing results\u{2026}"
            }

            // read_document result
            if tool == "read_document" {
                let docContent = json["content"] as? String ?? ""
                if !docContent.isEmpty {
                    let preview = String(docContent.prefix(200))
                    return "Read document: \(preview)\u{2026}"
                }
                return "Document read. Processing content\u{2026}"
            }

            // browse_web result
            if tool == "browse_web" {
                let title = json["title"] as? String ?? ""
                if !title.isEmpty {
                    return "Browsed: \(title)"
                }
                return "Web content fetched. Processing\u{2026}"
            }

            // Generic success/failure
            let status = json["status"] as? String ?? ""
            if status == "success" {
                return "\(siriToolDisplayName(tool)) completed. Processing\u{2026}"
            }
        }

        // Fallback: don't show raw content, just a status
        return "\(siriToolDisplayName(tool)) completed. Generating response\u{2026}"
    }

    private func humanReadableStatus(_ status: String?, fallback: String) -> String {
        guard let status, !status.isEmpty else { return fallback }
        switch status.lowercased() {
        case "executing":
            return fallback
        case "pending_approval":
            return "Waiting for approval"
        default:
            return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func captureDocumentPreview(from content: String) {
        let existingDocumentPath = AppGroupStorage.shared.siriDocumentPath ?? ""
        guard existingDocumentPath.isEmpty else { return }

        let nsContent = content as NSString
        let pathRange = nsContent.range(of: #"(/[^"',\s]+)"#, options: .regularExpression)
        if pathRange.location != NSNotFound,
           let swiftRange = Range(pathRange, in: content) {
            let path = String(content[swiftRange])
            AppGroupStorage.shared.siriDocumentPath = path
            AppGroupStorage.shared.siriDocumentTitle = URL(fileURLWithPath: path).lastPathComponent
        }
    }

    private var launchSuggestions: [String] {
        [
            "Search my resume",
            "Search my files",
            "Browse the web",
        ]
    }

    private func suggestedFollowUps(for query: String, response: String) -> [String] {
        let normalizedQuery = query.lowercased()
        let normalizedResponse = response.lowercased()

        if normalizedQuery.contains("resume") || normalizedQuery.contains("cv") {
            return [
                "Summarize my resume",
                "Find missing keywords in my resume",
                "Suggest resume improvements",
            ]
        }

        if normalizedQuery.contains("file")
            || normalizedQuery.contains("document")
            || normalizedQuery.contains("folder")
            || normalizedResponse.contains("file") {
            return [
                "Show the best match",
                "Summarize the result",
                "Search for another file",
            ]
        }

        if normalizedQuery.contains("web")
            || normalizedQuery.contains("browse")
            || normalizedResponse.contains("http") {
            return [
                "Give me the short version",
                "Show more detail",
                "Search from another angle",
            ]
        }

        return [
            "Summarize that",
            "Give me more detail",
            "Help me take the next step",
        ]
    }
}

#endif
