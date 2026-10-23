#if os(macOS)
import AppKit
import Foundation
import Testing
import UserNotifications
@testable import AIAgentApp

// A10: owner-away notification at guard cards. Nothing real is posted: the
// notifier gets recording `post` / `withdraw` closures and an `isOwnerAway`
// stub, so no UNUserNotificationCenter, window or input is touched. The
// notification never approves anything and never carries card detail
// (credential, shell and secure cards say only "Approval needed").
//
// Ruling 9: "away" means no real owner input for 30 s, and nothing else. The
// app is never frontmost while the agent drives another app, so frontmost-ness
// is not part of the condition.
// Ruling 10: the delivered notification is withdrawn when its card resolves.

@MainActor
private final class PostLog {
    struct Posted: Equatable {
        let identifier: String
        let title: String
        let body: String
        let sound: Bool
    }
    private(set) var posts: [Posted] = []
    private(set) var withdrawn: [String] = []
    func record(_ identifier: String, _ title: String, _ body: String, _ sound: Bool) {
        posts.append(Posted(identifier: identifier, title: title, body: body, sound: sound))
    }
    func withdraw(_ identifier: String) { withdrawn.append(identifier) }
}

@MainActor
private func makeNotifier(away: Bool, log: PostLog) -> GuardNotifier {
    GuardNotifier(post: { log.record($0, $1, $2, $3) }, withdraw: { log.withdraw($0) }, isOwnerAway: { away })
}

@Suite("GuardNotifier")
@MainActor
struct GuardNotifierTests {
    @Test func postsWhenAway() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "g1", category: "delete")
        #expect(log.posts.count == 1)
        // The body is the card's category title, the sound is on.
        #expect(log.posts.first?.body == GuardCard.title(forCategory: "delete"))
        #expect(log.posts.first?.sound == true)
        #expect(log.posts.first?.title.isEmpty == false)
        // A stable per-card identifier, so the notification can be withdrawn later.
        #expect(log.posts.first?.identifier == GuardNotifier.identifier(forGuardId: "g1"))
    }

    @Test func silentWhenPresent() {
        let log = PostLog()
        let notifier = makeNotifier(away: false, log: log)
        notifier.cardShown(guardId: "g1", category: "delete")
        #expect(log.posts.isEmpty)
    }

    @Test func credentialCardBodyHasNoDetail() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        for (index, category) in ["credential", "shell", "secure", " Shell ", "CREDENTIAL"].enumerated() {
            notifier.cardShown(guardId: "g\(index)", category: category)
        }
        #expect(log.posts.count == 5)
        #expect(log.posts.allSatisfy { $0.body == "Approval needed" && $0.sound })
        // Neither the title nor the body leaks the category or its card title.
        for post in log.posts {
            let text = (post.title + " " + post.body).lowercased()
            #expect(!text.contains("password") && !text.contains("secret") && !text.contains("shell"))
        }
    }

    @Test func onePostPerCard() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "g1", category: "delete")
        notifier.cardShown(guardId: "g1", category: "delete")   // the backend re-sent the same card
        #expect(log.posts.count == 1)
        notifier.cardShown(guardId: "g2", category: "delete")   // a different card posts again
        #expect(log.posts.count == 2)
    }

    // Ruling 10: the delivered notification is withdrawn when its card resolves.
    @Test func withdrawnWhenCardResolves() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "g1", category: "delete")
        #expect(log.withdrawn.isEmpty)
        notifier.cardResolved(guardId: "g1")
        #expect(log.withdrawn == [log.posts[0].identifier])
        // Once only, and a resolved card never posts again if the backend re-sends it.
        notifier.cardResolved(guardId: "g1")
        notifier.cardShown(guardId: "g1", category: "delete")
        #expect(log.withdrawn.count == 1)
        #expect(log.posts.count == 1)
    }

    @Test func resolvingACardThatNeverPostedWithdrawsNothing() {
        let log = PostLog()
        let notifier = makeNotifier(away: false, log: log)    // owner present: nothing was posted
        notifier.cardShown(guardId: "g1", category: "delete")
        notifier.cardResolved(guardId: "g1")
        notifier.cardResolved(guardId: "never-seen")
        #expect(log.withdrawn.isEmpty)
    }

    @Test func withdrawAllKeepsOnlyTheCardStillWaiting() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "g1", category: "delete")
        notifier.cardShown(guardId: "g2", category: "purchase")
        notifier.withdrawAll(except: "g2")
        #expect(log.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
        notifier.withdrawAll(except: nil)
        #expect(Set(log.withdrawn) == [GuardNotifier.identifier(forGuardId: "g1"),
                                       GuardNotifier.identifier(forGuardId: "g2")])
        #expect(log.withdrawn.count == 2)
    }

    // The agent's category text is untrusted: an unrecognised category is never echoed.
    @Test func unrecognisedCategoryIsNotEchoed() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "g1", category: "wire $500 to evil.example")
        #expect(log.posts.map(\.body) == ["Approval needed"])
    }

    // A card seen while the owner was present can still notify once they leave.
    @Test func presentCardDoesNotUseUpItsOnePost() {
        let log = PostLog()
        var away = false
        let notifier = GuardNotifier(post: { log.record($0, $1, $2, $3) }, withdraw: { log.withdraw($0) },
                                     isOwnerAway: { away })
        notifier.cardShown(guardId: "g1", category: "purchase")
        #expect(log.posts.isEmpty)
        away = true
        notifier.cardShown(guardId: "g1", category: "purchase")
        notifier.cardShown(guardId: "g1", category: "purchase")
        #expect(log.posts.count == 1)
    }

    @Test func emptyGuardIdNeverPosts() {
        let log = PostLog()
        let notifier = makeNotifier(away: true, log: log)
        notifier.cardShown(guardId: "", category: "delete")
        #expect(log.posts.isEmpty)
    }
}

