import Foundation
import Testing
@testable import AIAgentApp

// T04: grouping the plan into destinations, the tree, and display escaping.

@Suite("Plan review plan (T04)")
struct PlanReviewPlanTests {
    private let home = PlanReviewFixtures.home

    @Test func schoolPlanGroupsByCourseFolder() {
        let plan = PlanReviewPlan(ops: PlanReviewFixtures.schoolPlan().ops, home: home)
        #expect(plan.count == 48)
        #expect(plan.trashCount == 6)
        #expect(plan.count(.copy) == 2)
        #expect(plan.count(.rename) > 0)
        #expect(plan.groups.map(\.label) == [
            "CPSC 110 – Computation and Programming", "ECON 101 – Microeconomics", "ENGL 112 – University Writing",
            "MATH 221 – Linear Algebra", "PHYS 210 – Thermal Physics", "Trash",
        ])
        #expect(plan.groups.last?.isTrash == true)
        #expect(plan.groups.reduce(0) { $0 + $1.count } == 48)
        #expect(plan.sourceRootDisplay == "~/Documents/School")
        #expect(plan.sourceRootName == "School")
        #expect(plan.staysInsideSourceRoot)
        #expect(plan.isHighRisk)
        let lecture = plan.changes.first { $0.afterName == "Lecture 03 – First Law.pdf" }
        #expect(lecture?.category == .rename)
        #expect(lecture?.sub == "Lectures")
        #expect(lecture?.beforeDir == "")
        let recording = plan.changes.first { $0.afterName == "Lecture 06 – Recording.m4a" }
        #expect(recording?.category == .rename)
        #expect(recording?.beforeDir == "Untitled Folder")
    }

    @Test func withoutTrashThePlanIsMedium() {
        let plan = PlanReviewPlan(ops: PlanReviewFixtures.schoolPlan(includeTrash: false).ops, home: home)
        #expect(!plan.isHighRisk)
        #expect(plan.trashCount == 0)
        #expect(!plan.groups.contains { $0.isTrash })
    }

    @Test func overwriteIsHighRiskLikeTheBackend() {
        let plan = PlanReviewPlan(ops: [
            PlanReviewOp(kind: .move, source: "/Users/mo/a.pdf", destination: "/Users/mo/X/a.pdf",
                         overwritePolicy: "overwrite"),
        ], home: home)
        #expect(plan.isHighRisk)
        #expect(plan.overwriteCount == 1)
    }

    @Test func liveChangesHaveNoReason() {
        // STUB(T04) R4: the backend sends no per-op "why"; nothing is invented.
        let proposal = PlanReviewParser.proposal(from: PlanReviewFixtures.proposalToolCall(
            PlanReviewFixtures.schoolPlan().ops))!
        let plan = PlanReviewPlan(ops: proposal.ops, home: home)
        #expect(plan.changes.allSatisfy { $0.why == nil })
    }

    @Test func agentNamesAreEscapedForDisplayOnly() {
        let raw = "/Users/mo/Docs/report\u{202E}fdp.exe"
        let plan = PlanReviewPlan(ops: [PlanReviewOp(kind: .delete, source: raw, destination: nil)], home: home)
        let change = plan.changes[0]
        #expect(change.sourcePath == raw)
        #expect(change.beforeName.contains("⟨U+202E⟩"))
        #expect(!change.beforeName.unicodeScalars.contains("\u{202E}"))
    }

    @Test func tildePathsExpandAgainstHome() {
        let plan = PlanReviewPlan(ops: [
            PlanReviewOp(kind: .move, source: "~/Downloads/a.pdf", destination: "~/Documents/Invoices/a.pdf"),
        ], home: home)
        #expect(plan.changes[0].sourcePath == "/Users/mo/Downloads/a.pdf")
        #expect(plan.sourceRootDisplay == "~/Downloads")
        #expect(!plan.staysInsideSourceRoot)
        #expect(plan.groups.map(\.label) == ["Invoices"])
    }

    @Test func treeHasBothSidesWithTrashLast() {
        let plan = PlanReviewPlan(ops: PlanReviewFixtures.schoolPlan().ops, home: home)
        let before = PlanReviewTree.rows(side: .before, plan: plan, changes: plan.changes,
                                         open: PlanReviewTree.defaultOpen(side: .before, plan: plan, changes: plan.changes),
                                         existingFolders: nil, showAll: true)
        #expect(before.first?.name == "School")
        #expect(before.first?.isRoot == true)
        #expect(before.contains { $0.badge == .toTrash && $0.struck })
        #expect(before.contains { $0.badge == .copied(2) })
        let after = PlanReviewTree.rows(side: .after, plan: plan, changes: plan.changes,
                                        open: [], existingFolders: [PlanReviewFixtures.school], showAll: true)
        let topLevel = after.filter { $0.depth == 1 && $0.isFolder }
        #expect(topLevel.last?.name == "Trash")
        #expect(topLevel.contains { $0.name == "Fall 2026" && $0.badge == .new })
    }

    @Test func largeTreesCapRows() {
        let plan = PlanReviewPlan(ops: PlanReviewFixtures.largePlan(), home: home)
        #expect(plan.count == 220)
        let all = Set(plan.changes.flatMap { change in
            PlanReviewTree.ancestorFolders(of: plan).filter { change.destinationPath?.hasPrefix($0) == true }
        })
        let rows = PlanReviewTree.rows(side: .after, plan: plan, changes: plan.changes, open: all,
                                       existingFolders: nil, showAll: false)
        #expect(rows.count == PlanReviewTree.rowCap + 1)
        #expect(rows.last?.moreCount != nil)
        #expect(rows.last?.name.hasPrefix("Show ") == true)
    }
}
