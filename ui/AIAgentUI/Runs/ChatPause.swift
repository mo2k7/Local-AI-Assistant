//
//  ChatPause.swift
//  AIAgentUI
//
//  Pause after this step for the owner's chat prompt (`prompt.pause` / `prompt.continue`,
//  runs protocol §2.13): the prompt finishes the step it is on and waits at the next step
//  boundary until the owner continues or stops it. Its state comes from request-scoped
//  `steer.pause` events (§3.5); the timeline keeps a note in the run when it pauses and goes on.
//

import Foundation
import Observation

enum ChatPausePhase: Equatable, Sendable {
    /// It pauses at the next step boundary.
    case requested
    /// It waits.
    case paused
}

/// `prompt.pause` / `prompt.continue` (IPCClient conforms).
@MainActor
protocol PromptPausing: AnyObject {
    /// Returns the state: "requested", "paused" or "running".
    func pausePrompt(requestId: String) async throws -> String
    func continuePrompt(requestId: String) async throws -> String
}

@MainActor
@Observable
final class ChatPause {
    static let shared = ChatPause()

    enum Copy {
        static let pausing = "Pauses after this step"
        static let beforeFirstStep = "Paused before the first step"
        static let continued = "Continued"
        static func paused(after step: Int) -> String { "Paused after step \(step)" }
    }

    private(set) var requestID: String?
    private(set) var phase: ChatPausePhase?
    private(set) var pausedAfter: Int?

    init() {}

    /// The pause phase of `requestID` (nil: it runs, or it's another prompt).
    func phase(for requestID: String?) -> ChatPausePhase? {
        guard let requestID, requestID == self.requestID else { return nil }
        return phase
    }

    func label(for requestID: String?) -> String? {
        switch phase(for: requestID) {
        case .requested?: return Copy.pausing
        case .paused?: return Self.pausedLabel(pausedAfter)
        case nil: return nil
        }
    }

    func pause(requestID: String, client: PromptPausing) async throws {
        let state = try await client.pausePrompt(requestId: requestID)
        apply(state: state, step: pausedAfter, requestID: requestID, recorder: nil)
    }

    func resume(requestID: String, client: PromptPausing) async throws {
        let state = try await client.continuePrompt(requestId: requestID)
        apply(state: state, step: pausedAfter, requestID: requestID, recorder: nil)
    }

    /// ⌘⌥P: a running prompt pauses after this step; one that waits, or is about to, goes on.
    func toggle(requestID: String, client: PromptPausing) async throws {
        if phase(for: requestID) == nil {
            try await pause(requestID: requestID, client: client)
        } else {
            try await resume(requestID: requestID, client: client)
        }
    }

    /// Routes a `steer.pause` event. False for any other event.
    @discardableResult
    func receive(_ event: IPCSystemEvent, recorder: TimelineRunRecorder) -> Bool {
        guard event.domain == "steer", event.action == "pause" else { return false }
        guard let requestID = event.requestID, let state = event.payload["state"] as? String else { return true }
        let step = (event.payload["step"] as? NSNumber)?.intValue
        apply(state: state, step: step, requestID: requestID, recorder: recorder)
        return true
    }

    /// The prompt ended (done, stopped or failed): nothing is paused any more.
    func promptEnded(_ requestID: String?) {
        guard requestID == nil || requestID == self.requestID else { return }
        self.requestID = nil
        phase = nil
        pausedAfter = nil
    }

    private func apply(state: String, step: Int?, requestID: String, recorder: TimelineRunRecorder?) {
        let was = phase(for: requestID)
        switch state {
        case "requested":
            self.requestID = requestID
            if was != .paused { phase = .requested }
        case "paused":
            self.requestID = requestID
            phase = .paused
            pausedAfter = step
            if was != .paused {
                recorder?.notePause(TimelinePauseNote(text: Self.pausedLabel(step), at: Date(), paused: true))
            }
        case "running":
            if was == .paused { recorder?.notePause(TimelinePauseNote(text: Copy.continued, at: Date(), paused: false)) }
            if requestID == self.requestID { promptEnded(requestID) }
        default:
            break
        }
    }

    private static func pausedLabel(_ step: Int?) -> String {
        guard let step, step > 0 else { return Copy.beforeFirstStep }
        return Copy.paused(after: step)
    }
}

#if os(macOS)
extension IPCClient: PromptPausing {
    func pausePrompt(requestId: String) async throws -> String {
        try await pauseRPC("prompt.pause", requestId: requestId)
    }

    func continuePrompt(requestId: String) async throws -> String {
        try await pauseRPC("prompt.continue", requestId: requestId)
    }

    private func pauseRPC(_ method: String, requestId: String) async throws -> String {
        let content = try await sendRunRPC(method: method, params: ["request_id": AnyCodable(requestId)])
        struct Reply: Decodable { let state: String }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw RunsClientError.malformedReply(method: method)
        }
        return reply.state
    }
}
#endif
