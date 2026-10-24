import Foundation
import Testing
@testable import AIAgentApp

@Suite("T10 Receipt model and undo")
@MainActor
struct ReceiptModelTests {
    private func model(_ outcome: TaskOutcome, backend: any UndoBackend,
                       capabilities: ReceiptCapabilities = .preview) -> ReceiptModel {
        ReceiptModel(receipt: RedesignFixtures.tidyDownloadsReceipt(outcome),
                     journal: Journal(undoBackend: backend),
                     capabilities: capabilities,
                     clock: .fixture)
    }

    @Test func liveBackendRowsReadCantUndoWithItsReason() async {
        let m = model(.succeeded, backend: UnavailableUndoBackend(), capabilities: .live)
        await m.refreshEligibility()
        #expect(m.undoable.isEmpty)
        #expect(m.sharedCantUndoReason == UnavailableUndoBackend.reason)
        let rows = m.groups.flatMap(\.rows).filter { $0.operation.status == .done }
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.trailing == .cantUndo(reason: UnavailableUndoBackend.reason) })
        #expect(m.groups.allSatisfy { !$0.showsGroupUndo })

        // Even a direct undo request changes nothing: the backend refuses.
        let before = m.receipt
        await m.undo(m.receipt.operations)
        #expect(m.receipt == before)
        #expect(m.receipt.outcome == .succeeded)
    }

    @Test func undoOneFileGoesThroughTheBackend() async throws {
        let backend = InMemoryUndoBackend()
        let m = model(.succeeded, backend: backend)
        await m.refreshEligibility()
        #expect(m.undoable.count == 47)
        let first = try #require(m.receipt.operations.first)
        await m.undo([first])
        #expect(backend.undoCalls == [[first.id]])
        #expect(m.receipt.operations.first?.status == .undone)
        #expect(m.undoable.count == 46)
        // Partly undone: the outcome and sentence stay as the builder wrote them.
        #expect(m.receipt.outcome == .succeeded)
        #expect(m.receipt.sentence == RedesignFixtures.tidyDownloadsReceipt(.succeeded).sentence)
        #expect(m.groups[0].meta == "12 moved · 1 undone")
    }

    @Test func undoAllRebuildsSentenceFromJournal() async {
        let backend = InMemoryUndoBackend()
        let m = model(.succeeded, backend: backend)
        var reported: TaskReceipt?
        m.onReceiptChanged = { reported = $0 }
        await m.refreshEligibility()
        m.isConfirmingUndoAll = true
        #expect(m.confirmTitle == "Undo 47 changes?")
        await m.undoAll()
        #expect(!m.isConfirmingUndoAll)
        #expect(m.receipt.outcome == .undone)
        #expect(m.receipt.sentence
            == "You undid this task just now. 47 of 48 changes are reversed; 1 file had moved since. The note stays.")
        // The sentence is the builder's, from the journal facts.
        let facts = ReceiptFacts(operations: m.receipt.operations, plannedChangeCount: 48,
                                 undoneAt: RedesignFixtures.tidyDownloadsNow, createdNoteCount: 1)
        #expect(m.receipt.sentence == ReceiptClock.fixture.builder.sentence(for: facts))
        #expect(m.whenLine == "Undone just now · 2m 14s")
        #expect(m.receipt.problems.last?.title == "1 change can’t be undone")
        #expect(m.receipt.problems.last?.text == "You moved Lab-report-draft.pdf after this task, so it stays where you put it.")
        #expect(m.createdDetail(m.receipt.created[0]) == "Kept when you undid the task")
        #expect(m.wayForward == .runAgain)
        #expect(reported == m.receipt)
    }

    @Test func movedFileIsRefusedByBackendAndStaysDone() async throws {
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        let target = try #require(receipt.operations.first)
        let backend = InMemoryUndoBackend(moved: [target.id])
        let m = model(.succeeded, backend: backend)
        await m.refreshEligibility()
        #expect(m.eligibility[target.id] == .cantUndo(reason: InMemoryUndoBackend.movedReason))
        await m.undo([target])
        #expect(m.receipt.operations.first?.status == .done)
    }

    @Test func whenLines() async {
        #expect(model(.succeeded, backend: InMemoryUndoBackend()).whenLine == "10:42 · 2m 14s")
        #expect(model(.undone, backend: InMemoryUndoBackend()).whenLine == "Undone 10:51 · 2m 14s")
        #expect(model(.failed, backend: InMemoryUndoBackend()).whenLine == "10:41 · 1m 02s")
    }

    @Test func tabsAndCounts() {
        let m = model(.succeeded, backend: InMemoryUndoBackend())
        #expect(m.tabs.map(\.title) == ["Changes", "Commands", "Approvals", "Created", "Usage"])
        #expect(m.tabs.map(\.count) == ["48", "4", "2", "1", nil])
        let failed = model(.failed, backend: InMemoryUndoBackend())
        #expect(failed.tabs.map(\.title) == ["Changes", "Commands", "Approvals", "Usage"])
        #expect(failed.tabs.map(\.count) == ["12", "3", "1", nil])
        failed.tab = .created
        #expect(failed.visibleTab == .changes)
    }

    @Test func wayForwardIsHandedOnAndConfirmed() {
        let m = model(.partlySucceeded, backend: InMemoryUndoBackend())
        var asked: ReceiptWayForward?
        m.perform(.retrySkipped(count: 3)) { asked = $0; return true }
        #expect(asked == .retrySkipped(count: 3))
        #expect(m.flash == "Retrying the 3 skipped files in a new run.")

        let n = model(.partlySucceeded, backend: InMemoryUndoBackend())
        n.perform(.retrySkipped(count: 3), with: nil)
        #expect(n.flash == nil)
        n.perform(.retrySkipped(count: 3)) { _ in false }
        #expect(n.flash == nil)
    }

    @Test func exportGoesThroughTheHandler() async {
        let m = model(.succeeded, backend: InMemoryUndoBackend())
        var got: (ReceiptShareKind, String)?
        await m.share(.exportMarkdown) { kind, text in
            got = (kind, text.suggestedName)
            return "Saved “Tidy Downloads receipt.md” to ~/Documents."
        }
        #expect(got?.0 == .exportMarkdown)
        #expect(got?.1 == "Tidy Downloads receipt")
        #expect(m.flash == "Saved “Tidy Downloads receipt.md” to ~/Documents.")

        let cancelled = model(.succeeded, backend: InMemoryUndoBackend())
        await cancelled.share(.exportPDF) { _, _ in nil }
        #expect(cancelled.flash == nil)
        await cancelled.share(.share, handler: nil)
        #expect(cancelled.flash == nil)
    }
}