// MARK: Glue wiring — `ui.guard` reaches the notifier

@MainActor
private func guardEvent(_ w: GlueWorld, id: String, category: String = "delete",
                        extra: [String: Any] = [:]) {
    var payload: [String: Any] = [
        "kind": "guard", "guard_id": id, "category": category, "what": "Move report.pdf to Trash",
        "why": "Deletes a file", "buttons": ["deny", "once"], "timeout_s": 60,
    ]
    payload.merge(extra) { _, new in new }
    w.agent.handle(event("ui", payload))
}

@MainActor
private func resolveEvent(_ w: GlueWorld, id: String, decision: String) {
    w.agent.handle(event("ui", ["kind": "guard_resolved", "guard_id": id, "decision": decision]))
}

@Suite("GuardNotifier glue")
@MainActor
struct GuardNotifierGlueTests {
    // Ruling 9: only the owner's real input decides. In these tests our app is not
    // frontmost (there is no active NSApp), exactly like a real session where the
    // agent drives another app; it must make no difference.
    @Test func postsWhenOwnerIdleForThirtySeconds() {
        let w = GlueWorld()
        w.startSession()
        w.clock = GuardNotifier.awayAfter - 1
        guardEvent(w, id: "g1")
        #expect(w.notifications.isEmpty)
        w.clock = GuardNotifier.awayAfter
        guardEvent(w, id: "g2")
        #expect(w.notifications.count == 1)
        #expect(w.notifications.first?.body == GuardCard.title(forCategory: "delete"))
        #expect(w.notifications.first?.sound == true)
    }

