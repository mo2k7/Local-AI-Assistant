import Foundation
import Testing
@testable import AIAgentApp

@Suite("T01 Journal")
@MainActor
struct JournalTests {
    let task = RedesignFixtures.tidyDownloadsTaskID

    private func ops(_ outcome: TaskOutcome) -> [FileOperation] {
        RedesignFixtures.tidyDownloadsOperations(outcome)
    }

    @Test func appendIsAppendOnlyAndIgnoresResentOperations() {
        let journal = Journal(undoBackend: InMemoryUndoBackend())
        let all = ops(.succeeded)
        journal.append(Array(all.prefix(10)), toTask: task)
        var resent = all[0]
        resent.status = .skipped                    // a re-sent op must not rewrite history
        journal.append([resent] + Array(all.dropFirst(10)), toTask: task)
        #expect(journal.operations(for: task).count == 48)
        #expect(journal.operations(for: task)[0].status == .done)
        #expect(journal.operations(for: task).map(\.id) == all.map(\.id))
        #expect(journal.taskIDs == [task])
    }

    @Test func unavailableBackendNeverClaimsSuccess() async {
        let journal = Journal(undoBackend: UnavailableUndoBackend())
        let all = ops(.succeeded)
        journal.append(all, toTask: task)
        let done = all[0]
        #expect(await journal.check([done], inTask: task).answers[done.id] == .cantUndo(reason: "Undo isn’t available from the app yet."))
        let results = await journal.undo([done], inTask: task)
        #expect(results == [UndoResult(operationID: done.id, outcome: .cantUndo(reason: "Undo isn’t available from the app yet."))])
        #expect(journal.operations(for: task)[0].status == .done)   // nothing changed
    }

    @Test func undoEligibilityFollowsStatusThenBackend() async {
        let all = ops(.partlySucceeded)
        let backend = InMemoryUndoBackend()
        let journal = Journal(undoBackend: backend)
        journal.append(all, toTask: task)

        let done = all.first { $0.status == .done }!
        let skipped = all.first { $0.status == .skipped }!
        let kept = all.first { $0.status == .kept }!
        let moved = all.first { $0.status == .cantUndo }!

        #expect(await journal.check([done], inTask: task).answers[done.id] == .canUndo)
        #expect(await journal.check([skipped], inTask: task).answers[skipped.id] == .cantUndo(reason: Journal.nothingChangedReason))
        #expect(await journal.check([kept], inTask: task).answers[kept.id] == .cantUndo(reason: Journal.nothingChangedReason))
        #expect(await journal.check([moved], inTask: task).answers[moved.id] == .cantUndo(reason: "Can't undo: you moved it after this task"))

        backend.moved = [done.id]                   // the backend says the file moved since
        #expect(await journal.check([done], inTask: task).answers[done.id] == .cantUndo(reason: InMemoryUndoBackend.movedReason))
    }

    @Test func undoReturnsPerOperationResultsInOrderAndUpdatesTheReadModel() async {
        let all = ops(.succeeded)
        let backend = InMemoryUndoBackend()
        let journal = Journal(undoBackend: backend)
        journal.append(all, toTask: task)

        let moved = all.first { $0.status == .cantUndo }!
        let first = all[0], second = all[1]
        let results = await journal.undo([first, moved, second], inTask: task)

        #expect(results.map(\.operationID) == [first.id, moved.id, second.id])
        #expect(results[0].outcome == .undone)
        #expect(results[1].outcome == .cantUndo(reason: "Can't undo: you moved it after this task"))
        #expect(results[2].outcome == .undone)
        #expect(backend.undoCalls == [[first.id, second.id]])   // only .done ops reach the backend

        let after = journal.operations(for: task)
        #expect(after[0].status == .undone && after[1].status == .undone)
        // A second undo of the same (stale) value is refused locally.
        #expect(await journal.undo([first], inTask: task) == [UndoResult(operationID: first.id, outcome: .cantUndo(reason: Journal.alreadyUndoneReason))])
        #expect(backend.undoCalls.count == 1)
    }

    @Test func undoAllOfTheFixtureLeavesOnlyTheMovedFile() async {
        let all = ops(.succeeded)
        let journal = Journal(undoBackend: InMemoryUndoBackend())
        journal.append(all, toTask: task)
        _ = await journal.undo(all, inTask: task)
        let after = journal.operations(for: task)
        #expect(after.filter { $0.status == .undone }.count == 47)
        #expect(after.filter { $0.status == .cantUndo }.count == 1)

        let facts = ReceiptFacts(operations: after, plannedChangeCount: 48, undoneAt: RedesignFixtures.today(10, 51), createdNoteCount: 1)
        #expect(RedesignFixtures.tidyDownloadsBuilder.sentence(for: facts)
            == "You undid this task at 10:51. 47 of 48 changes are reversed; 1 file had moved since. The note stays.")
    }
}
