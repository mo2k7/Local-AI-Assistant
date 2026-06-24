//
//  AgentLiveActivityManager.swift
//  AIAgentUI
//
//  Manages the lifecycle of the AI Agent Live Activity.
//  Handles creation, throttled updates, and teardown.
//

#if os(iOS)

@preconcurrency import ActivityKit
import Foundation
import os.log

/// Manages the lifecycle of the AI Agent Live Activity.
///
/// Usage:
/// 1. Call ``startActivity(query:sessionId:)`` when the user submits a prompt.
/// 2. Call ``updateToolCall(name:step:total:)`` on each tool execution.
/// 3. Call ``updateStreaming(preview:)`` as response text arrives.
/// 4. Call ``complete(summary:)`` or ``fail(error:)`` when done.
///
/// The manager handles:
/// - Checking ``ActivityAuthorizationInfo`` for permission
/// - Creating / updating / ending activities
/// - Rate-limiting updates (max ~2 per second to avoid iOS throttling)
/// - Cleanup of stale activities on app launch
@MainActor
final class AgentLiveActivityManager {

    // MARK: - Singleton

    static let shared = AgentLiveActivityManager()

    private init() {
        endAllActivities()
    }

    // MARK: - Properties

    private var currentActivity: Activity<AgentActivityAttributes>?
    private var lastUpdateTime: Date = .distantPast
    private let minUpdateInterval: TimeInterval = 0.5
    private var pendingState: AgentActivityAttributes.ContentState?
    private var startDate: Date = .now
    private var stepCounter: Int = 0

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.aiagent",
        category: "LiveActivity"
    )

    /// Whether a Live Activity is currently running.
    var isActive: Bool { currentActivity != nil }

    // MARK: - Public API

    /// Start a new Live Activity for the given user query.
    ///
    /// If Live Activities are disabled by the user or the device does not
    /// support them, this method silently returns without error.
    func startActivity(query: String, sessionId: String) async {
        // End any prior activity first.
        await endCurrentActivity(status: .cancelled, preview: "")

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            logger.info("Live Activities are disabled by the user.")
            return
        }

        let attributes = AgentActivityAttributes(
            query: query,
            sessionId: sessionId,
            startedAt: .now
        )

        let initialState = AgentActivityAttributes.ContentState(
            status: .thinking,
            currentToolName: "",
            progressText: "Starting...",
            resultPreview: "",
            completedSteps: 0,
            totalSteps: 0,
            elapsedSeconds: 0
        )

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: .init(state: initialState, staleDate: nil),
                pushType: nil
            )
            currentActivity = activity
            startDate = .now
            stepCounter = 0
            lastUpdateTime = .now
            logger.info("Live Activity started: \(activity.id)")
        } catch {
            logger.error("Failed to start Live Activity: \(error.localizedDescription)")
        }
    }

    /// Update the activity to show a "thinking" state.
    func updateThinking() async {
        let elapsed = Int(Date.now.timeIntervalSince(startDate))
        let state = AgentActivityAttributes.ContentState(
            status: .thinking,
            currentToolName: "",
            progressText: "Thinking...",
            resultPreview: "",
            completedSteps: stepCounter,
            totalSteps: 0,
            elapsedSeconds: elapsed
        )
        await throttledUpdate(state)
    }

    /// Update the activity to show a tool call in progress.
    ///
    /// - Parameters:
    ///   - name: The tool being executed (e.g. "browse_web", "search_files").
    ///   - step: Current step number (1-based).
    ///   - total: Total expected steps, or 0 if unknown.
    func updateToolCall(name: String, step: Int, total: Int) async {
        stepCounter = step
        let elapsed = Int(Date.now.timeIntervalSince(startDate))

        let displayName = humanReadableToolName(name)
        let progressText: String
        if total > 0 {
            progressText = "\(displayName) (\(step)/\(total))"
        } else {
            progressText = displayName
        }

        let state = AgentActivityAttributes.ContentState(
            status: .callingTool,
            currentToolName: name,
            progressText: progressText,
            resultPreview: "",
            completedSteps: step,
            totalSteps: total,
            elapsedSeconds: elapsed
        )
        await throttledUpdate(state)
    }

    /// Update the activity to show streaming response text.
    ///
    /// - Parameter preview: The latest portion of the response text
    ///   (will be truncated to fit the Live Activity content size limit).
    func updateStreaming(preview: String) async {
        let elapsed = Int(Date.now.timeIntervalSince(startDate))
        let truncatedPreview = String(preview.suffix(200))

        let state = AgentActivityAttributes.ContentState(
            status: .streaming,
            currentToolName: "",
            progressText: "Responding...",
            resultPreview: truncatedPreview,
            completedSteps: stepCounter,
            totalSteps: 0,
            elapsedSeconds: elapsed
        )
        await throttledUpdate(state)
    }

    /// Mark the activity as complete with a summary.
    ///
    /// The activity remains visible for 5 minutes, then iOS auto-dismisses it.
    func complete(summary: String) async {
        let elapsed = Int(Date.now.timeIntervalSince(startDate))
        let truncatedSummary = String(summary.prefix(200))

        let finalState = AgentActivityAttributes.ContentState(
            status: .complete,
            currentToolName: "",
            progressText: "Done",
            resultPreview: truncatedSummary,
            completedSteps: stepCounter,
            totalSteps: stepCounter,
            elapsedSeconds: elapsed
        )

        await endCurrentActivity(status: .complete, state: finalState)
    }

    /// Mark the activity as failed.
    func fail(error: String) async {
        let elapsed = Int(Date.now.timeIntervalSince(startDate))
        let truncatedError = String(error.prefix(150))

        let finalState = AgentActivityAttributes.ContentState(
            status: .error,
            currentToolName: "",
            progressText: "Error",
            resultPreview: truncatedError,
            completedSteps: stepCounter,
            totalSteps: 0,
            elapsedSeconds: elapsed
        )

        await endCurrentActivity(status: .error, state: finalState)
    }

    /// Cancel the current activity immediately.
    func cancel() async {
        let elapsed = Int(Date.now.timeIntervalSince(startDate))

        let finalState = AgentActivityAttributes.ContentState(
            status: .cancelled,
            currentToolName: "",
            progressText: "Cancelled",
            resultPreview: "",
            completedSteps: stepCounter,
            totalSteps: 0,
            elapsedSeconds: elapsed
        )

        await endCurrentActivity(status: .cancelled, state: finalState)
    }

    // MARK: - Private Helpers

    /// Apply a state update, throttled to ``minUpdateInterval``.
    private func throttledUpdate(_ state: AgentActivityAttributes.ContentState) async {
        guard let activity = currentActivity else { return }

        let now = Date.now
        let elapsed = now.timeIntervalSince(lastUpdateTime)

        if elapsed >= minUpdateInterval {
            lastUpdateTime = now
            pendingState = nil
            await activity.update(
                ActivityContent(state: state, staleDate: nil)
            )
        } else {
            let alreadyPending = pendingState != nil
            pendingState = state

            if !alreadyPending {
                let delay = minUpdateInterval - elapsed
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self,
                          let pending = self.pendingState,
                          let act = self.currentActivity else { return }
                    self.pendingState = nil
                    self.lastUpdateTime = .now
                    await act.update(
                        ActivityContent(state: pending, staleDate: nil)
                    )
                }
            }
        }
    }

    /// End the current activity with a final state and dismissal policy.
    private func endCurrentActivity(
        status: AgentLiveStatus,
        preview: String = "",
        state: AgentActivityAttributes.ContentState? = nil
    ) async {
        guard let activity = currentActivity else { return }

        let finalState = state ?? AgentActivityAttributes.ContentState(
            status: status,
            currentToolName: "",
            progressText: status.displayText,
            resultPreview: preview,
            completedSteps: stepCounter,
            totalSteps: 0,
            elapsedSeconds: Int(Date.now.timeIntervalSince(startDate))
        )

        let dismissalPolicy: ActivityUIDismissalPolicy
        switch status {
        case .complete:
            dismissalPolicy = .after(.now + 300)
        case .error:
            dismissalPolicy = .after(.now + 120)
        case .cancelled:
            dismissalPolicy = .immediate
        default:
            dismissalPolicy = .default
        }

        await activity.end(
            ActivityContent(state: finalState, staleDate: nil),
            dismissalPolicy: dismissalPolicy
        )

        currentActivity = nil
        pendingState = nil
        logger.info("Live Activity ended with status: \(status.rawValue)")
    }

    /// Clean up any stale activities from previous app sessions.
    ///
    /// Called on init to ensure we don't leave zombie activities
    /// on the Lock Screen from a previous crash or force-quit.
    private func endAllActivities() {
        Task { @MainActor in
            for activity in Activity<AgentActivityAttributes>.activities {
                let cleanupState = AgentActivityAttributes.ContentState(
                    status: .cancelled,
                    currentToolName: "",
                    progressText: "Session ended",
                    resultPreview: "",
                    completedSteps: 0,
                    totalSteps: 0,
                    elapsedSeconds: 0
                )
                await activity.end(
                    ActivityContent(state: cleanupState, staleDate: nil),
                    dismissalPolicy: .immediate
                )
                logger.info("Cleaned up stale activity: \(activity.id)")
            }
        }
    }

    /// Convert a raw tool name to a short human-readable label.
    private func humanReadableToolName(_ name: String) -> String {
        switch name {
        case "search_files":       return "Searching"
        case "open_item":          return "Opening"
        case "read_screen":        return "Reading screen"
        case "read_document":      return "Reading doc"
        case "browse_web":         return "Browsing"
        case "manage_notes":       return "Notes"
        case "generate_image":     return "Generating image"
        case "create_directory":   return "Creating folder"
        case "grant_folder_access": return "Folder access"
        default:                   return name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

#endif
