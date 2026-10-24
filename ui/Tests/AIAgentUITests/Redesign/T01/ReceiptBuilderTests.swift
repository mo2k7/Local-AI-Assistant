import Foundation
import Testing
@testable import AIAgentApp

// Exact sentences from contracts/models.md and reference/Receipt.copy.md.

@Suite("T01 ReceiptBuilder")
struct ReceiptBuilderTests {
    let builder = RedesignFixtures.tidyDownloadsBuilder

    private func sentence(_ outcome: TaskOutcome) -> String {
        builder.sentence(for: RedesignFixtures.tidyDownloadsFacts(outcome))
    }

    @Test func succeededSentence() {
        #expect(sentence(.succeeded)
            == "Moved 41 files into 4 folders, renamed 6 and moved 1 installer to the Trash. Saved the sorting rules as a note.")
        #expect(builder.outcome(for: RedesignFixtures.tidyDownloadsFacts(.succeeded)) == .succeeded)
    }

    @Test func partlySucceededSentence() {
        #expect(sentence(.partlySucceeded)
            == "Moved 38 files into 4 folders and renamed 6. Skipped 3 files and kept 1 installer.")
        #expect(builder.outcome(for: RedesignFixtures.tidyDownloadsFacts(.partlySucceeded)) == .partlySucceeded)
    }

    @Test func failedSentence() {
        #expect(sentence(.failed)
            == "Moved 12 invoices, then lost access to ~/Pictures at step 4. The other 36 files weren’t touched.")
        #expect(builder.outcome(for: RedesignFixtures.tidyDownloadsFacts(.failed)) == .failed)
    }

    @Test func stoppedByYouSentence() {
        #expect(sentence(.stoppedByYou) == "You stopped at step 4. Moved 29 files; the other 19 weren’t touched.")
        #expect(builder.outcome(for: RedesignFixtures.tidyDownloadsFacts(.stoppedByYou)) == .stoppedByYou)
    }

    @Test func undoneSentence() {
        #expect(sentence(.undone)
            == "You undid this task at 10:51. 47 of 48 changes are reversed; 1 file had moved since. The note stays.")
        #expect(builder.outcome(for: RedesignFixtures.tidyDownloadsFacts(.undone)) == .undone)
    }

    @Test func undoneJustNow() {
        var facts = RedesignFixtures.tidyDownloadsFacts(.undone)
        facts.undoneAt = RedesignFixtures.tidyDownloadsNow.addingTimeInterval(-20)
        #expect(builder.sentence(for: facts).hasPrefix("You undid this task just now. "))
    }

    @Test func receiptCarriesOutcomeSentenceAndOperations() {
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.partlySucceeded)
        #expect(receipt.outcome == .partlySucceeded)
        #expect(receipt.sentence == sentence(.partlySucceeded))
        #expect(receipt.operations.count == 48)
        #expect(receipt.problems.count == 2)
    }

    /// Same grammar for a different task: other counts, singular forms, copies, a single
    /// folder, no note, and a plural-named folder becoming the noun.
    @Test func genericGrammarWithDifferentCounts() {
        func op(_ kind: FileOperation.Kind, _ src: String, _ dest: String, _ status: FileOperation.Status = .done) -> FileOperation {
            FileOperation(id: UUID(), kind: kind, source: src, destination: dest, inode: 1, mtime: Date(timeIntervalSince1970: 0), status: status, note: nil)
        }
        let one = ReceiptFacts(operations: [op(.move, "~/Desktop/a.txt", "~/Archive/2026/a.txt")], plannedChangeCount: 1)
        #expect(builder.sentence(for: one) == "Moved 1 file into 1 folder.")

        let mixed = ReceiptFacts(operations: [
            op(.move, "~/Desktop/a.pdf", "~/Documents/Receipts/a.pdf"),
            op(.move, "~/Desktop/b.pdf", "~/Documents/Receipts/b.pdf"),
            op(.rename, "~/Desktop/c.txt", "~/Desktop/C.txt"),
            op(.copy, "~/Desktop/d.png", "~/Pictures/2026/d.png"),
            op(.trash, "~/Desktop/e.zip", "~/.Trash/e.zip"),
            op(.trash, "~/Desktop/f.zip", "~/.Trash/f.zip"),
        ], plannedChangeCount: 6, createdNoteCount: 2)
        #expect(builder.sentence(for: mixed)
            == "Moved 2 receipts into 1 folder, renamed 1, copied 1 file and moved 2 files to the Trash. Saved 2 notes.")

        let partial = ReceiptFacts(operations: [
            op(.move, "~/Downloads/a.dmg", "~/Installers/a.dmg"),
            op(.move, "~/Downloads/b.dmg", "~/Installers/b.dmg"),
            op(.move, "~/Downloads/c.pdf", "~/Docs/x/c.pdf", .skipped),
        ], plannedChangeCount: 3)
        #expect(builder.sentence(for: partial) == "Moved 2 installers into 1 folder. Skipped 1 file.")

        let failed = ReceiptFacts(operations: [
            op(.move, "~/a/1.png", "~/b/one/1.png"), op(.move, "~/a/2.png", "~/b/two/2.png"),
        ], plannedChangeCount: 3, failure: .stepFailed(step: 2))
        #expect(builder.sentence(for: failed) == "Moved 2 files, then step 2 failed. The other file wasn’t touched.")

        let stoppedEarly = ReceiptFacts(operations: [], plannedChangeCount: 5, stoppedAtStep: 1)
        #expect(builder.sentence(for: stoppedEarly) == "You stopped at step 1. Nothing was changed.")

        let undoneOne = ReceiptFacts(operations: [op(.rename, "~/a", "~/b", .undone)], plannedChangeCount: 1,
                                     undoneAt: RedesignFixtures.date(2026, 10, 19, 8, 0))
        #expect(builder.sentence(for: undoneOne) == "You undid this task on 19 Oct. 1 of 1 change is reversed.")
    }

    @Test func listsAreEnglishWithoutSerialComma() {
        let german = ReceiptBuilder(now: Date(), calendar: RedesignFixtures.calendar, locale: Locale(identifier: "de_DE"))
        #expect(german.clauseList(["a", "b", "c"]) == "a, b and c")
    }

    @Test func sentenceNeverUsesNoteTitles() {
        // No subject phrase → generic wording; the created item's own name never appears.
        var facts = RedesignFixtures.tidyDownloadsFacts(.succeeded)
        facts.savedNoteSubject = nil
        #expect(builder.sentence(for: facts).hasSuffix(" Saved 1 note."))
        #expect(!builder.sentence(for: facts).contains("Downloads sorting rules"))
    }
}
