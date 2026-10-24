import Foundation
import Testing
@testable import AIAgentApp

// T04: reading the live wire shapes (`files propose` ToolCall, the "Apply file changes" card).

@Suite("Plan review parser (T04)")
struct PlanReviewParserTests {
    private let ops = PlanReviewFixtures.schoolPlan().ops

    @Test func proposalReadsEveryOpFromTheArguments() throws {
        let proposal = try #require(PlanReviewParser.proposal(from: PlanReviewFixtures.proposalToolCall(ops)))
        #expect(proposal.ops == ops)
        #expect(proposal.ops.count == 48)
    }

    @Test func planIDComesFromPlanReadyWhenTheResultIsCut() throws {
        // 48 diff lines are far past the backend's 1,200-character summary cut.
        let call = PlanReviewFixtures.proposalToolCall(ops)
        #expect(call.result?.count == 1200)
        #expect(try #require(PlanReviewParser.proposal(from: call)).planID == nil)
        #expect(try #require(PlanReviewParser.proposal(from: call, planID: "plan-0123456789ab")).planID
                == "plan-0123456789ab")
    }

    @Test func planIDIsReadFromAShortResult() throws {
        let call = PlanReviewFixtures.proposalToolCall(Array(ops.prefix(2)))
        #expect(try #require(PlanReviewParser.proposal(from: call)).planID == PlanReviewFixtures.planID)
    }

    @Test func onlyAFinishedProposeCallIsAPlan() {
        var call = PlanReviewFixtures.proposalToolCall(ops)
        call.status = .failed
        #expect(PlanReviewParser.proposal(from: call) == nil)
        let find = ToolCall(name: "files", arguments: ["action": "find", "query": "x"], status: .success)
        #expect(PlanReviewParser.proposal(from: find) == nil)
        let shell = ToolCall(name: "shell", arguments: ["action": "propose", "ops": []], status: .success)
        #expect(PlanReviewParser.proposal(from: shell) == nil)
    }

    @Test func aMoveWithoutDestinationIsRejected() {
        let call = ToolCall(name: "files", arguments: [
            "action": "propose", "ops": [["op": "move", "from": "/a/b.pdf"]],
        ], status: .success)
        #expect(PlanReviewParser.proposal(from: call) == nil)
    }

    @Test func applyDetailRoundTrips() throws {
        let detail = PlanReviewFixtures.diffLines(ops).joined(separator: "\n")
        #expect(try #require(PlanReviewParser.ops(fromApplyDetail: detail)) == ops)
    }

    @Test func applyDetailDecodesEscapes() throws {
        // The backend escapes format characters (`‮`) and JSON-quotes paths.
        let line = #"MOVE "/Users/mo/a \"b\" ‮ftx.pdf" → "/Users/mo/c.pdf" (conflict: overwrite)"#
        let op = try #require(PlanReviewParser.op(fromDiffLine: Substring(line)))
        #expect(op.kind == .move)
        #expect(op.source == "/Users/mo/a \"b\" \u{202E}ftx.pdf")
        #expect(op.destination == "/Users/mo/c.pdf")
        #expect(op.overwritePolicy == "overwrite")
        #expect(op.isHighRisk)
    }

    @Test func unreadableDetailIsNil() {
        #expect(PlanReviewParser.ops(fromApplyDetail: "") == nil)
        #expect(PlanReviewParser.ops(fromApplyDetail: "MOVE /a → /b") == nil)
        #expect(PlanReviewParser.ops(fromApplyDetail: #"DELETE "/a" → Somewhere"#) == nil)
        #expect(PlanReviewParser.ops(fromApplyDetail: #"MOVE "/a" → "/b" (conflict: maybe)"#) == nil)
        let good = PlanReviewFixtures.diffLines(ops).joined(separator: "\n")
        #expect(PlanReviewParser.ops(fromApplyDetail: good + "\nrm -rf /") == nil)
    }

    @Test func recognisesTheApplyCardOnly() {
        #expect(PlanReviewParser.isFilesApplyCard(PlanReviewFixtures.applyCardToolCall(ops)))
        var answered = PlanReviewFixtures.applyCardToolCall(ops)
        answered.status = .success
        #expect(!PlanReviewParser.isFilesApplyCard(answered))
        let shellCard = ToolCall(name: "shell", arguments: [
            "approval_id": "approval-1", "title": "Apply file changes", "detail": "x",
        ], status: .pending)
        #expect(!PlanReviewParser.isFilesApplyCard(shellCard))
        let otherTitle = ToolCall(name: "files", arguments: [
            "approval_id": "approval-1", "title": "Rename a file", "detail": "x",
        ], status: .pending)
        #expect(!PlanReviewParser.isFilesApplyCard(otherTitle))
    }

    @Test func cardMatchesProposalByKindAndName() {
        let card = PlanReviewParser.ops(fromApplyDetail: PlanReviewFixtures.diffLines(ops).joined(separator: "\n"))!
        #expect(PlanReviewParser.cardMatchesProposal(card, ops))
        #expect(!PlanReviewParser.cardMatchesProposal(Array(card.dropLast()), ops))
        var changed = card
        changed[0] = PlanReviewOp(kind: .delete, source: card[0].source, destination: nil)
        #expect(!PlanReviewParser.cardMatchesProposal(changed, ops))
        // Tilde paths in the proposal still match the backend's absolute ones by name.
        let tilde = [PlanReviewOp(kind: .move, source: "~/Documents/a.pdf", destination: "~/Documents/X/a.pdf")]
        let absolute = [PlanReviewOp(kind: .move, source: "/Users/mo/Documents/a.pdf",
                                     destination: "/Users/mo/Documents/X/a.pdf")]
        #expect(PlanReviewParser.cardMatchesProposal(absolute, tilde))
    }

    @Test func applyCountsAreReadFromTheResult() {
        let counts = PlanReviewApplyOutcome.parseCounts("**Operations Applied**\nApplied: 45 | Failed: 2 | Skipped: 1")
        #expect(counts == .init(applied: 45, failed: 2, skipped: 1))
        #expect(PlanReviewApplyOutcome.parseCounts("Done") == nil)
    }
}
