#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Run inspector")
@MainActor
struct RunInspectorTests {
    @Test func everyPanelKindHasTitleIconAndEmptyCopy() {
        for kind in ["timeline", "terminal", "diff", "sources", "document", "notes", "table", "chart", "checklist", "screen"] {
            let copy = PanelCopy.of(kind)
            #expect(!copy.title.isEmpty, "\(kind)")
            #expect(!copy.symbol.isEmpty, "\(kind)")
            #expect(!copy.empty.isEmpty, "\(kind)")
        }
        #expect(PanelCopy.of("diff").title == "Changes")
        #expect(PanelCopy.of("screen").title == "Live Screen")
        #expect(PanelCopy.of("sources").empty == "Sources appear when the agent reads pages.")
        #expect(PanelCopy.of("mystery").title == "Panel")
    }

    /// `run.rewind` of an ended run starts it again (runs protocol §2.7), so an ended run's
    /// checkpoints offer Rewind too: that's when an owner most wants to go back.
    @Test func rewindOnEveryCheckpointLiveOrEnded() {
        let checkpoint = RunTimelineItem.checkpoint(id: "ckpt-1", label: "After files", step: 2)
        let tool = RunTimelineItem.tool(id: "e1", name: "shell", status: "success", summary: "")
        #expect(RunTimelineRow.canRewind(checkpoint, runIsLive: true))
        #expect(RunTimelineRow.canRewind(checkpoint, runIsLive: false))
        #expect(!RunTimelineRow.canRewind(tool, runIsLive: true))
    }

    @Test func terminalShowsShellToolsOnly() {
        let items: [RunTimelineItem] = [
            .tool(id: "e1", name: "shell", status: "success", summary: "pytest -q"),
            .tool(id: "e2", name: "browse_web", status: "success", summary: "apple.com"),
            .you(id: "e3", text: "hi", how: "next_step"),
        ]
        #expect(RunTerminalPanel.lines(items).map(\.summary) == ["pytest -q"])
    }

    @Test func layoutIntentTitles() {
        #expect(InspectorCopy.intentTitle("code") == "Code Layout")
        #expect(InspectorCopy.intentTitle("computer") == "Computer Use Layout")
        #expect(InspectorCopy.intentTitle("chat") == "Chat Layout")
    }

    @Test func inspectorRendersEachIntent() throws {
        let store = RunFixtures.demoStore()
        let entry = try #require(store.entry("run-demo-1"))
        let tools: [String: [String]] = ["code": ["shell"], "research": ["browse_web"], "document": ["read_document"],
                                         "data": ["csv_table"], "computer": ["computer_use"], "chat": []]
        for (intent, names) in tools {
            let layout = LocalLayoutProvider()
            layout.observe(runID: entry.id, toolNames: names)
            #expect(layout.layout(for: entry.id).intent == intent)
            let shots = WorkspaceRender.allModes(
                RunInspectorView(entry: entry, layout: layout, actions: RunInspectorActions())
                    .frame(width: 400, height: 640),
                name: "inspector-\(intent)")
            let light = try #require(shots.light, "\(intent)")
            let dark = try #require(shots.dark, "\(intent)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(intent)")
        }
    }
}
#endif
