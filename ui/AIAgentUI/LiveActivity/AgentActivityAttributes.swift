//
//  AgentActivityAttributes.swift
//  AIAgentUI
//
//  Defines the data model for the AI Agent Live Activity.
//  Used by both the main app (to start/update activities)
//  and the widget extension (to render Dynamic Island + Lock Screen).
//

#if os(iOS)

import ActivityKit
import Foundation

/// Defines the data model for the AI Agent Live Activity.
///
/// The Live Activity shows agent execution status in:
/// - Lock Screen (banner view)
/// - Dynamic Island compact (pill)
/// - Dynamic Island expanded (long-press)
/// - Dynamic Island minimal (when another island is active)
struct AgentActivityAttributes: ActivityAttributes {
    /// Dynamic state -- updated throughout execution.
    struct ContentState: Codable, Hashable {
        var status: AgentLiveStatus
        var currentToolName: String
        var progressText: String
        var resultPreview: String
        var completedSteps: Int
        var totalSteps: Int
        var elapsedSeconds: Int
    }

    /// Static context -- set once when the activity starts.
    let query: String
    let sessionId: String
    let startedAt: Date
}

/// Represents the current phase of agent execution within a Live Activity.
enum AgentLiveStatus: String, Codable, Hashable {
    case thinking
    case callingTool
    case streaming
    case complete
    case error
    case cancelled

    /// SF Symbol name for the status.
    var iconName: String {
        switch self {
        case .thinking:   return "brain.head.profile"
        case .callingTool: return "gearshape.2"
        case .streaming:  return "text.bubble"
        case .complete:   return "checkmark.circle"
        case .error:      return "exclamationmark.triangle"
        case .cancelled:  return "xmark.circle"
        }
    }

    /// Short human-readable label for compact UI.
    var displayText: String {
        switch self {
        case .thinking:   return "Thinking"
        case .callingTool: return "Working"
        case .streaming:  return "Responding"
        case .complete:   return "Done"
        case .error:      return "Error"
        case .cancelled:  return "Cancelled"
        }
    }

    /// Whether the status represents an in-progress phase
    /// that should show pulsing/animating indicators.
    var isAnimating: Bool {
        switch self {
        case .thinking, .callingTool, .streaming:
            return true
        case .complete, .error, .cancelled:
            return false
        }
    }

    /// Tint color name for the status (maps to BlueTheme semantic colors).
    var tintColorName: String {
        switch self {
        case .thinking:   return "blue"
        case .callingTool: return "blue"
        case .streaming:  return "blue"
        case .complete:   return "green"
        case .error:      return "red"
        case .cancelled:  return "gray"
        }
    }
}

#endif
