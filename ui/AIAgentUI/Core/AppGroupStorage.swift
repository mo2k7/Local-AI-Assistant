//
//  AppGroupStorage.swift
//  AIAgentUI
//
//  Shared persistent storage accessible by the main app and all extensions
//  (widget, keyboard, share sheet) via the App Group container.
//
//  NOT wrapped in #if os(iOS) — must be importable from widget extensions.
//

import Foundation

/// Shared persistent storage accessible by main app + all extensions
/// via the App Group container.
final class AppGroupStorage: @unchecked Sendable {
    static let suiteName = "group.com.aiagent.shared"
    static let shared = AppGroupStorage()

    private let defaults: UserDefaults

    // MARK: - Keys

    private enum Key {
        static let apiKey = "gemini_api_key"
        static let recentQueries = "recent_queries"
        static let lastResponse = "last_response"
        static let lastQueryTime = "last_query_time"
        static let agentIsExecuting = "agent_is_executing"
        static let currentToolName = "current_tool_name"
        // Siri snippet state
        static let siriSnippetResponse = "siri_snippet_response"
        static let siriCurrentQuery = "siri_current_query"
        static let siriConversationHistory = "siri_conversation_history"
        static let siriActiveToolName = "siri_active_tool_name"
        static let siriActiveToolStatus = "siri_active_tool_status"
        static let siriDocumentPath = "siri_document_path"
        static let siriDocumentTitle = "siri_document_title"
        static let siriSuggestedFollowUps = "siri_suggested_followups"
        static let siriHasError = "siri_has_error"
        static let siriErrorMessage = "siri_error_message"
        static let siriPermissionKind = "siri_permission_kind"
        static let siriPermissionTitle = "siri_permission_title"
        static let siriPermissionMessage = "siri_permission_message"
        static let siriPermissionButtonTitle = "siri_permission_button_title"
        static let siriPermissionReason = "siri_permission_reason"
    }

    // MARK: - Init

    init() {
        self.defaults = UserDefaults(suiteName: Self.suiteName) ?? .standard
    }

    // MARK: - Properties

    /// The Gemini API key shared across main app and extensions.
    var apiKey: String? {
        get { defaults.string(forKey: Key.apiKey) }
        set { defaults.set(newValue, forKey: Key.apiKey) }
    }

    /// Most recent user queries, newest first. Capped at 20.
    var recentQueries: [String] {
        get { defaults.stringArray(forKey: Key.recentQueries) ?? [] }
        set { defaults.set(Array(newValue.prefix(20)), forKey: Key.recentQueries) }
    }

    /// Preview of the last model response (truncated for widget display).
    var lastResponse: String? {
        get { defaults.string(forKey: Key.lastResponse) }
        set { defaults.set(newValue, forKey: Key.lastResponse) }
    }

    /// Timestamp of the last query sent to the model.
    var lastQueryTime: Date? {
        get { defaults.object(forKey: Key.lastQueryTime) as? Date }
        set { defaults.set(newValue, forKey: Key.lastQueryTime) }
    }

    /// Whether the agent is currently executing a tool chain.
    var agentIsExecuting: Bool {
        get { defaults.bool(forKey: Key.agentIsExecuting) }
        set { defaults.set(newValue, forKey: Key.agentIsExecuting) }
    }

    /// Name of the tool currently being executed, if any.
    var currentToolName: String? {
        get { defaults.string(forKey: Key.currentToolName) }
        set { defaults.set(newValue, forKey: Key.currentToolName) }
    }

    // MARK: - Siri Snippet State

    /// The latest model response for the Siri snippet view.
    var siriSnippetResponse: String? {
        get { defaults.string(forKey: Key.siriSnippetResponse) }
        set { defaults.set(newValue, forKey: Key.siriSnippetResponse) }
    }

    /// The current spoken prompt handed off from Siri into the AI Agent.
    var siriCurrentQuery: String? {
        get { defaults.string(forKey: Key.siriCurrentQuery) }
        set { defaults.set(newValue, forKey: Key.siriCurrentQuery) }
    }

