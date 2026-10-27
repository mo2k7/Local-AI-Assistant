//
//  ParallelChats.swift
//  AIAgentUI
//
//  Session 6 · Several chats at once. A chat keeps answering when the owner switches away;
//  this store knows what each chat is doing, for its live dot in the sidebar and for the
//  notification when a chat off screen finishes or needs the owner. Each sidebar row observes
//  only its own entry, so one chat's update redraws one row. Approvals never show here: a
//  chat's card appears only in that chat, when the owner opens it.
//

import Foundation
import Observation

/// What a chat is doing.
enum ChatActivity: Equatable, Sendable {
    /// Nothing running and nothing unseen.
    case idle
    /// Answering (on screen or off).
    case working
    /// Waiting on the owner: an approval card or a plan to review, shown when the chat opens.
    case needsYou
    /// Finished off screen; the owner hasn't opened it since.
    case finished
    /// Failed off screen; the owner hasn't opened it since.
    case failed

    /// The sidebar dot's accessibility text.
    var label: String? {
        switch self {
        case .idle: return nil
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .finished: return "New answer"
        case .failed: return "Failed"
        }
    }
}

/// A change worth a system notification.
struct ChatNotice: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case finished, needsYou, failed }
    let sessionId: String
    let kind: Kind
}

/// One chat's activity; its sidebar row observes only this.
@MainActor @Observable
final class ChatActivityEntry {
    let sessionId: String
    fileprivate(set) var activity: ChatActivity = .idle

    init(sessionId: String) { self.sessionId = sessionId }
}

@MainActor @Observable
final class ParallelChats {
    static let shared = ParallelChats()

    @ObservationIgnored private var entries: [String: ChatActivityEntry] = [:]
    /// Chats answering right now, on screen or off.
    private(set) var workingCount = 0
    /// Chats waiting on the owner.
    private(set) var needsYouCount = 0
    /// Posts a notification (the live notifier, or a test's recorder).
    @ObservationIgnored var notify: (@MainActor (ChatNotice) -> Void)?
    /// Stops a chat's answer from a sidebar, on screen or not (the app sets it).
    @ObservationIgnored var stop: (@MainActor (String) async -> Void)?

    func entry(_ sessionId: String) -> ChatActivityEntry {
        if let entry = entries[sessionId] { return entry }
        let entry = ChatActivityEntry(sessionId: sessionId)
        entries[sessionId] = entry
        return entry
    }

    func activity(_ sessionId: String) -> ChatActivity { entries[sessionId]?.activity ?? .idle }

    /// The owner sent a prompt in this chat.
    func began(_ sessionId: String) { set(sessionId, .working) }

    /// The chat on screen ended its prompt (the owner saw it end).
    func foregroundEnded(_ sessionId: String) { set(sessionId, .idle) }

    /// The owner opened this chat: an unseen ending has been seen; a running chat keeps its dot.
    func opened(_ sessionId: String) {
        switch activity(sessionId) {
        case .finished, .failed: set(sessionId, .idle)
        case .needsYou: set(sessionId, .working)  // its card is on screen now
        case .idle, .working: break
        }
    }

    /// The chat is gone (deleted).
    func forget(_ sessionId: String) {
        set(sessionId, .idle)
        entries.removeValue(forKey: sessionId)
    }

    /// An event of a chat off screen.
    func receive(_ sessionId: String?, _ event: BackgroundPromptEvent) {
        guard let sessionId, !sessionId.isEmpty else { return }
        switch event {
        case .status(let status, _):
            switch status {
            case .planReady, .awaitingApproval: needsYou(sessionId)
            case .complete, .idle, .error, .connecting: break
            default: if activity(sessionId) != .needsYou { set(sessionId, .working) }
            }
        case .text:
            set(sessionId, .working)
        case .toolCall(let call):
            if ApprovalRouting.route(for: call) != .none {
                needsYou(sessionId)
            } else if activity(sessionId) == .needsYou, call.status != .pending {
                set(sessionId, .working)  // the card was answered or expired; it moved on
            }
        case .usage:
            break
        case .finished(let terminal):
            switch terminal {
            case .completed:
                set(sessionId, .finished)
                notify?(ChatNotice(sessionId: sessionId, kind: .finished))
            case .failed:
                set(sessionId, .failed)
                notify?(ChatNotice(sessionId: sessionId, kind: .failed))
            case .cancelled:
                set(sessionId, .idle)
            }
        }
    }

    private func needsYou(_ sessionId: String) {
        guard activity(sessionId) != .needsYou else { return }
        set(sessionId, .needsYou)
        notify?(ChatNotice(sessionId: sessionId, kind: .needsYou))
    }

    private func set(_ sessionId: String, _ activity: ChatActivity) {
        let entry = entry(sessionId)
        let old = entry.activity
        guard old != activity else { return }
        entry.activity = activity
        let wasWorking = old == .working || old == .needsYou
        let isWorking = activity == .working || activity == .needsYou
        if wasWorking != isWorking { workingCount += isWorking ? 1 : -1 }
        if (old == .needsYou) != (activity == .needsYou) { needsYouCount += activity == .needsYou ? 1 : -1 }
    }
}
