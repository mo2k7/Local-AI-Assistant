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
    }

    /// Opens the receipt a notification names (`ReceiptCenter` knows it), else Task History.
    var openReceipt: @MainActor (_ notificationIdentifier: String) -> Void = { identifier in
        AppNavigation.shared.openReceiptWindow(ReceiptCenter.shared.receipt(forNotificationIdentifier: identifier))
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
        guard category == ReceiptNotifier.notificationCategory,
              actionIdentifier == UNNotificationDefaultActionIdentifier else { return .guardResponder }
        return .receipt
    }

    /// Handles a click. `forwardToGuard` is the unchanged guard path. Internal for tests.
    func handle(category: String, actionIdentifier: String, identifier: String,
                forwardToGuard: () async -> Void) async {
        switch Self.route(category: category, actionIdentifier: actionIdentifier) {
        case .receipt:
            openReceipt(identifier)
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
        case .guardResponder:
            await GuardNotificationResponder.shared.userNotificationCenter(center, didReceive: response)
        }
    }

    private func openReceiptClicked(_ identifier: String) {
        openReceipt(identifier)
    }
}
#endif