    /// Serialized conversation history for Siri snippet context (JSON array of role/content pairs).
    var siriConversationHistory: [[String: String]] {
        get {
            guard let data = defaults.data(forKey: Key.siriConversationHistory),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [[String: String]]
            else { return [] }
            return array
        }
        set {
            let capped = Array(newValue.suffix(20))
            if let data = try? JSONSerialization.data(withJSONObject: capped) {
                defaults.set(data, forKey: Key.siriConversationHistory)
            }
        }
    }

    /// Name and status of the currently executing tool in the Siri snippet.
    var siriActiveToolName: String? {
        get { defaults.string(forKey: Key.siriActiveToolName) }
        set { defaults.set(newValue, forKey: Key.siriActiveToolName) }
    }

    var siriActiveToolStatus: String? {
        get { defaults.string(forKey: Key.siriActiveToolStatus) }
        set { defaults.set(newValue, forKey: Key.siriActiveToolStatus) }
    }

    /// Document loaded for preview in the Siri snippet.
    var siriDocumentPath: String? {
        get { defaults.string(forKey: Key.siriDocumentPath) }
        set { defaults.set(newValue, forKey: Key.siriDocumentPath) }
    }

    var siriDocumentTitle: String? {
        get { defaults.string(forKey: Key.siriDocumentTitle) }
        set { defaults.set(newValue, forKey: Key.siriDocumentTitle) }
    }

    /// Suggested follow-up queries for the Siri snippet.
    var siriSuggestedFollowUps: [String] {
        get { defaults.stringArray(forKey: Key.siriSuggestedFollowUps) ?? [] }
        set { defaults.set(Array(newValue.prefix(3)), forKey: Key.siriSuggestedFollowUps) }
    }

    /// Error state for the Siri snippet.
    var siriHasError: Bool {
        get { defaults.bool(forKey: Key.siriHasError) }
        set { defaults.set(newValue, forKey: Key.siriHasError) }
    }

    var siriErrorMessage: String? {
        get { defaults.string(forKey: Key.siriErrorMessage) }
        set { defaults.set(newValue, forKey: Key.siriErrorMessage) }
    }

    /// Pending permission prompt state for the Siri snippet.
    var siriPermissionKind: String? {
        get { defaults.string(forKey: Key.siriPermissionKind) }
        set { defaults.set(newValue, forKey: Key.siriPermissionKind) }
    }

    var siriPermissionTitle: String? {
        get { defaults.string(forKey: Key.siriPermissionTitle) }
        set { defaults.set(newValue, forKey: Key.siriPermissionTitle) }
    }

    var siriPermissionMessage: String? {
        get { defaults.string(forKey: Key.siriPermissionMessage) }
        set { defaults.set(newValue, forKey: Key.siriPermissionMessage) }
    }

    var siriPermissionButtonTitle: String? {
        get { defaults.string(forKey: Key.siriPermissionButtonTitle) }
        set { defaults.set(newValue, forKey: Key.siriPermissionButtonTitle) }
    }

    var siriPermissionReason: String? {
        get { defaults.string(forKey: Key.siriPermissionReason) }
        set { defaults.set(newValue, forKey: Key.siriPermissionReason) }
    }

    /// Clears all Siri snippet state for a fresh session.
    func resetSiriSnippetState() {
        siriSnippetResponse = nil
        siriCurrentQuery = nil
        siriConversationHistory = []
        siriActiveToolName = nil
        siriActiveToolStatus = nil
        siriDocumentPath = nil
        siriDocumentTitle = nil
        siriSuggestedFollowUps = []
        siriHasError = false
        siriErrorMessage = nil
        siriPermissionKind = nil
        siriPermissionTitle = nil
        siriPermissionMessage = nil
        siriPermissionButtonTitle = nil
        siriPermissionReason = nil
    }

    // MARK: - Convenience

    /// Adds a query to the front of the recent queries list,
    /// removing any duplicate and capping at 20 entries.
    func addRecentQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var queries = recentQueries
        queries.removeAll { $0 == trimmed }
        queries.insert(trimmed, at: 0)
        recentQueries = Array(queries.prefix(20))
    }
}
