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

    /// Where a pause note for a prompt goes (Session 6, parallel chats): the chat on screen's
    /// live run, the run of a chat answering off screen (its own timeline), or nowhere.
    enum NotePlace: Equatable {
        case live
        case row(UUID)
        case nowhere
    }

    /// Prompts that are pausing or paused, one state each (parallel chats), oldest first.
    private struct Entry: Equatable {
        var phase: ChatPausePhase
        var pausedAfter: Int?
    }
    private var entries: [String: Entry] = [:]
    @ObservationIgnored private var order: [String] = []
    /// More than the backend's prompts in flight (17); only prompts that ended are evicted.
    static let capacity = 64

    /// Where a prompt's pause note goes (the app sets it; alone, every note is the live run's).
    @ObservationIgnored var place: @MainActor (String) -> NotePlace = { _ in .live }
    /// Whether a prompt is still in flight (the app sets it from its client).
    @ObservationIgnored var isInFlight: @MainActor (String) -> Bool = { _ in true }

    init() {}

    /// The pause phase of `requestID` (nil: it runs, or it's another prompt).
    func phase(for requestID: String?) -> ChatPausePhase? {
        guard let requestID else { return nil }
        return entries[requestID]?.phase
    }

    func label(for requestID: String?) -> String? {
        guard let requestID, let entry = entries[requestID] else { return nil }
        switch entry.phase {
        case .requested: return Copy.pausing
        case .paused: return Self.pausedLabel(entry.pausedAfter)
        }
    }

    func pause(requestID: String, client: PromptPausing) async throws {
        let state = try await client.pausePrompt(requestId: requestID)
        apply(state: state, step: entries[requestID]?.pausedAfter, requestID: requestID, recorder: nil)
    }

    func resume(requestID: String, client: PromptPausing) async throws {
        let state = try await client.continuePrompt(requestId: requestID)
        apply(state: state, step: entries[requestID]?.pausedAfter, requestID: requestID, recorder: nil)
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

    /// That prompt ended (done, stopped, failed or its connection lost): it isn't paused any
    /// more. Only a real end clears it; switching chats never does.
    func promptEnded(_ requestID: String) {
        entries.removeValue(forKey: requestID)
        order.removeAll { $0 == requestID }
    }

    private func apply(state: String, step: Int?, requestID: String, recorder: TimelineRunRecorder?) {
        let was = phase(for: requestID)
        switch state {
        case "requested":
            if was != .paused { set(requestID, Entry(phase: .requested, pausedAfter: entries[requestID]?.pausedAfter)) }
        case "paused":
            set(requestID, Entry(phase: .paused, pausedAfter: step))
            if was != .paused {
                note(TimelinePauseNote(text: Self.pausedLabel(step), at: Date(), paused: true), requestID, recorder)
            }
        case "running":
            if was == .paused { note(TimelinePauseNote(text: Copy.continued, at: Date(), paused: false), requestID, recorder) }
            promptEnded(requestID)
        default:
            break
        }
    }

    private func set(_ requestID: String, _ entry: Entry) {
        guard isInFlight(requestID) else { return }  // a late event of a prompt that ended
        if entries.updateValue(entry, forKey: requestID) == nil { order.append(requestID) }
        guard order.count > Self.capacity else { return }
        for ended in order.filter({ !isInFlight($0) }).prefix(order.count - Self.capacity) {
            promptEnded(ended)
        }
    }

    /// Into that prompt's own chat: never onto the chat on screen when it's another's.
    private func note(_ note: TimelinePauseNote, _ requestID: String, _ recorder: TimelineRunRecorder?) {
        guard let recorder else { return }
        switch place(requestID) {
        case .live: recorder.notePause(note)
        case .row(let row): recorder.notePause(note, rowID: row)
        case .nowhere: break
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
