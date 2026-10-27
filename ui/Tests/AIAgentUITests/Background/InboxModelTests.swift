import Foundation
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct InboxModelTests {
    private func model(_ transport: FakeSkillsInboxTransport) -> InboxModel {
        InboxModel(transport: transport, reloadDelay: .zero)
    }

    @Test func groupsByKindInFixedOrderNewestFirst() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [
            .sample(id: "r2", kind: "result", created: 5),
            .sample(id: "a1", kind: "approval", created: 3),
            .sample(id: "r1", kind: "result", created: 9),
            .sample(id: "q1", kind: "question", created: 1),
        ], openCount: 2, runningBackground: 1)
        let inbox = model(transport)
        await inbox.reload()
        #expect(inbox.groups.map(\.title) == ["Questions", "Approvals", "Results"])
        #expect(inbox.groups[2].items.map(\.id) == ["r1", "r2"])
        #expect(inbox.openCount == 2 && inbox.runningBackground == 1)
    }

    @Test func eventsUpdateCountsAndCoalesceIntoOneReload() async {
        let transport = FakeSkillsInboxTransport()
        let inbox = model(transport)
        inbox.handle(action: "upsert", payload: ["id": "a1", "kind": "approval",
                                                 "open_count": 1, "running_background": 2])
        inbox.handle(action: "remove", payload: ["id": "a1", "open_count": 0,
                                                 "running_background": 2])
        #expect(inbox.openCount == 0 && inbox.runningBackground == 2)  // badge updates at once
        await inbox.waitForPendingReload()
        #expect(transport.calls.filter { $0 == "inbox.list" }.count == 1)
    }

    @Test func aRunningHintUpdatesTheCountAndReloadsTheRunningGroup() async {
        // A run moved to the background from another window: no item, just the counts.
        let transport = FakeSkillsInboxTransport()
        let task = InboxRunningWire(runID: "run-0000000000000000000000000000000a",
                                    title: "Tidy Downloads", state: "working", startedMs: 1,
                                    costUSD: 0, budget: RunBudget())
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [task])
        let inbox = model(transport)
        inbox.handle(action: "running", payload: ["open_count": 0, "running_background": 1])
        #expect(inbox.runningBackground == 1)                 // at once: the quit prompt's count
        await inbox.waitForPendingReload()
        #expect(transport.calls == ["inbox.list"])
        #expect(inbox.running == [task])
    }

    @Test func malformedEventsAreIgnored() async {
        let transport = FakeSkillsInboxTransport()
        let inbox = model(transport)
        inbox.handle(action: "explode", payload: ["open_count": 9])
        inbox.handle(action: "upsert", payload: ["open_count": "nine"])
        await inbox.waitForPendingReload()
        #expect(inbox.openCount == 0)
    }

    @Test func approvalRequestBuiltFromItemNeverOffersAlways() {
        let item = InboxItemWire.sample(id: "a1", kind: "approval", created: 1)
        let request = InboxModel.approvalRequest(for: item)
        #expect(request?.approvalId == "approval-1")
        #expect(request?.title == "Run command" && request?.detail == "npm test")
        #expect(request?.risk == .medium && request?.offersAlways == false)
        #expect(InboxModel.approvalRequest(for: .sample(id: "r", kind: "result", created: 1)) == nil)
    }

    @Test func actionsCallTheBackendAndReload() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [.sample(id: "q1", kind: "question", created: 1)],
                                        openCount: 1, runningBackground: 1)
        let inbox = model(transport)
        await inbox.reload()
        await inbox.answer(id: "q1", choice: "Continue")
        #expect(transport.calls.contains("inbox.act q1 answer Continue"))
        #expect(inbox.items.isEmpty)
        let started = await inbox.runAgain(id: "r9")
        #expect(started == "run-0000000000000000000000000000000b")
    }
}
