//
//  RunChatNotifier.swift
//  AIAgentUI
//
//  Session 6 · In the workspace window an agent run is a chat. When a run that isn't on
//  screen finishes, fails or needs the owner, it posts a notification: the owner's own task
//  title and the state only, never answer text. Background runs are Session 2's
//  (`InboxNotifier`); a run the owner stopped notifies nothing. A click reveals the run.
//

import Foundation
#if os(macOS)
import AppKit
import UserNotifications
#endif

@MainActor
final class RunChatNotifier {
    typealias Post = ChatNotifier.Post
    typealias Removal = ChatNotifier.Removal

    nonisolated static let category = "com.aiagent.run"
    static let titleLimit = 80

    enum Kind: Equatable { case finished, needsYou, failed }

    private let isOnScreen: @MainActor (RunID) -> Bool
    private let isAuthorized: @MainActor () async -> Bool
    private let post: Post
    private let scheduleRemoval: Removal

    init(isOnScreen: @escaping @MainActor (RunID) -> Bool,
         isAuthorized: @escaping @MainActor () async -> Bool,
         post: @escaping Post, scheduleRemoval: @escaping Removal) {
        self.isOnScreen = isOnScreen
        self.isAuthorized = isAuthorized
        self.post = post
        self.scheduleRemoval = scheduleRemoval
    }

    nonisolated static func identifier(_ id: RunID) -> String { "\(category).\(id)" }

    /// What a state change is worth, if anything.
    static func kind(from old: RunState?, to new: RunState) -> Kind? {
        guard let old, old != new, !old.isTerminal else { return nil }
        switch new {
        case .needsYou: return .needsYou
        case .done: return .finished
        case .failed: return .failed
        case .queued, .working, .paused, .stopped: return nil
        }
    }

    static func copy(_ kind: Kind, task: String) -> (title: String, body: String) {
        let line = task.split(whereSeparator: \.isNewline).first.map(String.init) ?? task
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let short = trimmed.count > titleLimit ? String(trimmed.prefix(titleLimit - 1)) + "…" : trimmed
        let name = ApprovalDisplayText.visible(short.isEmpty ? "An agent" : "“\(short)”")
        switch kind {
        case .finished: return ("\(name) finished", "Open it to see the answer.")
        case .needsYou: return ("\(name) needs you", "It's waiting for your answer.")
        case .failed: return ("\(name) didn't finish", "Open it to see what happened.")
        }
    }

    /// A run's state moved from `old` to `snapshot.state`.
    func observe(_ id: RunID, from old: RunState?, to snapshot: RunSnapshot) {
        guard !snapshot.background, let kind = Self.kind(from: old, to: snapshot.state),
              !isOnScreen(id) else { return }
        let copy = Self.copy(kind, task: snapshot.spec.task)
        Task { @MainActor in
            guard await isAuthorized() else { return }
            post(Self.identifier(id), copy.title, copy.body)
            if kind == .finished { scheduleRemoval(Self.identifier(id), ChatNotifier.finishedLinger) }
        }
    }
}

#if os(macOS)
extension RunChatNotifier {
    static let shared = RunChatNotifier(
        isOnScreen: { id in
            let controller = AgentWindowController.shared
            return NSApp.isActive && controller.isWindowKey
                && controller.workspace.navigation.selectedRunID == id
        },
        isAuthorized: ReceiptNotifier.liveIsAuthorized,
        post: { identifier, title, body in
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { _ in }
        },
        scheduleRemoval: InboxNotifier.liveRemoval)
}
#endif
