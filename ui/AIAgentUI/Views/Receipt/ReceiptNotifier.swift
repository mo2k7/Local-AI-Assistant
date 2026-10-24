//
//  ReceiptNotifier.swift
//  AIAgentUI
//
//  T10 · Posts a system notification for a finished task, but only when the panel is
//  hidden (otherwise the receipt is already on screen at the end of the timeline). T13
//  wires it to `RunEvent.finished`.
//
//  It never asks for notification permission: onboarding (T12) and the existing
//  permission flow own that. Without permission it does nothing. The text is the
//  receipt's title (the owner's own words) and its sentence (`ReceiptBuilder`, journal
//  counts only), never model text. The notification carries no actions: it can't undo,
//  retry or approve anything.
//

import Foundation
#if os(macOS)
import AppKit
import UserNotifications
#endif

@MainActor
final class ReceiptNotifier {
    typealias Post = @MainActor (_ identifier: String, _ title: String, _ body: String) -> Void
    typealias IsAuthorized = @MainActor () async -> Bool

    /// Marks receipt notifications so a click handler can recognise them.
    nonisolated static let notificationCategory = "com.aiagent.receipt"

    private let isPanelHidden: @MainActor () -> Bool
    private let isAuthorized: IsAuthorized
    private let post: Post
    private var posted: [UUID] = []
    private static let remembered = 64

    init(isPanelHidden: @escaping @MainActor () -> Bool,
         isAuthorized: @escaping IsAuthorized,
         post: @escaping Post) {
        self.isPanelHidden = isPanelHidden
        self.isAuthorized = isAuthorized
        self.post = post
    }

    static func identifier(for receipt: TaskReceipt) -> String {
        "\(notificationCategory).\(receipt.id.uuidString)"
    }

    /// "Tidy Downloads · Succeeded"
    static func title(for receipt: TaskReceipt) -> String {
        "\(receipt.title) · \(ReceiptOutcomeStyle(outcome: receipt.outcome).label)"
    }

    /// A task finished. Posts when the panel is hidden, permission was already granted and
    /// this receipt hasn't been posted. Returns whether it posted.
    @discardableResult
    func taskFinished(_ receipt: TaskReceipt) async -> Bool {
        guard isPanelHidden(), !posted.contains(receipt.id) else { return false }
        guard await isAuthorized() else { return false }
        guard isPanelHidden(), !posted.contains(receipt.id) else { return false }
        posted.append(receipt.id)
        if posted.count > Self.remembered { posted.removeFirst() }
        post(Self.identifier(for: receipt), Self.title(for: receipt), receipt.sentence)
        return true
    }
}

#if os(macOS)
extension ReceiptNotifier {
    /// Production notifier. `isPanelHidden` comes from the panel controller (T13).
    static func live(isPanelHidden: @escaping @MainActor () -> Bool) -> ReceiptNotifier {
        ReceiptNotifier(isPanelHidden: isPanelHidden, isAuthorized: liveIsAuthorized, post: livePost)
    }

    /// Reads the current setting only; never requests it. False outside an app bundle
    /// (tests), where `UNUserNotificationCenter.current()` traps.
    static let liveIsAuthorized: IsAuthorized = {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let status = settings.authorizationStatus
                continuation.resume(returning: status == .authorized || status == .provisional)
            }
        }
    }

    static let livePost: Post = { identifier, title, body in
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = notificationCategory
        // No userInfo, no actions: the notification can't change anything.
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
#endif
