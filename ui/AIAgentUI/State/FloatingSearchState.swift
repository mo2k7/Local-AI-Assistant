//
//  FloatingSearchState.swift
//  AIAgentUI
//
//  State manager for the floating agent search overlay on iOS.
//  Manages bubble position, expansion, query execution, and streaming response.
//  Uses its own IOSGeminiService instance to avoid interfering with the main chat.
//

#if os(iOS)

import SwiftUI
import Combine

// MARK: - Notification

extension Notification.Name {
    /// Posted when a floating agent query completes (success or error).
    /// The `userInfo` dictionary contains "query" (String) and optionally "error" (String).
    static let agentQueryCompleted = Notification.Name("agentQueryCompleted")
}

// MARK: - Tool Call Model

/// Represents a single tool call within a floating search execution.
struct FloatingToolCall: Identifiable {
    let id = UUID()
    let name: String
    var status: ToolCallStatus
    var resultPreview: String?

    enum ToolCallStatus {
        case pending
        case executing
        case success
        case failed
    }

    /// SF Symbol name for the tool.
    var iconName: String {
        switch name {
        case "search_files":      return "magnifyingglass.circle.fill"
        case "open_item":         return "arrow.up.forward.app.fill"
        case "read_screen":       return "eye.fill"
        case "read_document":     return "doc.text.fill"
        case "browse_web":        return "globe"
        case "manage_notes":      return "note.text"
        case "generate_image":    return "photo.fill"
        case "create_directory":  return "folder.fill.badge.plus"
        case "grant_folder_access": return "folder.badge.gearshape"
        default:                  return "gearshape.fill"
        }
    }
}

// MARK: - State

/// State manager for the floating agent search.
/// Manages bubble position, expansion, query execution, and streaming response.
@MainActor
final class FloatingSearchState: ObservableObject {
    static let shared = FloatingSearchState()

    // MARK: - UI State

    @Published var isVisible: Bool = true
    @Published var isExpanded: Bool = false
    @Published var bubblePosition: CGPoint
    @Published var query: String = ""

    // MARK: - Execution State

    @Published var isExecuting: Bool = false
    @Published var statusText: String = ""
    @Published var streamedResponse: String = ""
    @Published var toolCalls: [FloatingToolCall] = []
    @Published var hasResult: Bool = false
    @Published var errorMessage: String?

    // MARK: - Recent Queries

    @Published var recentQueries: [String] = []

    // MARK: - Computed

