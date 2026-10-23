#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// A10: owner-away notification at guard cards. Nothing real is posted: the
// notifier gets a recording `post` closure and an `isOwnerAway` stub, so no
// UNUserNotificationCenter, window or input is touched. The notification never
// approves anything and never carries card detail (credential, shell and
// secure cards say only "Approval needed").

@MainActor
private final class PostLog {
    struct Posted: Equatable { let title: String; let body: String; let sound: Bool }
    private(set) var posts: [Posted] = []
    func record(_ title: String, _ body: String, _ sound: Bool) {
        posts.append(Posted(title: title, body: body, sound: sound))
    }
}

@MainActor
private func makeNotifier(away: Bool, log: PostLog) -> GuardNotifier {
    GuardNotifier(post: { log.record($0, $1, $2) }, isOwnerAway: { away })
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
        let notifier = GuardNotifier(post: { log.record($0, $1, $2) }, isOwnerAway: { away })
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

@Suite("GuardNotifier glue")
@MainActor
struct GuardNotifierGlueTests {
    @Test func guardCardNotifiesWhenAppIsNotFrontmost() {
        let w = GlueWorld()
        w.appFrontmost = false
        w.startSession()
        guardEvent(w, id: "g1")
        #expect(w.notifications.count == 1)
        #expect(w.notifications.first?.body == GuardCard.title(forCategory: "delete"))
        #expect(w.notifications.first?.sound == true)
    }

    @Test func silentWhileFrontmostAndOwnerRecentlyActive() {
        let w = GlueWorld()
        w.startSession()
        w.clock = 10
        guardEvent(w, id: "g1")
        #expect(w.overlay.model.guardCard?.guardId == "g1")
        #expect(w.notifications.isEmpty)
    }

    @Test func notifiesAfterThirtySecondsWithoutOwnerInput() {
        let w = GlueWorld()
        w.startSession()
        w.clock = GuardNotifier.awayAfter - 1
        guardEvent(w, id: "g1")
        #expect(w.notifications.isEmpty)
        w.clock = GuardNotifier.awayAfter
        guardEvent(w, id: "g2")
        #expect(w.notifications.count == 1)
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
        w.appFrontmost = false
        w.startSession()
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
        w.appFrontmost = false
        w.startSession()
        guardEvent(w, id: "g1")
        guardEvent(w, id: "g1")
        #expect(w.notifications.count == 1)
    }

    @Test func notificationNeverAnswersTheCard() async {
        let w = GlueWorld()
        w.appFrontmost = false
        w.startSession()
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
        w.appFrontmost = false
        guardEvent(w, id: "g1")            // no task approved: the sink is unbound
        #expect(w.notifications.isEmpty)
    }
}
#endif
