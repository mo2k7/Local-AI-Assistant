#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

@MainActor
private func demoEnvironment() -> WorkspaceEnvironment {
    let env = WorkspaceEnvironment(store: RunFixtures.demoStore(), client: PreviewRunsClient(),
                                   workspaces: WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth()),
                                   grantFolder: { _ in }, spendLoader: nil)
    env.reconcile()
    return env
}

@Suite("Quick capture and palette")
@MainActor
struct QuickCaptureAndPaletteTests {
    @Test func quickCaptureListsLiveRunsNeedsYouFirstAtMostFive() {
        let env = demoEnvironment()
        let rows = QuickCaptureView.rows(env)
        #expect(rows.count == 5)
        #expect(rows.first == "run-demo-3")
        #expect(rows.allSatisfy { env.store.entry($0).map { !$0.snapshot.state.isTerminal } ?? false })
    }

    @Test func quickCaptureShowsTheSteerTargetFirst() {
        let env = demoEnvironment()
        env.select("run-demo-6")
        #expect(QuickCaptureView.rows(env).first == "run-demo-6")
    }

    @Test func quickCaptureRenders() throws {
        let env = demoEnvironment()
        env.select("run-demo-2")
        let shots = WorkspaceRender.allModes(QuickCaptureView(env: env, onOpenWorkspace: {}).frame(width: 420, height: 600),
                                             name: "quick-capture")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }

    @Test func paletteListsAgentsWithNumbersAndSkills() {
        var input = PaletteLiveInput()
        input.agentRuns = [PaletteAgentRun(id: "run-demo-2", number: 2, title: "Compare M4 laptop prices",
                                           detail: "Step 3 · Opening the bestbuy.com listing", workspace: "Ledger App",
                                           open: {})]
        input.skillNames = ["csv-tools"]
        let catalog = PaletteLiveCatalog.build(input, actions: PaletteActions())
        let agent = catalog.items.first { $0.group == .agents }
        #expect(agent?.title == "Compare M4 laptop prices")
        #expect(agent?.shortcut == "⌘2")
        #expect(agent?.subtitle == "Ledger App · Step 3 · Opening the bestbuy.com listing")
        #expect(agent?.isEnabled == true)
        #expect(catalog.items.contains { $0.group == .skills && $0.title == "csv-tools" })
        #expect(PaletteGroupKind.agents.label == "Agents")
        #expect(PaletteGroupKind.skills.label == "Skills")
        #expect(PaletteSearch.defaultOrder(busy: false).first == .agents)
    }
}
#endif
