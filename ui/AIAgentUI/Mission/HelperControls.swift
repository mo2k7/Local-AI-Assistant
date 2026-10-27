//
//  HelperControls.swift
//  AIAgentUI
//
//  Session 3 (docs/mission-protocol.md §10): the owner controls a chat's helpers from the chat.
//  Each helper card offers what its state allows: Steer (lands at its next step, Session 1's
//  `run.steer`), Pause / Continue (Session 1's one pause control), Stop (asks first; the backend's
//  `mission.helpers_stop`, audited). A helper that has taken many steps for a while says it looks
//  stuck. The lead chat's Stop asks to stop its live helpers too, so none keeps running unasked.
//

import Observation
import SwiftUI

enum HelperControl: Equatable, Sendable { case steer, pause, resume, stop }

/// The lead chat's Stop with helpers still going: asks "Also stop its N helpers?" with Stop All
/// as the default (stopped with the chat, audited), Stop Only the Chat, or Keep Going.
@MainActor
@Observable
final class ChatHelperStop {
    static let shared = ChatHelperStop(
        stopHelpers: { ids, withChat in DelegatedAgentLinks.stop?(ids, withChat) },
        // The live log records "Stopped by you" only when the chat really stops (not on Keep Going).
        cancelChat: {
            TimelineRunRecorder.shared.noteStopRequested()
            await AppState.shared.cancel()
        })

    private(set) var pending: [String]?
    @ObservationIgnored private let stopHelpers: @MainActor ([String], Bool) -> Void
    @ObservationIgnored private let cancelChat: @MainActor () async -> Void

    init(stopHelpers: @escaping @MainActor ([String], Bool) -> Void,
         cancelChat: @escaping @MainActor () async -> Void) {
        self.stopHelpers = stopHelpers
        self.cancelChat = cancelChat
    }

    var title: String { HelperControls.stopChatTitle(pending?.count ?? 0) }

    func request(helpers: [String]) async {
        guard !helpers.isEmpty else { await cancelChat(); return }
        pending = helpers
    }

    func stopAll() async {
        guard let helpers = pending else { return }
        pending = nil
        stopHelpers(helpers, true)
        await cancelChat()
    }

    func stopChatOnly() async {
        guard pending != nil else { return }
        pending = nil
        await cancelChat()
    }

    func keepGoing() { pending = nil }
}

extension View {
    /// Hosts the lead chat's "Also stop its N helpers?" question.
    func chatHelperStopDialog(_ gate: ChatHelperStop = .shared) -> some View {
        modifier(ChatHelperStopDialog(gate: gate))
    }
}

private struct ChatHelperStopDialog: ViewModifier {
    @Bindable var gate: ChatHelperStop

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text(verbatim: gate.title),
            isPresented: Binding(get: { gate.pending != nil }, set: { if !$0 { gate.keepGoing() } }),
            titleVisibility: .visible
        ) {
            Button("Stop All", role: .destructive) { Task { await gate.stopAll() } }
                .keyboardShortcut(.defaultAction)
            Button("Stop Only the Chat") { Task { await gate.stopChatOnly() } }
            Button("Keep Going", role: .cancel) { gate.keepGoing() }
        } message: {
            Text("Otherwise they keep working on their own, on the Run Board.")
        }
    }
}

enum HelperControls {
    /// A working helper looks stuck from this many steps on, once it has run this long.
    static let stuckSteps = 15
    static let stuckMs = 120_000

    static func available(_ state: RunState?) -> [HelperControl] {
        switch state {
        case .working?: return [.steer, .pause, .stop]
        case .paused?: return [.steer, .resume, .stop]
        case .needsYou?: return [.steer, .stop]
        case .queued?: return [.stop]
        default: return []
        }
    }

    static func looksStuck(_ snapshot: RunSnapshot, nowMs: Int) -> String? {
        let steps = snapshot.stepIndex + 1
        guard snapshot.state == .working, steps >= stuckSteps,
              nowMs - snapshot.startedMs >= stuckMs else { return nil }
        return "Looks stuck: \(steps) steps, no new results"
    }

    /// The helpers a chat reply started that may still be going: live on the board, or not on it
    /// yet (never assume one finished). In start order, each once.
    @MainActor
    static func liveHelpers(in calls: [ToolCall], store: RunStore) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for call in calls {
            guard let id = TimelineDelegation.childRunID(call), seen.insert(id).inserted else { continue }
            if let state = store.entry(id)?.snapshot.state, state.isTerminal { continue }
            ids.append(id)
            if ids.count == TimelineDelegation.maxChildren { break }
        }
        return ids
    }

    static func stopChatTitle(_ count: Int) -> String {
        count == 1 ? "Also stop its helper?" : "Also stop its \(count) helpers?"
    }
}
