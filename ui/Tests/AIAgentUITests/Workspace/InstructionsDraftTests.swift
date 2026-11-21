#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

// A project's instructions draft belongs to that project. The page used to keep one draft for
// whichever project it showed and reset it only when the saved version changed, so opening
// project B after editing project A (or with A and B both at version 1) showed A's text in B's
// editor, and Save wrote it into B.

@Suite("Project instructions drafts")
@MainActor
struct InstructionsDraftTests {
    private func saved(_ text: String, _ version: Int) -> ProjectInstructionsWire {
        ProjectInstructionsWire(text: text, version: version, savedMs: 1_000 * version)
    }

    @Test func aDraftNeverCrossesToAnotherProject() {
        var book = InstructionsDraftBook()
        book.edit("ledger-app", text: "Answer in British English.", saved: nil)
        #expect(book.text(for: "thesis", saved: nil) == "")
        #expect(book.text(for: "ledger-app", saved: nil) == "Answer in British English.")
    }

    @Test func twoProjectsAtTheSameVersionEachShowTheirOwnInstructions() {
        let book = InstructionsDraftBook()
        #expect(book.text(for: "ledger-app", saved: saved("Cite sources.", 1)) == "Cite sources.")
        #expect(book.text(for: "thesis", saved: saved("Use APA style.", 1)) == "Use APA style.")
    }

    @Test func anUnsavedDraftWaitsWithItsOwnProject() {
        var book = InstructionsDraftBook()
        book.edit("ledger-app", text: "Cite sources. Never touch vendor/.", saved: saved("Cite sources.", 1))
        #expect(book.text(for: "thesis", saved: saved("Use APA style.", 1)) == "Use APA style.")
        #expect(book.text(for: "ledger-app", saved: saved("Cite sources.", 1)) == "Cite sources. Never touch vendor/.")
        #expect(book.hasUnsaved("ledger-app"))
        #expect(!book.hasUnsaved("thesis"))
    }

    @Test func savingOrTypingBackToTheSavedTextLeavesNoDraft() {
        var book = InstructionsDraftBook()
        book.edit("ledger-app", text: "Cite sources!", saved: saved("Cite sources.", 1))
        book.edit("ledger-app", text: "Cite sources.", saved: saved("Cite sources.", 1))
        #expect(!book.hasUnsaved("ledger-app"))
        book.edit("ledger-app", text: "Cite sources!", saved: saved("Cite sources.", 1))
        let startedSave = book.beginSave("ledger-app", text: "Cite sources!")
        #expect(startedSave)
        book.finishSave("ledger-app", saved: saved("Cite sources!", 2), succeeded: true)
        #expect(!book.hasUnsaved("ledger-app"))
        #expect(book.text(for: "ledger-app", saved: saved("Cite sources!", 2)) == "Cite sources!")
    }

    @Test func typingWhileSavingSurvivesTheReplyAndASecondSaveWaits() {
        var book = InstructionsDraftBook()
        let original = saved("Original", 1), committed = saved("First edit", 2)
        book.edit("p", text: committed.text, saved: original)
        let startedSave = book.beginSave("p", text: committed.text)
        #expect(startedSave)
        let startedAgain = book.beginSave("p", text: committed.text)
        #expect(!startedAgain)
        book.edit("p", text: original.text, saved: original)
        #expect(book.text(for: "p", saved: committed) == original.text)
        book.finishSave("p", saved: committed, succeeded: true)
        #expect(book.hasUnsaved("p"))
        #expect(book.text(for: "p", saved: committed) == original.text)
        #expect(!book.isSaving("p"))
    }

    @Test func failedSaveKeepsTheDraftAndAllowsRetry() {
        var book = InstructionsDraftBook()
        book.edit("p", text: "Keep me", saved: nil)
        let startedSave = book.beginSave("p", text: "Keep me")
        #expect(startedSave)
        book.finishSave("p", saved: nil, succeeded: false)
        #expect(book.text(for: "p", saved: nil) == "Keep me")
        let startedRetry = book.beginSave("p", text: "Keep me")
        #expect(startedRetry)
    }

    @Test func aNewerSavedVersionReplacesADraftStartedOnAnOlderOne() {
        var book = InstructionsDraftBook()
        book.edit("ledger-app", text: "Draft on v1", saved: saved("Cite sources.", 1))
        // Saved from another window meanwhile: the editor shows what's saved now.
        #expect(book.text(for: "ledger-app", saved: saved("Cite sources and dates.", 2)) == "Cite sources and dates.")
    }

    @Test func thePageIsKeyedByItsProjectAndUsesTheBook() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../AIAgentUI/Workspace")
        let rootView = try String(contentsOf: root.appendingPathComponent("Views/WorkspaceRootView.swift").standardized, encoding: .utf8)
        #expect(rootView.contains("ProjectPageView(env: env, projectID: id).id(id)"))
        let page = try String(contentsOf: root.appendingPathComponent("Views/ProjectPageView.swift").standardized, encoding: .utf8)
        #expect(page.contains("env.instructionDrafts.text(for: projectID"))
        #expect(!page.contains("loadedVersion"))
    }
}
#endif
