#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// Projects (Session 4): the Claude.ai-style sidebar. Projects A→Z, each with its newest chats and
// View all; Recents holds normal chats; a chat of an unknown or trashed project never shows as a
// normal chat.

private func chat(_ id: String, _ project: String?, _ activity: Double, title: String? = nil) -> SidebarChat {
    SidebarChat(id: id, title: title ?? "Chat \(id)", projectID: project, lastActivity: activity)
}

@Suite("Projects sidebar model")
struct SidebarModelTests {
    @Test func projectsSortByNameAndListTheirNewestChats() {
        let sections = SidebarModel.sections(
            projects: [SidebarProjectInfo(id: "thesis", name: "Thesis"), SidebarProjectInfo(id: "ledger-app", name: "Ledger App")],
            chats: [chat("a1", "ledger-app", 10), chat("a2", "ledger-app", 30), chat("t1", "thesis", 20)])
        #expect(sections.projects.map(\.id) == ["ledger-app", "thesis"])
        #expect(sections.projects[0].chats.map(\.id) == ["a2", "a1"])
        #expect(sections.projects[0].totalChats == 2)
        #expect(!sections.projects[0].showsViewAll)
        #expect(sections.recents.isEmpty)
    }

    @Test func aProjectShowsFiveChatsThenViewAll() {
        let chats = (1...7).map { chat("c\($0)", "ledger-app", Double($0)) }
        let project = SidebarModel.sections(projects: [SidebarProjectInfo(id: "ledger-app", name: "Ledger")], chats: chats).projects[0]
        #expect(project.chats.map(\.id) == ["c7", "c6", "c5", "c4", "c3"])
        #expect(project.chats.count == SidebarModel.chatsPerProject)
        #expect(project.totalChats == 7)
        #expect(project.showsViewAll)
    }

    @Test func recentsHoldNormalChatsNewestFirstThenViewAll() {
        let chats = (1...10).map { chat("n\($0)", nil, Double($0)) } + [chat("p1", "ledger-app", 99)]
        let sections = SidebarModel.sections(projects: [SidebarProjectInfo(id: "ledger-app", name: "Ledger")], chats: chats)
        #expect(sections.recents.map(\.id) == ["n10", "n9", "n8", "n7", "n6", "n5", "n4", "n3"])
        #expect(sections.recentsTotal == 10)
        #expect(sections.showsAllRecents)
        #expect(!sections.recents.contains { $0.id == "p1" })
    }

    @Test func chatsOfAnUnknownOrTrashedProjectAreNeverShownAsNormalChats() {
        let sections = SidebarModel.sections(projects: [SidebarProjectInfo(id: "ledger-app", name: "Ledger")],
                                             chats: [chat("x", "thesis", 5), chat("n", nil, 1)])
        #expect(sections.recents.map(\.id) == ["n"])
        #expect(sections.projects[0].chats.isEmpty)
    }

    @Test func viewAllListsEveryChatOfAScopeNewestFirst() {
        let chats = (1...12).map { chat("c\($0)", $0 % 2 == 0 ? "ledger-app" : nil, Double($0)) }
        #expect(SidebarModel.allChats(in: "ledger-app", chats: chats).map(\.id) == ["c12", "c10", "c8", "c6", "c4", "c2"])
        #expect(SidebarModel.allChats(in: nil, chats: chats).map(\.id) == ["c11", "c9", "c7", "c5", "c3", "c1"])
    }

    @Test func tiesKeepAStableOrder() {
        let sections = SidebarModel.sections(projects: [], chats: [chat("b", nil, 1), chat("a", nil, 1)])
        #expect(sections.recents.map(\.id) == ["a", "b"])
    }

    @Test func sidebarSearchIncludesOlderChatsAndKeepsTheirScope() {
        let projects = [SidebarProjectInfo(id: "p", name: "Design"),
                        SidebarProjectInfo(id: "q", name: "Unrelated")]
        let recent = (1...10).map { chat("r\($0)", nil, Double($0), title: "Résumé \($0)") }
        let scoped = (1...7).map { chat("p\($0)", "p", Double($0), title: "Résumé \($0)") }
        let results = SidebarModel.sections(projects: projects,
            chats: recent + scoped + [chat("hidden", "gone", 99, title: "Résumé")], query: "  RESUME  ")
        #expect(results.projects.map(\.id) == ["p"])
        #expect(results.projects[0].chats.map(\.id) == scoped.reversed().map(\.id))
        #expect(results.recents.map(\.id) == recent.reversed().map(\.id))
        #expect(!results.projects[0].showsViewAll && !results.showsAllRecents)
    }

    @Test func sidebarSearchFindsProjectNamesEvenWithoutMatchingChats() {
        let projects = [SidebarProjectInfo(id: "p", name: "Café"), SidebarProjectInfo(id: "q", name: "Draft")]
        let chats = [chat("c1", "p", 1)]
        let results = SidebarModel.sections(projects: projects, chats: chats, query: "cafe")
        #expect(results.projects.map(\.id) == ["p"])
        #expect(results.projects[0].chats.isEmpty && results.recents.isEmpty)
        #expect(SidebarModel.sections(projects: projects, chats: chats, query: "  ") ==
                SidebarModel.sections(projects: projects, chats: chats))
    }

    @Test func keyboardSelectionMustBelongToTheCurrentlyVisibleRows() {
        let chats = [chat("p", "project", 1), chat("q", nil, 2)]
        let visible = SidebarModel.allChats(in: "project", chats: chats)
        #expect(SidebarModel.visibleSelection("p", in: visible) == "p")
        #expect(SidebarModel.visibleSelection("q", in: visible) == nil)
        #expect(SidebarModel.visibleSelection("p", in: SidebarModel.search(visible, query: "missing")) == nil)
        #expect(SidebarModel.visibleSelection(nil, in: visible) == nil)
    }

    // View all: a search over the list's own titles (case and accents ignored), in its order.
    @Test func viewAllSearchMatchesTitlesIgnoringCaseAndAccents() {
        let chats = [SidebarChat(id: "a", title: "Résumé for Q3", projectID: nil, lastActivity: 9),
                     SidebarChat(id: "b", title: "Groceries", projectID: nil, lastActivity: 8),
                     SidebarChat(id: "c", title: "resume draft", projectID: nil, lastActivity: 7)]
        #expect(SidebarModel.search(chats, query: "RESUME").map(\.id) == ["a", "c"])
        #expect(SidebarModel.search(chats, query: "  ").map(\.id) == ["a", "b", "c"])
        #expect(SidebarModel.search(chats, query: "invoice").isEmpty)
        #expect(SidebarModel.noMatches("invoice") == "No chats match \u{201C}invoice\u{201D}.")
    }
}
#endif
