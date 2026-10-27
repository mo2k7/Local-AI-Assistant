import Testing
@testable import AIAgentApp

@Suite("Inbox list model")
@MainActor
struct InboxListModelTests {
    private func row(_ id: String, _ kind: InboxRowKind, at ms: Int) -> InboxRow {
        InboxRow(id: id, kind: kind, runID: "run-\(id)", workspaceID: "general", title: id, from: "Run \(id)",
                 createdMs: ms, choices: [], questionID: nil, approvalCard: nil, approvalNote: nil, outcome: nil, sentence: nil)
    }

    @Test func groupsInFixedOrderNewestFirst() {
        let model = InboxListModel()
        model.update([row("r1", .result, at: 1), row("q1", .question, at: 2), row("a1", .approval, at: 3),
                      row("q2", .question, at: 5)])
        #expect(model.groups.map(\.kind) == [.question, .approval, .result])
        #expect(model.groups.first?.rows.map(\.id) == ["q2", "q1"])
        #expect(InboxRowKind.question.groupTitle == "Questions")
        #expect(InboxRowKind.approval.groupTitle == "Approvals")
        #expect(InboxRowKind.result.groupTitle == "Results")
    }

    @Test func emptyGroupsHidden() {
        let model = InboxListModel()
        model.update([row("r1", .result, at: 1)])
        #expect(model.groups.map(\.kind) == [.result])
    }

    @Test func firstItemSelectedWhenNothingSelected() {
        let model = InboxListModel()
        model.update([row("r1", .result, at: 1), row("a1", .approval, at: 3)])
        #expect(model.selectedID == "a1")
        #expect(model.selected?.id == "a1")
    }

    @Test func selectionSurvivesReorder() {
        let model = InboxListModel()
        model.update([row("q1", .question, at: 1), row("q2", .question, at: 2)])
        model.selectedID = "q1"
        model.update([row("q1", .question, at: 1), row("q2", .question, at: 2), row("q3", .question, at: 9)])
        #expect(model.selectedID == "q1")
    }

    @Test func resolvingSelectsNextInSameGroupElseNextGroup() {
        let model = InboxListModel()
        model.update([row("q1", .question, at: 3), row("q2", .question, at: 2), row("a1", .approval, at: 1)])
        model.selectedID = "q1"
        model.resolved("q1")
        #expect(model.selectedID == "q2")
        model.resolved("q2")
        #expect(model.selectedID == "a1")
        model.resolved("a1")
        #expect(model.selectedID == nil)
        #expect(model.groups.isEmpty)
    }

    @Test func badgeCountsQuestionsAndApprovalsOnly() {
        let model = InboxListModel()
        model.update([row("q1", .question, at: 1), row("a1", .approval, at: 2), row("r1", .result, at: 3)])
        #expect(model.badgeCount == 2)
    }
}
