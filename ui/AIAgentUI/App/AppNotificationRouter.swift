#if os(macOS)
//
//  AppNotificationRouter.swift
//  AIAgentUI
//
//  Redesign T13 (integration). The app's notification-center delegate. Computer-use guard
//  notifications keep their own handling, unchanged: every call is forwarded to
//  `GuardNotificationResponder` exactly as it would have received it. Only a click on a
//  receipt notification (`ReceiptNotifier.notificationCategory`) is handled here: it opens
//  the receipt window. Neither can answer, approve or undo anything.
//

import Foundation
import UserNotifications

@MainActor
final class AppNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotificationRouter()

    enum Route: Equatable {
        /// Forward to `GuardNotificationResponder` (guard cards and anything unknown).
        case guardResponder
        /// A click on a receipt notification.
        case receipt
        /// A click on a chat's notification (Session 6): open that chat.
        case chat
        /// A click on an agent run's notification (Session 6): reveal that run.
        case run
    }

    /// Opens the receipt a notification names: the one `ReceiptCenter` holds, else the backend's
    /// (`task.receipt`, by the task id in the identifier), else Task History.
    var openReceipt: @MainActor (_ notificationIdentifier: String) -> Void = { identifier in
        if let held = ReceiptCenter.shared.receipt(forNotificationIdentifier: identifier) {
            AppNavigation.shared.openReceiptWindow(held)
            return
        }
        let prefix = ReceiptNotifier.notificationCategory + "."
        guard identifier.hasPrefix(prefix), let id = UUID(uuidString: String(identifier.dropFirst(prefix.count))),
              ReceiptFeatures.taskReceipt() else {
            AppNavigation.shared.openReceiptWindow(nil)
            return
        }
        Task { await ReceiptCenter.shared.openReceipt(taskID: id) }
    }

    /// Opens the chat a notification names (Session 6, `ChatNotifier`).
    var openChat: @MainActor (_ notificationIdentifier: String) -> Void = { identifier in
        let sessionId = String(identifier.dropFirst(ChatNotifier.category.count + 1))
        let appState = AppState.shared
        AgentWindowController.shared.show(tab: .timeline)
        guard let session = appState.sessions.first(where: { $0.sessionId == sessionId }) else { return }
        Task { await appState.switchSession(session) }
    }

    /// Reveals the run a notification names (Session 6, `RunChatNotifier`).
    var openRun: @MainActor (_ notificationIdentifier: String) -> Void = { identifier in
        let runID = String(identifier.dropFirst(RunChatNotifier.category.count + 1))
        AgentWindowController.shared.show(tab: .timeline)
        Task { _ = await AgentWindowController.shared.revealRun(runID) }
    }

    private var installed = false

    /// Becomes the delegate (idempotent). The guard responder is installed first so its own
    /// later `install()` calls are no-ops and can't take the delegate back; the router then
    /// forwards everything that isn't a receipt to it.
    func install() {
        guard !installed, Bundle.main.bundleURL.pathExtension == "app" else { return }
        installed = true
        GuardNotificationResponder.shared.install()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Which handler a notification click goes to. Only the default action (a click on the
    /// banner) of a receipt notification is the router's; everything else is the guard's.
    nonisolated static func route(category: String, actionIdentifier: String) -> Route {
        guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return .guardResponder }
        if category == ReceiptNotifier.notificationCategory { return .receipt }
        if category == ChatNotifier.category { return .chat }
        if category == RunChatNotifier.category { return .run }
        return .guardResponder
    }

    /// Handles a click. `forwardToGuard` is the unchanged guard path. Internal for tests.
    func handle(category: String, actionIdentifier: String, identifier: String,
                forwardToGuard: () async -> Void) async {
        switch Self.route(category: category, actionIdentifier: actionIdentifier) {
        case .receipt:
            openReceipt(identifier)
        case .chat:
            openChat(identifier)
        case .run:
            openRun(identifier)
        case .guardResponder:
            await forwardToGuard()
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await GuardNotificationResponder.shared.userNotificationCenter(center, willPresent: notification)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        let identifier = request.identifier
        switch Self.route(category: request.content.categoryIdentifier, actionIdentifier: response.actionIdentifier) {
        case .receipt:
            await openReceiptClicked(identifier)
        case .chat:
            await openChatClicked(identifier)
        case .run:
            await openRunClicked(identifier)
        case .guardResponder:
            await GuardNotificationResponder.shared.userNotificationCenter(center, didReceive: response)
        }
    }

    private func openReceiptClicked(_ identifier: String) {
        openReceipt(identifier)
    }

    private func openChatClicked(_ identifier: String) {
        openChat(identifier)
    }

    private func openRunClicked(_ identifier: String) {
        openRun(identifier)
    }
}
#endif
