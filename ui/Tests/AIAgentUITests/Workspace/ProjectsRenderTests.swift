#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Projects renders and the past-chats step")
@MainActor
struct ProjectsRenderTests {
    private func searched(_ results: [[String: Any]], status: ToolCallStatus = .success) -> ToolCall {
        let body: [String: Any] = ["ok": true, "output": ["ok": true, "scope": "project:ledger-app", "results": results]]
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        return ToolCall(name: "search_past_chats", arguments: ["query": .string("marketing budget")], status: status, result: text)
    }

    @Test func aPastChatSearchSaysWhichChatsItUsed() {
        #expect(TimelinePastChats.usedLine(searched([["title": "Q3 budget review"], ["title": "Invoice export"]]))
                == "Used: Q3 budget review, Invoice export")
        #expect(TimelinePastChats.usedLine(searched([])) == "No past chats matched.")
        let many = (1...5).map { ["title": "Chat \($0)"] }
        #expect(TimelinePastChats.usedLine(searched(many)) == "Used: Chat 1, Chat 2, Chat 3 +2 more")
        #expect(TimelinePastChats.usedLine(searched([["title": "x"]], status: .executing)) == nil)
        #expect(TimelinePastChats.usedLine(searched([["title": "bad\u{202E}txt"]])) == "Used: bad⟨U+202E⟩txt")
        let step = ToolStepPresentation.describe(searched([]))
        #expect(step.verb == "Searched past chats" && step.target == "marketing budget")
    }

    @Test func theSidebarAndAProjectPageRenderInBothThemes() async throws {
        let client = FakeProjectsClient()
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: RenderAllowAuth())
        _ = workspaces.addFolder("/Users/me/ledger-app")
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                       grantFolder: { _ in }, projects: ProjectsModel(client: client))
        var chat = SessionListItem(sessionId: "s1", title: "Plan the Q3 review", memoryMode: .on, updatedAt: 5, status: "active")
        chat.projectID = "ledger-app"
        env.legacySessions = [chat, SessionListItem(sessionId: "s2", title: "Groceries", memoryMode: .on, updatedAt: 9, status: "active")]
        await env.connect()
        _ = await env.projects?.saveInstructions("ledger-app", text: "Answer in British English.")
        let views: [(String, AnyView)] = [
            ("projects-sidebar", AnyView(WorkspaceSidebar(env: env).frame(width: 240, height: 560))),
            ("project-page", AnyView(ProjectPageView(env: env, projectID: "ledger-app").frame(width: 760, height: 560))),
            ("all-chats", AnyView(AllChatsView(env: env, projectID: nil).frame(width: 760, height: 360))),
        ]
        for (name, view) in views {
            let shots = WorkspaceRender.allModes(view, name: name)
            let light = try #require(shots.light, "\(name)")
            let dark = try #require(shots.dark, "\(name)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(name)")
        }
        #expect(env.sidebarSections.projects.first?.chats.map(\.title) == ["Plan the Q3 review"])
    }

    @Test func aProjectTheBackendDoesntEnforceYetRendersItsFolderAndEnforce() async throws {
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: RenderAllowAuth())
        _ = workspaces.addFolder("/Users/me/ledger-app")
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces,
                                       grantFolder: { _ in },
                                       access: AccessModesModel(transport: EmptyAccessBackend(), ownerAuth: {}))
        await env.connect()
        #expect(!env.accessEnforced("ledger-app"))
        #expect(env.projectFolders("ledger-app").map(\.path) == ["/Users/me/ledger-app"])
        let shots = WorkspaceRender.allModes(ProjectPageView(env: env, projectID: "ledger-app").frame(width: 760, height: 560),
                                             name: "project-page-not-enforced")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
        #expect(ProjectFolderCopy.notEnforced
                == "Not enforced yet. Chats here use General's access; agent runs here ask before every change. Neither is limited to this project's folders yet.")
    }
}

/// A backend that enforces nothing yet.
@MainActor
private final class EmptyAccessBackend: AccessModesTransport {
    func sendAccessRPC(method: String, params: [String: AnyCodable]) async throws -> String { #"{"modes": []}"# }
}

@MainActor
private final class RenderAllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}
#endif
