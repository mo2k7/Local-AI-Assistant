//
//  ChatNotifier.swift
//  AIAgentUI
//
//  Session 6 · A system notification when a chat off screen finishes or needs the owner.
//  Like the Inbox and receipt notifiers it never asks for permission, carries no actions
//  (nothing can be approved from a notification) and shows only the owner's own chat title,
//  never answer text. A finished chat's notification goes away after 8 s; the others stay.
//

import Foundation
#if os(macOS)
import UserNotifications
#endif

@MainActor
final class ChatNotifier {
    typealias Post = @MainActor (_ identifier: String, _ title: String, _ body: String) -> Void
    typealias Removal = @MainActor (_ identifier: String, _ after: Duration) -> Void

    nonisolated static let category = "com.aiagent.chat"
    static let finishedLinger: Duration = .seconds(8)

    private let isAuthorized: @MainActor () async -> Bool
    private let post: Post
    private let scheduleRemoval: Removal

    init(isAuthorized: @escaping @MainActor () async -> Bool, post: @escaping Post,
         scheduleRemoval: @escaping Removal) {
        self.isAuthorized = isAuthorized
        self.post = post
        self.scheduleRemoval = scheduleRemoval
    }

    static func identifier(_ notice: ChatNotice) -> String { "\(category).\(notice.sessionId)" }

    /// (title, body) for a notice about the chat titled `chatTitle`.
    static func copy(_ notice: ChatNotice, chatTitle: String) -> (title: String, body: String) {
        let trimmed = chatTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = ApprovalDisplayText.visible(trimmed.isEmpty ? "A chat" : "“\(trimmed)”")
        switch notice.kind {
        case .finished: return ("\(name) finished", "The answer is ready.")
        case .needsYou: return ("\(name) needs you", "It's waiting for your answer.")
        case .failed: return ("\(name) didn't finish", "Open the chat to see what happened.")
        }
    }

    func notify(_ notice: ChatNotice, chatTitle: String) async {
        guard await isAuthorized() else { return }
        let copy = Self.copy(notice, chatTitle: chatTitle)
        let identifier = Self.identifier(notice)
        post(identifier, copy.title, copy.body)
        if notice.kind == .finished { scheduleRemoval(identifier, Self.finishedLinger) }
    }
}

#if os(macOS)
extension ChatNotifier {
    static let shared = ChatNotifier(isAuthorized: ReceiptNotifier.liveIsAuthorized,
                                     post: livePost, scheduleRemoval: InboxNotifier.liveRemoval)

    static let livePost: Post = { identifier, title, body in
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        // No userInfo, no actions: the notification can't answer or change anything.
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { _ in }
    }
}
#endif
