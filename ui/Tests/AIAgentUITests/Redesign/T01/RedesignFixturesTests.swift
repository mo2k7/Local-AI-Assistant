import Foundation
import Testing
@testable import AIAgentApp

@Suite("T01 fixtures and models")
struct RedesignFixturesTests {
    @Test func tidyDownloadsHas48PlannedFiles() {
        #expect(RedesignFixtures.tidyDownloadsOperations(.succeeded).count == 48)
        #expect(RedesignFixtures.tidyDownloadsOperations(.partlySucceeded).count == 48)
        #expect(RedesignFixtures.tidyDownloadsOperations(.failed).count == 12)
        #expect(RedesignFixtures.tidyDownloadsOperations(.stoppedByYou).count == 29)
        let ids = RedesignFixtures.tidyDownloadsOperations(.succeeded).map(\.id)
        #expect(Set(ids).count == 48)
        #expect(ids == RedesignFixtures.tidyDownloadsOperations(.succeeded).map(\.id))   // deterministic
    }

    @Test func everyOutcomeBuildsAReceipt() {
        for outcome in TaskOutcome.allCases {
            let receipt = RedesignFixtures.tidyDownloadsReceipt(outcome)
            #expect(receipt.outcome == outcome)
            #expect(!receipt.sentence.isEmpty)
            #expect(RedesignFixtures.tidyDownloadsSteps(outcome).count == 6)
        }
        #expect(RedesignFixtures.tidyDownloadsReceipt(.succeeded).commands.count == 4)
        #expect(RedesignFixtures.tidyDownloadsReceipt(.undone).commands.count == 5)
        #expect(RedesignFixtures.tidyDownloadsReceipt(.failed).approvals.count == 1)
    }

    @Test func notesAndSyllabusMatchThePrototypeData() {
        #expect(RedesignFixtures.notes.count == 8)
        #expect(RedesignFixtures.notes.filter(\.pinned).map(\.id) == ["n1", "n2"])
        #expect(Set(RedesignFixtures.notes.map(\.group)).isSubset(of: Set(RedesignFixtures.noteGroups)))
        #expect(RedesignFixtures.notes.allSatisfy { RedesignFixtures.noteSourceTasks[$0.fromTaskID!] != nil })
        if case .flashcards(let cards)? = RedesignFixtures.notes[1].blocks.first { #expect(cards.count == 8) } else { Issue.record("n2 cards") }

        let doc = RedesignFixtures.phys210Syllabus
        #expect(doc.pageCount == 6)
        #expect(doc.questions.count == 4)
        let ids = Set(doc.pages.flatMap { $0 }.map(\.id))
        for question in doc.questions {
            for case .citation(let citation) in question.answer {
                #expect(ids.contains(citation.passageID))
                #expect(doc.pages[citation.page - 1].contains { $0.id == citation.passageID })
            }
        }
        #expect(doc.editPassageIDs.allSatisfy(ids.contains))
    }

    @Test func approvalFixturesFollowTheHostRules() {
        #expect(RedesignFixtures.approvals.count == 11)
        for request in RedesignFixtures.approvals.values {
            #expect(request.deadline == nil)
            if request.risk == .high { #expect(request.requiresOwnerAuth) }
        }
    }

    @Test func modelsRoundTripThroughJSON() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.partlySucceeded)
        #expect(try decoder.decode(TaskReceipt.self, from: encoder.encode(receipt)) == receipt)
        let notes = RedesignFixtures.notes
        #expect(try decoder.decode([NoteItem].self, from: encoder.encode(notes)) == notes)
        let request = RedesignFixtures.approvals["sudo"]!
        #expect(try decoder.decode(ApprovalRequest.self, from: encoder.encode(request)) == request)
        let quote = NoteBlock.quote("q", source: "s"), list = NoteBlock.checklist([NoteChecklistItem(text: "a", done: true)])
        #expect(try decoder.decode([NoteBlock].self, from: encoder.encode([quote, list])) == [quote, list])
        let rule = RedesignFixtures.alwaysAllowRules[0]
        #expect(try decoder.decode(AlwaysAllowRule.self, from: encoder.encode(rule)) == rule)
        #expect(try decoder.decode(NeedsAccess.self, from: encoder.encode(NeedsAccess.folder("~/x"))) == .folder("~/x"))
    }
}
