import Foundation
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct SkillsLibraryModelTests {
    @Test func groupsGlobalThenProjects() async {
        let transport = FakeSkillsInboxTransport()
        transport.skills = [
            .sample(key: "project:1:zeta", name: "zeta", scope: "project", rootLabel: "chem-lab",
                    status: "needs_review"),
            .sample(key: "global:beta", name: "beta"),
            .sample(key: "project:2:alpha", name: "alpha", scope: "project", rootLabel: "app"),
            .sample(key: "global:alpha", name: "alpha"),
        ]
        let model = SkillsLibraryModel(transport: transport)
        await model.reload()
        #expect(model.sections.map(\.title) == ["Global", "app", "chem-lab"])
        #expect(model.sections[0].skills.map(\.name) == ["alpha", "beta"])
        #expect(model.needsReviewCount == 1)
    }

    @Test func statusChipsMatchStatus() {
        #expect(SkillsLibraryModel.statusLabel("enabled") == "Enabled")
        #expect(SkillsLibraryModel.statusLabel("disabled") == "Off")
        #expect(SkillsLibraryModel.statusLabel("needs_review") == "Needs Review")
        #expect(SkillsLibraryModel.statusLabel("denied") == "Denied")
        #expect(SkillsLibraryModel.statusLabel("invalid") == "Problem")
        #expect(SkillsLibraryModel.modesLabel([]) == "All modes")
        #expect(SkillsLibraryModel.modesLabel(["code", "research"]) == "Code · Research")
        #expect(SkillsLibraryModel.canToggle(.sample(key: "k", name: "n", status: "needs_review")) == false)
        #expect(SkillsLibraryModel.canToggle(.sample(key: "k", name: "n", status: "disabled")))
    }

    @Test func toggleIsOptimisticAndRevertsOnError() async {
        let transport = FakeSkillsInboxTransport()
        transport.skills = [.sample(key: "global:alpha", name: "alpha")]
        let model = SkillsLibraryModel(transport: transport)
        await model.reload()
        await model.setEnabled(key: "global:alpha", enabled: false)
        #expect(model.skills.first?.status == "disabled" && model.errorMessage == nil)
        transport.failNextToggle = true
        await model.setEnabled(key: "global:alpha", enabled: true)
        #expect(model.skills.first?.enabled == false)
        #expect(model.errorMessage == "The skill library is busy.")
    }

    @Test func approveSendsTheReviewedHash() async {
        let transport = FakeSkillsInboxTransport()
        transport.skills = [.sample(key: "project:1:titrate", name: "titrate", scope: "project",
                                    rootLabel: "chem-lab", status: "needs_review")]
        transport.review = SkillReviewWire(
            key: "project:1:titrate", name: "titrate", contentHash: "h1",
            skillMD: "---\nname: titrate\n---\n",
            files: [SkillFileWire(path: "SKILL.md", text: "---", shown: true, note: nil)],
            approvable: true, problem: nil)
        let model = SkillsLibraryModel(transport: transport)
        await model.reload()
        await model.openReview(key: "project:1:titrate")
        #expect(model.review?.contentHash == "h1")
        await model.decideReview(approve: true)
        #expect(transport.calls.contains("skill.decide project:1:titrate h1 true"))
        #expect(model.review == nil && model.skills.first?.status == "enabled")
    }

    @Test func unapprovableReviewCantBeApproved() async {
        let transport = FakeSkillsInboxTransport()
        transport.review = SkillReviewWire(key: "k", name: "n", contentHash: "h", skillMD: "",
                                           files: [], approvable: false,
                                           problem: "logo.png can't be shown, so this skill can't be approved.")
        let model = SkillsLibraryModel(transport: transport)
        await model.openReview(key: "k")
        await model.decideReview(approve: true)
        #expect(!transport.calls.contains { $0.hasPrefix("skill.decide") })
        await model.decideReview(approve: false)
        #expect(transport.calls.contains("skill.decide k h false"))
    }

    @Test func importPreviewThenConfirm() async {
        let transport = FakeSkillsInboxTransport()
        transport.preview = SkillImportPreviewWire(
            stagingID: "stage-1", name: "pdf", description: "PDFs.", modes: [],
            source: "github:o/r/pdf@abc", files: [], skillMD: "---", replaces: true,
            approvable: true, problem: nil)
        let model = SkillsLibraryModel(transport: transport)
        await model.preview(githubURL: " https://github.com/o/r/tree/main/pdf ")
        #expect(transport.calls.last == "skill.import_preview github https://github.com/o/r/tree/main/pdf")
        #expect(model.importPreview?.replaces == true)
        let added = await model.confirmImport(replace: true)
        #expect(added && model.importPreview == nil)
        #expect(transport.calls.contains("skill.import_confirm stage-1 true"))
        #expect(transport.calls.last == "skill.list")
    }

    @Test func badLinkShowsTheBackendMessage() async {
        let model = SkillsLibraryModel(transport: FakeSkillsInboxTransport())
        await model.preview(githubURL: "https://gitlab.com/x")
        #expect(model.importPreview == nil && model.errorMessage == "Bad link.")
    }
}