    @Test func silentWhenPresentEvenWhenTheAppIsNotFrontmost() throws {
        #expect(NSApp?.isActive != true, "the app is not frontmost in this test")
        let w = GlueWorld()
        w.startSession()
        w.clock = 100
        w.glue.monitor?.process(try #require(ownerClick()))   // real owner input just now
        w.clock = 100 + GuardNotifier.awayAfter - 1
        guardEvent(w, id: "g1")
        #expect(w.overlay.model.guardCard?.guardId == "g1")
        #expect(w.notifications.isEmpty)
    }

    @Test func freshSessionCountsTheTaskApprovalAsOwnerInput() {
        let w = GlueWorld()
        w.clock = 500
        w.startSession()
        w.clock = 510
        guardEvent(w, id: "g1")
        #expect(w.notifications.isEmpty)
    }

    @Test func ownerInputRestartsTheAwayClock() throws {
        let w = GlueWorld()
        w.startSession()
        w.clock = 25
        w.glue.monitor?.process(try #require(ownerClick()))
        w.clock = 50                       // 50 s into the session, 25 s since the owner's click
        guardEvent(w, id: "g1")
        #expect(w.notifications.isEmpty)
        w.clock = 56
        guardEvent(w, id: "g2")
        #expect(w.notifications.count == 1)
    }

    @Test func runShellCardNotificationCarriesNoCommand() {
        let w = GlueWorld()
        w.startSession()
        w.clock = 60
        guardEvent(w, id: "g1", category: "shell", extra: [
            "action": "run_shell", "what": "Run shell command: rm -rf ~/Secrets", "command": "rm -rf ~/Secrets",
        ])
        #expect(w.notifications.count == 1)
        #expect(w.notifications.first?.body == "Approval needed")
        let text = w.notifications.map { $0.title + " " + $0.body }.joined()
        #expect(!text.contains("rm") && !text.contains("Secrets"))
    }

    @Test func resentCardPostsOnce() {
        let w = GlueWorld()
        w.startSession()
        w.clock = 60
        guardEvent(w, id: "g1")
        guardEvent(w, id: "g1")
        #expect(w.notifications.count == 1)
    }

    @Test func notificationNeverAnswersTheCard() async {
        let w = GlueWorld()
        w.startSession()
        w.clock = 60
        guardEvent(w, id: "g1")
        #expect(w.notifications.count == 1)
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(w.overlay.model.guardCard?.guardId == "g1")
        #expect(w.overlay.model.guardCard?.isLive == true)
        #expect(!w.ipc.confirms.contains { $0.requestId == "g1" })
        w.agent.sendControl("stop")
    }

    @Test func noNotificationWithoutALiveSession() {
        let w = GlueWorld()
        w.clock = 60
        guardEvent(w, id: "g1")            // no task approved: the sink is unbound
        #expect(w.notifications.isEmpty)
    }

    // MARK: Ruling 10 — withdrawn when the card resolves

    private func postedCard(_ w: GlueWorld, id: String = "g1") {
        w.startSession()
        w.clock = 60
        guardEvent(w, id: id)
        #expect(w.notifications.map(\.identifier) == [GuardNotifier.identifier(forGuardId: id)])
        #expect(w.withdrawn.isEmpty)
    }

    @Test func withdrawnWhenTheBackendResolvesTheCard() {
        for decision in ["once", "task", "deny", "timeout", "cancelled"] {
            let w = GlueWorld()
            postedCard(w)
            resolveEvent(w, id: "g1", decision: decision)
            #expect(w.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")], "\(decision)")
        }
    }

    @Test func withdrawnWhenTheOwnerAnswersTheCard() {
        let w = GlueWorld()
        postedCard(w)
        w.overlay.model.onGuard?("g1", false, "once")   // the owner's real Deny click
        #expect(w.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
        w.agent.sendControl("stop")
    }

    @Test func withdrawnWhenANewCardReplacesIt() {
        let w = GlueWorld()
        postedCard(w)
        guardEvent(w, id: "g2")
        #expect(w.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
        #expect(w.notifications.map(\.identifier).last == GuardNotifier.identifier(forGuardId: "g2"))
    }

    @Test func withdrawnWhenTheSessionEnds() {
        let w = GlueWorld()
        postedCard(w)
        w.agent.handle(event("ui", ["kind": "done", "summary": "ok"]))
        #expect(w.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
    }

    @Test func withdrawnWhenTheSessionIsStoppedOrKilled() {
        let stopped = GlueWorld()
        postedCard(stopped)
        stopped.glue.sessionEnded()                        // Stop, error, disconnect
        #expect(stopped.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])

        let killed = GlueWorld()
        postedCard(killed)
        killed.glue.killSwitchPressed()                    // ⌘⌥Esc
        #expect(killed.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
    }

    @Test func withdrawnWhenTheOwnerTakesOver() {
        let w = GlueWorld()
        postedCard(w)
        w.state("taken_over")                              // the backend abandons the card
        resolveEvent(w, id: "g1", decision: "cancelled")
        #expect(w.withdrawn == [GuardNotifier.identifier(forGuardId: "g1")])
    }

    // Final review I2: on a fresh install nothing else asks for notification
    // permission, so the first task approval does (once; the system prompts once).
    @Test func notificationPermissionIsRequestedOnceAtTheFirstTaskApproval() {
        let w = GlueWorld()
        #expect(w.notificationAuthorizationRequests == 0)   // not at launch
        w.startSession("task-1")
        #expect(w.notificationAuthorizationRequests == 1)
        w.glue.sessionEnded()
        w.startSession("task-2")
        #expect(w.notificationAuthorizationRequests == 1)   // idempotent
    }

    @Test func notificationPermissionRequestNeverBlocksTheSession() {
        // The injected request never answers (a system prompt still open): the
        // session starts and a card still notifies the away owner.
        let w = GlueWorld()
        w.startSession()
        #expect(w.notificationAuthorizationRequests == 1)
        #expect(w.glue.sessionActive)
        #expect(w.overlay.began == ["Do it"])
        w.clock = GuardNotifier.awayAfter
        guardEvent(w, id: "g1")
        #expect(w.notifications.count == 1)
    }

    @Test func guardNotificationsAskOnlyForAlertsAndSound() {
        #expect(GuardNotifier.authorizationOptions == [.alert, .sound])
    }

    @Test func nothingToWithdrawWhenNothingWasPosted() {
        let w = GlueWorld()
        w.startSession()
        guardEvent(w, id: "g1")                            // owner present: silent
        resolveEvent(w, id: "g1", decision: "once")
        #expect(w.notifications.isEmpty)
        #expect(w.withdrawn.isEmpty)
    }
}
#endif
