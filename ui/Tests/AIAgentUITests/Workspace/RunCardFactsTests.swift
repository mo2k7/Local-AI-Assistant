import Testing
@testable import AIAgentApp

@Suite("Run card facts")
@MainActor
struct RunCardFactsTests {
    private let start = RunFixtures.baseMs

    @Test func workingRun() {
        let facts = RunCardFacts.make(RunFixtures.snapshot(0), nowMs: start + 312_000)
        #expect(facts.title == "Fix failing invoice tests")
        #expect(facts.stateTitle == "Working")
        #expect(facts.stepLine == "Step 5 · Running pytest tests/invoices")
        #expect(facts.elapsed == "5m 12s")
        #expect(facts.tokens == "18.4k tok")
        #expect(facts.cost == "$0.21")
        #expect(facts.files == "3 files")
        #expect(facts.showsActions)
        #expect(facts.strip == RunCardFacts.Strip(count: 5, live: true))
        #expect(facts.chips == [RunCardFacts.Chip(kind: .pin, text: "Don’t touch migrations")])
        #expect(facts.accessibilityLabel == "Fix failing invoice tests, Working")
    }

    @Test func needsApprovalPutsApprovalChipFirst() {
        let facts = RunCardFacts.make(RunFixtures.snapshot(3), nowMs: start + 999_999)
        #expect(facts.chips.first == RunCardFacts.Chip(kind: .approval, text: "1 approval waiting"))
        #expect(facts.stepLine == "Approve moving 48 files")
        #expect(facts.showsActions)
    }

    @Test func needsAnswerShowsQuestionChip() {
        let facts = RunCardFacts.make(RunFixtures.snapshot(2), nowMs: start + 999_999)
        #expect(facts.chips.first == RunCardFacts.Chip(kind: .question, text: "Question"))
    }

    @Test func doneRunHasNoActions() {
        let facts = RunCardFacts.make(RunFixtures.snapshot(7), nowMs: start + 99_999_999)
        #expect(!facts.showsActions)
        #expect(facts.stepLine == "Finished · 4 files changed")
        #expect(facts.elapsed == "6m 40s")
        #expect(facts.strip.live == false)
    }

    @Test func failedRunShowsWhy() {
        var snapshot = RunFixtures.snapshot(8)
        snapshot.error = "pip couldn’t find numpy==3.0"
        let facts = RunCardFacts.make(snapshot, nowMs: start)
        #expect(facts.stepLine == "Failed · pip couldn’t find numpy==3.0")
    }

    @Test func formats() {
        #expect(RunCardFacts.tokens(940) == "940 tok")
        #expect(RunCardFacts.tokens(1_340_000) == "1.3M tok")
        #expect(RunCardFacts.elapsed(ms: 42_000) == "42s")
        #expect(RunCardFacts.elapsed(ms: 314_000) == "5m 14s")
        #expect(RunCardFacts.elapsed(ms: 3_720_000) == "1h 02m")
        #expect(RunCardFacts.elapsed(ms: -5) == "0s")
        #expect(RunCardFacts.files(1) == "1 file")
    }

    @Test func pendingAndCompletedPauseAreVisibleOnTheCardAndTheComposer() {
        var snapshot = RunFixtures.snapshot(0)
        snapshot.reason = RunCardActions.pausingReason
        #expect(RunCardFacts.stepLine(snapshot) == "Pauses after this step · Running pytest tests/invoices")
        #expect(RunPresentation.targetInfo(snapshot).stepLabel == "Pauses after this step")
        snapshot.state = .paused
        snapshot.reason = "Paused after step 5"
        #expect(RunCardFacts.stepLine(snapshot) == "Paused after step 5")
        #expect(RunPresentation.targetInfo(snapshot).stepLabel == "Paused after step 5")
        snapshot.reason = ""
        #expect(RunCardFacts.stepLine(snapshot) == "Paused")
    }

    @Test func queuedRunHasEmptyStrip() {
        let facts = RunCardFacts.make(RunFixtures.snapshot(6), nowMs: start)
        #expect(facts.strip == RunCardFacts.Strip(count: 0, live: false))
    }

    @Test func stripCapsAtTwelve() {
        var snapshot = RunFixtures.snapshot(0)
        snapshot.stepIndex = 40
        #expect(RunCardFacts.make(snapshot, nowMs: start).strip.count == 12)
    }
}