    var canSubmit: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty && !isExecuting
    }

    // MARK: - Private

    private var geminiService: IOSGeminiService
    private var executionTask: Task<Void, Never>?

    private static let bubbleXKey = "floatingBubbleX"
    private static let bubbleYKey = "floatingBubbleY"
    private static let recentQueriesKey = "floatingRecentQueries"

    // MARK: - Init

    private init() {
        let storedKey = UserDefaults.standard.string(forKey: "gemini_api_key")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.geminiService = IOSGeminiService(apiKey: storedKey)
        self.bubblePosition = FloatingSearchState.loadBubblePosition()
        self.recentQueries = FloatingSearchState.loadRecentQueries()
    }

    // MARK: - Query Execution

    /// Sends the current query to Gemini and streams the response.
    /// Callers should use `submitCurrentQuery()` which stores the task for cancellation.
    func executeQuery() async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return }
        guard !isExecuting else { return }

        // Refresh API key in case user changed it since init.
        let currentKey = UserDefaults.standard.string(forKey: "gemini_api_key")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        geminiService.setAPIKey(currentKey)

        guard geminiService.isReady else {
            errorMessage = "Gemini API key is missing. Add it in Settings."
            return
        }

        // Reset state
        isExecuting = true
        statusText = "Thinking..."
        streamedResponse = ""
        toolCalls = []
        hasResult = false
        errorMessage = nil

        // Sync execution state to App Group for widget display
        AppGroupStorage.shared.agentIsExecuting = true
        AppGroupStorage.shared.lastQueryTime = Date()

        // Guarantee isExecuting is reset on all exit paths.
        defer {
            isExecuting = false
            AppGroupStorage.shared.agentIsExecuting = false
            if !streamedResponse.isEmpty {
                AppGroupStorage.shared.lastResponse = String(streamedResponse.prefix(500))
            }
        }

        // Track query
        addRecentQuery(trimmedQuery)

        // Build the model ID from AppState's selected model
        let modelId = AppState.shared.selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelId.isEmpty ? "gemini-2.5-flash" : modelId

        let config = PromptConfiguration(
            text: trimmedQuery,
            model: model,
            systemInstruction: "You are a helpful iOS assistant. Answer concisely and clearly. When you need to perform actions on the user's device, use the available tools.",
            tools: ToolRegistry.allIOSTools()
        )

        let stream = geminiService.sendPrompt(config)

        do {
            for try await event in stream {
                try Task.checkCancellation()
                switch event {
                case .text(let delta):
                    streamedResponse += delta
                    statusText = "Responding..."

                case .toolCall(let toolCallEvent):
                    statusText = "Using \(toolCallEvent.name)..."
                    let newCall = FloatingToolCall(
                        name: toolCallEvent.name,
                        status: .executing,
                        resultPreview: nil
                    )
                    toolCalls.append(newCall)

                case .toolResult(let name, let content):
                    // Find the matching tool call and update its status
                    if let index = toolCalls.lastIndex(where: { $0.name == name && $0.status == .executing }) {
                        toolCalls[index].status = .success
                        let preview = content.prefix(200)
                        toolCalls[index].resultPreview = String(preview)
                    }

                case .statusUpdate(let status, let detail):
                    statusText = detail ?? status

                case .complete(let content):
                    // If the stream delivered a final content string (e.g. non-streaming path)
                    // and we haven't accumulated anything via .text deltas, use it.
                    if let content = content, !content.isEmpty, streamedResponse.isEmpty {
                        streamedResponse = content
                    }
                    hasResult = true
                    statusText = ""
                    postCompletionNotification(query: trimmedQuery, error: nil)
                    return

                case .error(let message):
                    errorMessage = message
                    statusText = ""
                    // Mark any executing tool calls as failed
                    for i in toolCalls.indices where toolCalls[i].status == .executing {
                        toolCalls[i].status = .failed
                    }
                    postCompletionNotification(query: trimmedQuery, error: message)
                    return

                case .cancelled:
                    statusText = "Cancelled"
                    postCompletionNotification(query: trimmedQuery, error: "Cancelled")
                    return
                }
            }

            // Stream ended without explicit .complete (edge case)
            if !hasResult {
                hasResult = !streamedResponse.isEmpty
                statusText = ""
                postCompletionNotification(query: trimmedQuery, error: nil)
            }
        } catch is CancellationError {
            statusText = "Cancelled"
            for i in toolCalls.indices where toolCalls[i].status == .executing {
                toolCalls[i].status = .failed
            }
            postCompletionNotification(query: trimmedQuery, error: "Cancelled")
        } catch {
            errorMessage = error.localizedDescription
            statusText = ""
            for i in toolCalls.indices where toolCalls[i].status == .executing {
                toolCalls[i].status = .failed
            }
            postCompletionNotification(query: trimmedQuery, error: error.localizedDescription)
        }
    }

    /// Launch `executeQuery()` in a tracked Task so it can be cancelled.
    func submitCurrentQuery() {
        executionTask?.cancel()
        // Capture the task locally so the `executionTask = nil` at the end of the
        // body only clears the property when *this* task is still the active one.
        // For overlapping submits A→B, B cancels A and stores executionTask=B; a
        // cancelled task A finishing later must not clobber B's handle, which would
        // make cancelExecution() a silent no-op (H-9). Task is Equatable by identity.
        var thisTask: Task<Void, Never>!
        thisTask = Task {
            await executeQuery()
            if self.executionTask == thisTask {
                self.executionTask = nil
            }
        }
        executionTask = thisTask
    }

    /// Cancel the current execution.
    func cancelExecution() {
        executionTask?.cancel()
        executionTask = nil
        Task {
            await geminiService.cancelCurrentRequest()
        }
    }

    // MARK: - UI Actions

    /// Expand the bubble into the search bar.
    func expand() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
            isExpanded = true
        }
    }

    /// Collapse the search bar back to the bubble.
    func collapse() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
            isExpanded = false
        }
    }

    /// Clear all response state for a fresh query.
    func clearResult() {
        streamedResponse = ""
        toolCalls = []
        hasResult = false
        errorMessage = nil
        statusText = ""
        query = ""
    }

    // MARK: - Persistence

    /// Save the bubble position to UserDefaults.
    func saveBubblePosition() {
        UserDefaults.standard.set(Double(bubblePosition.x), forKey: Self.bubbleXKey)
        UserDefaults.standard.set(Double(bubblePosition.y), forKey: Self.bubbleYKey)
    }

    /// Load the bubble position from UserDefaults, defaulting to bottom-right.
    static func loadBubblePosition() -> CGPoint {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        let screenWidth = scene?.screen.bounds.width ?? 390
        let screenHeight = scene?.screen.bounds.height ?? 844

        let x = UserDefaults.standard.object(forKey: bubbleXKey) as? Double
            ?? Double(screenWidth - 52)
        let y = UserDefaults.standard.object(forKey: bubbleYKey) as? Double
            ?? Double(screenHeight - 200)

        let clampedX = min(max(x, 40), Double(screenWidth - 40))
        let clampedY = min(max(y, 100), Double(screenHeight - 200))
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Add a query to recents, deduplicate, and cap at 10.
    /// Also syncs to AppGroupStorage so widgets can display recent queries.
    func addRecentQuery(_ queryText: String) {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Remove duplicate if exists
        recentQueries.removeAll { $0.lowercased() == trimmed.lowercased() }
        // Insert at front
        recentQueries.insert(trimmed, at: 0)
        // Cap at 10
        if recentQueries.count > 10 {
            recentQueries = Array(recentQueries.prefix(10))
        }
        // Persist locally
        UserDefaults.standard.set(recentQueries, forKey: Self.recentQueriesKey)

        // Sync to App Group container so widgets can display recent queries
        AppGroupStorage.shared.addRecentQuery(trimmed)
    }

    /// Load recent queries from UserDefaults.
    private static func loadRecentQueries() -> [String] {
        UserDefaults.standard.stringArray(forKey: recentQueriesKey) ?? []
    }

    // MARK: - Notification

    private func postCompletionNotification(query: String, error: String?) {
        var userInfo: [String: Any] = ["query": query]
        if let error = error {
            userInfo["error"] = error
        }
        NotificationCenter.default.post(
            name: .agentQueryCompleted,
            object: nil,
            userInfo: userInfo
        )
    }
}

#endif
