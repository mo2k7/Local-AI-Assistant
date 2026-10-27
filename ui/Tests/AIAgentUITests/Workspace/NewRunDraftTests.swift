#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("New run draft")
@MainActor
struct NewRunDraftTests {
    @Test func blankTaskInvalid() {
        #expect(NewRunDraft(task: "  \n").validate() == "Describe the task.")
    }

    @Test func taskOver20000Invalid() {
        #expect(NewRunDraft(task: String(repeating: "a", count: 20_001)).validate() == "Keep the task under 20,000 characters.")
    }

    @Test func moreThan16SkillsInvalid() {
        var draft = NewRunDraft(task: "Do it")
        draft.skills = (1...17).map { "skill-\($0)" }
        #expect(draft.validate() == "Pick at most 16 skills.")
    }

    @Test func validDraftHasNoError() {
        #expect(NewRunDraft(task: "Find the CSV bug").validate() == nil)
    }

    @Test func specCarriesWorkspaceModeSkillsAndBudget() {
        var draft = NewRunDraft(task: "  Find the CSV bug ")
        draft.skills = ["python-testing", "csv-tools"]
        draft.maxTokens = 200_000
        draft.maxMinutes = 20
        draft.maxCostUSD = 1
        draft.mode = .plan
        draft.deepThink = true
        draft.skillMode = "code"
        let spec = draft.spec(workspaceID: "ledger-app")
        #expect(spec.task == "Find the CSV bug")
        #expect(spec.workspaceID == "ledger-app")
        #expect(spec.mode == .plan)
        #expect(spec.skills == ["python-testing", "csv-tools"])
        #expect(spec.budget == RunBudget(maxTokens: 200_000, maxSeconds: 1_200, maxCostUSD: 1))
        #expect(spec.deepThink)
        #expect(spec.skillMode == "code")
    }

    @Test func emptyBudgetMeansNoCaps() {
        #expect(NewRunDraft(task: "x").spec(workspaceID: "general").budget == RunBudget())
    }

    @Test func bestOfClampedTo1Through4() {
        var draft = NewRunDraft(task: "x")
        draft.bestOf = 9
        #expect(draft.bestOf == 4)
        draft.bestOf = 0
        #expect(draft.bestOf == 1)
    }

    @Test func sheetRenders() throws {
        var draft = NewRunDraft(task: "Find why the CSV import drops rows with commas in quotes")
        draft.skills = ["csv-tools"]
        let shots = WorkspaceRender.allModes(
            NewRunSheet(draft: .constant(draft), workspaceName: "Ledger app", availableSkills: ["csv-tools", "python-testing"],
                        bestOfAvailable: false, onCancel: {}, onStart: { _ in }),
            name: "new-run-sheet")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
