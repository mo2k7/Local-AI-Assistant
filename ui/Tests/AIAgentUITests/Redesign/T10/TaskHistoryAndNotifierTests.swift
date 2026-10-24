import Foundation
import Testing
@testable import AIAgentApp

@Suite("T10 Task History")
@MainActor
struct TaskHistoryTests {
    @Test func groupsAndMetaMatchThePrototype() {
        let items = TaskHistoryItem.listing(RedesignFixtures.taskHistory,
                                            including: RedesignFixtures.tidyDownloadsReceipt(.succeeded))
        let groups = TaskHistoryGrouping.groups(items, clock: .fixture)
        #expect(groups.map(\.title) == ["Today", "Yesterday", "This Week"])
        #expect(groups[0].items.map(\.title) == ["Tidy Downloads", "Summarize PHYS 210 syllabus", "Rename lab photos by date"])
        let metas = groups.flatMap { g in g.items.map { TaskHistoryGrouping.meta($0, group: g.title, clock: .fixture) } }
        #expect(metas == ["10:40 · Succeeded", "09:12 · 1 note", "08:30 · 24 changes",
                          "16:05 · 112 changes, 4 skipped", "11:20 · Lost network drive",
                          "Tue · Stopped at step 2", "Mon · 61 changes undone"])
    }

    @Test func listingAlwaysIncludesTheReceiptOnScreen() {
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.partlySucceeded)
        let items = TaskHistoryItem.listing([], including: receipt)
        #expect(items == [TaskHistoryItem(receipt: receipt)])
        #expect(items[0].detail == "Partly Succeeded")
    }

    @Test func searchFiltersByTitle() {
        let found = TaskHistoryGrouping.filter(RedesignFixtures.taskHistory, query: "photos")
        #expect(found.map(\.title) == ["Rename lab photos by date", "Find duplicate photos"])
        #expect(TaskHistoryGrouping.filter(RedesignFixtures.taskHistory, query: "  ").count == 6)
    }

    @Test func productionHasNoFixtureReceipts() {
        // STUB(T10): BACKEND.md R5. The live window lists nothing and says so.
        #expect(TaskHistorySource.live.isEmpty)
        #expect(TaskHistoryView().items.isEmpty)
        #expect(TaskHistoryEmptyState.title == "No Receipts Yet")
        #expect(!TaskHistoryEmptyState.message.isEmpty)
        #expect(ReceiptCapabilities.live.usageAvailable == false)
    }
}

@Suite("T10 Receipt notifier")
@MainActor
struct ReceiptNotifierTests {
    final class Spy {
        var posts: [(String, String, String)] = []
        var authChecks = 0
    }

    private func notifier(hidden: Bool, authorized: Bool, spy: Spy) -> ReceiptNotifier {
        ReceiptNotifier(isPanelHidden: { hidden },
                        isAuthorized: { spy.authChecks += 1; return authorized },
                        post: { spy.posts.append(($0, $1, $2)) })
    }

    @Test func postsOnlyWhenThePanelIsHidden() async {
        let spy = Spy()
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        #expect(await notifier(hidden: false, authorized: true, spy: spy).taskFinished(receipt) == false)
        #expect(spy.posts.isEmpty)
        #expect(spy.authChecks == 0)
    }

    @Test func withoutPermissionItDoesNothing() async {
        let spy = Spy()
        let posted = await notifier(hidden: true, authorized: false, spy: spy)
            .taskFinished(RedesignFixtures.tidyDownloadsReceipt(.failed))
        #expect(!posted)
        #expect(spy.posts.isEmpty)
    }

    @Test func postsTitleAndBuilderSentenceOnce() async {
        let spy = Spy()
        let n = notifier(hidden: true, authorized: true, spy: spy)
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.partlySucceeded)
        #expect(await n.taskFinished(receipt))
        #expect(await n.taskFinished(receipt) == false)
        #expect(spy.posts.count == 1)
        #expect(spy.posts[0].0 == "com.aiagent.receipt.\(receipt.id.uuidString)")
        #expect(spy.posts[0].1 == "Tidy Downloads · Partly Succeeded")
        #expect(spy.posts[0].2 == "Moved 38 files into 4 folders and renamed 6. Skipped 3 files and kept 1 installer.")
    }

    @Test func liveAuthorizationIsFalseOutsideTheAppBundle() async {
        // The test runner isn't an .app: the live check reads nothing and never prompts.
        #expect(await ReceiptNotifier.liveIsAuthorized() == false)
    }
}
