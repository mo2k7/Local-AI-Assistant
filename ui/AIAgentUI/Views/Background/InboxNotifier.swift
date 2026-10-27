//
//  InboxNotifier.swift
//  AIAgentUI
//
//  Session 2 · System notifications for background tasks: "<task> needs you" for a question
//  or approval, "<task> · <outcome>" for a result. Like the receipt notifier it never asks for
//  permission, carries no actions (nothing can be approved or undone from a notification),
//  and uses only the owner's own task title plus the card title, the receipt sentence or the
//  error. A succeeded result's notification is removed after 8 s; problems stay.
//

import Foundation
#if os(macOS)
import UserNotifications
#endif

@MainActor
final class InboxNotifier {
    typealias Post = @MainActor (_ identifier: String, _ title: String, _ body: String) -> Void
    typealias Removal = @MainActor (_ identifier: String, _ after: Duration) -> Void

    static let category = "com.aiagent.inbox"
    static let successLinger: Duration = .seconds(8)

    private let shouldPost: @MainActor () -> Bool
    private let isAuthorized: @MainActor () async -> Bool
    private let post: Post
    private let scheduleRemoval: Removal
    private var seen: [String] = []
    private static let remembered = 256
    /// Background tasks run only while the app runs: anything older than this launch is
    /// history, never a fresh notification (the first reload holds every old result).
    private let launchedAtMs: Int

    init(shouldPost: @escaping @MainActor () -> Bool,
         isAuthorized: @escaping @MainActor () async -> Bool,
         post: @escaping Post, scheduleRemoval: @escaping Removal,
         launchedAtMs: Int = Int(Date().timeIntervalSince1970 * 1000)) {
        self.shouldPost = shouldPost
        self.isAuthorized = isAuthorized
        self.post = post
        self.scheduleRemoval = scheduleRemoval
        self.launchedAtMs = launchedAtMs
    }

    static func identifier(_ item: InboxItemWire) -> String { "\(category).\(item.id)" }

    static func outcomeLabel(_ outcome: String?) -> String {
        switch outcome {
        case "done": return "Done"
        case "failed": return "Failed"
        default: return "Stopped"
        }
    }

    /// (title, body) for an item; nil when it isn't worth a notification.
    static func copy(_ item: InboxItemWire) -> (title: String, body: String)? {
        switch item.kind {
        case "question":
            return ("\(item.title) needs you", item.question?.text ?? "It has a question.")
        case "approval":
            return ("\(item.title) needs you", item.approval?.title ?? "Approval needed")
        case "result":
            let result = item.result
            let body = result?.error ?? result?.sentence ?? outcomeLabel(result?.outcome)
            return ("\(item.title) · \(outcomeLabel(result?.outcome))", body)
        default:
            return nil
        }
    }

    /// The Inbox after a reload: notify once for each new background item.
    func observe(_ items: [InboxItemWire]) async {
        let fresh = items.filter {
            $0.background && $0.createdMs >= launchedAtMs && !seen.contains($0.id)
        }
        seen.append(contentsOf: items.map(\.id).filter { !seen.contains($0) })
        if seen.count > Self.remembered { seen.removeFirst(seen.count - Self.remembered) }
        guard !fresh.isEmpty, shouldPost(), await isAuthorized() else { return }
        for item in fresh.sorted(by: { $0.createdMs < $1.createdMs }) {
            guard let copy = Self.copy(item) else { continue }
            let identifier = Self.identifier(item)
            post(identifier, copy.title, copy.body)
            if item.kind == "result", item.result?.outcome == "done", item.result?.error == nil {
                scheduleRemoval(identifier, Self.successLinger)
            }
        }
    }
}

#if os(macOS)
extension InboxNotifier {
    /// Production notifier: posts while the Inbox window isn't the key window.
    static let shared = InboxNotifier.live()

    static func live() -> InboxNotifier {
        InboxNotifier(shouldPost: livePolicy, isAuthorized: ReceiptNotifier.liveIsAuthorized,
                      post: livePost, scheduleRemoval: liveRemoval)
    }

    static let livePolicy: @MainActor () -> Bool = { !BackgroundWindows.shared.isInboxKey }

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

    static let liveRemoval: Removal = { identifier, after in
        Task { @MainActor in
            try? await Task.sleep(for: after)
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }
}
#endif
