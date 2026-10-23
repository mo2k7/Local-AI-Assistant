#if os(macOS)
import AppKit
import Foundation
import UserNotifications

/// A10: tells the owner a guard card is waiting when they are not looking.
///
/// The notification is only a nudge. It carries no action buttons and never
/// approves, denies or answers anything: the card is approved solely by the
/// owner's provably real click on the overlay (plus Touch ID / password for the
/// high-risk categories), unchanged. Its text never carries card detail: the
/// body is the card's category title, and credential, shell and secure cards say
/// only "Approval needed". The agent's own words (`what`, `why`, `command`, the
/// raw category string) are never used.
///
/// The notifier decides whether to post (`isOwnerAway`, injected so tests are
/// deterministic) and posts at most once per card (`post`, injected; the
/// production closure is `livePost`). "Away" means no real owner input for
/// `awayAfter` seconds and nothing else: the app is never frontmost while the
/// agent drives another app, so frontmost-ness says nothing about the owner.
/// When the card resolves (answered, expired, session over) the delivered
/// notification is withdrawn (`withdraw`, production: `liveWithdraw`).
@MainActor
final class GuardNotifier {
    typealias Post = (_ identifier: String, _ title: String, _ body: String, _ sound: Bool) -> Void
    typealias Withdraw = (_ identifier: String) -> Void
    /// Asks the system for permission to show the guard notification. Fire and
    /// forget: it never waits for the owner's answer.
    typealias RequestAuthorization = () -> Void

    /// The owner counts as away after this long without any real input of theirs.
    static let awayAfter: TimeInterval = 30
    static let title = "AI Agent is waiting for you"
    static let genericBody = "Approval needed"
    /// Categories whose notification says nothing about the card.
    static let detaillessCategories: Set<String> = ["credential", "shell", "secure"]
    /// The only categories whose own title may be shown; anything else is the
    /// agent's text and falls back to `genericBody`.
    static let titledCategories: Set<String> = [
        "delete", "send_submit", "purchase", "unknown", "settings", "discard_unsaved", "permission",
    ]
    /// Remember this many posted card ids (one post per card; a card lives ~60 s).
    private static let rememberedCards = 64

    /// Stable per-card notification identifier (what `withdraw` removes).
    static func identifier(forGuardId guardId: String) -> String {
        "\(notificationCategory).\(guardId)"
    }

    private let post: Post
    private let withdraw: Withdraw
    private let isOwnerAway: () -> Bool
    private var postedOrder: [String] = []
    private var posted: Set<String> = []
    /// Posted and not yet withdrawn.
    private var outstanding: Set<String> = []

    init(post: @escaping Post, withdraw: @escaping Withdraw, isOwnerAway: @escaping () -> Bool) {
        self.post = post
        self.withdraw = withdraw
        self.isOwnerAway = isOwnerAway
    }

    /// A guard card is on screen. Posts when the owner is away and this card has
    /// not been posted before; returns whether it posted.
    @discardableResult
    func cardShown(guardId: String, category: String) -> Bool {
        guard !guardId.isEmpty, !posted.contains(guardId), isOwnerAway() else { return false }
        posted.insert(guardId)
        outstanding.insert(guardId)
        postedOrder.append(guardId)
        if postedOrder.count > Self.rememberedCards { posted.remove(postedOrder.removeFirst()) }
        post(Self.identifier(forGuardId: guardId), Self.title, Self.body(forCategory: category), true)
        return true
    }

    /// The card resolved (approved, denied, expired, cancelled, session over):
    /// take its notification down. A no-op for a card that was never posted.
    func cardResolved(guardId: String) {
        guard outstanding.remove(guardId) != nil else { return }
        withdraw(Self.identifier(forGuardId: guardId))
    }

    /// Withdraw every outstanding notification except the card still waiting
    /// (`keep`), or all of them when `keep` is nil.
    func withdrawAll(except keep: String? = nil) {
        for guardId in outstanding where guardId != keep { cardResolved(guardId: guardId) }
    }

    /// The category title for a known, detailed category; `genericBody` for
    /// credential, shell, secure and anything unrecognised.
    static func body(forCategory category: String) -> String {
        let normalized = GuardCard.normalizedCategory(category)
        guard !detaillessCategories.contains(normalized), titledCategories.contains(normalized) else {
            return genericBody
        }
        return GuardCard.title(forCategory: normalized)
    }
}

// MARK: Production (UNUserNotificationCenter)

extension GuardNotifier {
    /// Marks the guard notification so the delegate can recognise a click on it.
    nonisolated static let notificationCategory = "com.aiagent.computeruse.guard"

    /// What the guard notification needs: a banner and a sound (no badge).
    static let authorizationOptions: UNAuthorizationOptions = [.alert, .sound]

    /// Requests `authorizationOptions` (final review I2). Nothing else asks on a
    /// fresh install (`PermissionsManager` only does from its settings view), so
    /// `LiveSessionGlue` calls this once, at the first task approval. The system
    /// prompts at most once, and the completion is ignored: a denial only means
    /// `add` is dropped, never that the session waits. A no-op outside an app
    /// bundle, like `livePost`.
    static let liveRequestAuthorization: RequestAuthorization = {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: authorizationOptions) { _, _ in }
    }

    /// Posts through `UNUserNotificationCenter` (authorization is requested at
    /// the first task approval, `liveRequestAuthorization`). A no-op outside an
    /// app bundle (tests, the SwiftPM test runner), where
    /// `UNUserNotificationCenter.current()` traps.
    static let livePost: Post = { identifier, title, body, sound in
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        GuardNotificationResponder.shared.install()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound ? .default : nil
        content.categoryIdentifier = notificationCategory
        // No userInfo, no actions: nothing in the notification can answer the card.
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Takes the card's notification down, whether delivered or still pending.
    static let liveWithdraw: Withdraw = { identifier in
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}

/// Shows the guard notification even while the app is frontmost, and brings the
/// overlay forward when it is clicked. It never activates the app (that would
/// pull focus off the app the agent is driving) and never answers the card.
@MainActor
final class GuardNotificationResponder: NSObject, UNUserNotificationCenterDelegate {
    static let shared = GuardNotificationResponder()

    /// Brings the live overlay forward, only while a card is still waiting.
    var bringOverlayForward: @MainActor () -> Void = {
        let overlay = LiveOverlayController.shared
        if overlay.model.guardCard != nil { overlay.show() }
    }

    private var installed = false

    /// Becomes the notification center's delegate (idempotent).
    func install() {
        guard !installed else { return }
        installed = true
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.notification.request.content.categoryIdentifier == GuardNotifier.notificationCategory,
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { self.bringOverlayForward() }
    }
}
#endif
