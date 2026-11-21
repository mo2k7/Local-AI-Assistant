import Testing
@testable import AIAgentApp

@MainActor
final class RecordingSteerSender: SteeringSending {
    enum Call: Equatable {
        case steer(String, String, String)
        case pin(String, String)
        case followUp(String, String)
        case start(String)
    }
    private(set) var calls: [Call] = []
    var fail = false
    var beforeReply: (@MainActor () async -> Void)?
    struct Boom: Error {}

    func steer(runID: String, text: String, how: String) async throws -> String {
        await beforeReply?()
        if fail { throw Boom() }
        calls.append(.steer(runID, text, how)); return "steer-1"
    }
    func pin(runID: String, rule: String) async throws -> String {
        await beforeReply?()
        if fail { throw Boom() }
        calls.append(.pin(runID, rule)); return "rule-1"
    }
    func startFollowUp(of runID: String, task: String) async throws -> String {
        if fail { throw Boom() }
        calls.append(.followUp(runID, task)); return "run-2"
    }
    func startRun(task: String) async throws -> String {
        if fail { throw Boom() }
        calls.append(.start(task)); return "run-3"
    }
}

@Suite("Steering controller")
@MainActor
struct SteeringControllerTests {
    private let live = SteerTargetInfo(id: "r2", task: "Compare M4 laptop prices", isLive: true, stepLabel: "Step 3 of 6")

    private func controller(_ sender: RecordingSteerSender, target: SteerTargetInfo? = nil, draft: String = "") -> SteeringController {
        let c = SteeringController(sender: sender)
        c.select(target)
        c.draft = draft
        return c
    }

    @Test func returnSteersAtNextStep() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "Prefer refurbished")
        await c.handle(.returnKey)
        #expect(sender.calls == [.steer("r2", "Prefer refurbished", "next_step")])
        #expect(c.draft.isEmpty)
    }

    @Test func optionReturnQueues() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "Then email me")
        await c.handle(.returnKey, modifiers: .option)
        #expect(sender.calls == [.steer("r2", "Then email me", "queue")])
    }

    @Test func commandPeriodInterrupts() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "Wrong site")
        await c.handle(.period, modifiers: .command)
        #expect(sender.calls == [.steer("r2", "Wrong site", "interrupt")])
    }

    @Test func interruptWithBlankDraftSendsFixedNote() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "  ")
        await c.handle(.period, modifiers: .command)
        #expect(sender.calls == [.steer("r2", SteeringComposerModel.defaultInterruptNote, "interrupt")])
    }

    @Test func blankDraftSendsNothing() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "  \n")
        #expect(!c.canSend)
        await c.handle(.returnKey)
        await c.handle(.returnKey, modifiers: .option)
        #expect(sender.calls.isEmpty)
    }

    @Test func headerNamesTheTarget() {
        let c = controller(RecordingSteerSender(), target: live)
        #expect(c.headerTitle == "Steer “Compare M4 laptop prices”")
        #expect(c.placeholder == "Tell it what to change…")
        let none = controller(RecordingSteerSender())
        none.workspaceName = "Ledger app"
        #expect(none.placeholder == "Describe a new run in Ledger app…")
    }

    @Test func letGoClearsTargetKeepsDraft() {
        let c = controller(RecordingSteerSender(), target: live, draft: "half a thought")
        c.letGo()
        #expect(c.target == nil)
        #expect(c.draft == "half a thought")
    }

    @Test func targetEndingMidDraftTurnsSendIntoFollowUp() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "Also check B&H")
        c.select(SteerTargetInfo(id: "r2", task: live.task, isLive: false, stepLabel: "Done"))
        #expect(c.draft == "Also check B&H")
        #expect(c.headerTitle == "Follow Up on “Compare M4 laptop prices”")
        #expect(c.placeholder == "This run has finished. Your note starts a follow-up.")
        await c.handle(.returnKey)
        #expect(sender.calls == [.followUp("r2", "Also check B&H")])
    }

    @Test func noTargetReturnStartsNewRun() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, draft: "Find the CSV bug")
        await c.handle(.returnKey)
        #expect(sender.calls == [.start("Find the CSV bug")])
        await c.handle(.period, modifiers: .command)
        #expect(sender.calls.count == 1)
    }

    @Test func pinDraftAsRuleCallsPin() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: "Don't touch tests")
        await c.pinDraftAsRule()
        #expect(sender.calls == [.pin("r2", "Don't touch tests")])
        #expect(c.draft.isEmpty)
    }

    @Test func sendErrorKeepsDraftAndReportsError() async {
        let sender = RecordingSteerSender()
        sender.fail = true
        let c = controller(sender, target: live, draft: "keep me")
        await c.handle(.returnKey)
        #expect(c.draft == "keep me")
        #expect(c.lastError == SteeringCopy.sendFailed)
    }

    @Test(arguments: [false, true])
    func steerReplyPreservesNewerEdits(fail: Bool) async {
        let sender = RecordingSteerSender()
        sender.fail = fail
        let c = controller(sender, target: live, draft: "Check the budget")
        defer { sender.beforeReply = nil }
        sender.beforeReply = {
            await Task { @MainActor in
                #expect(c.isSending)
                c.draft = "Check the deadline too"
            }.value
        }
        await c.handle(.returnKey)
        #expect(c.draft == "Check the deadline too")
        #expect(c.lastError == nil)
        #expect(c.canSend)
    }

    @Test(arguments: [false, true])
    func pinReplyStaysWithTheOriginalTarget(fail: Bool) async {
        let sender = RecordingSteerSender()
        sender.fail = fail
        let c = controller(sender, target: live, draft: "Keep the originals")
        defer { sender.beforeReply = nil }
        sender.beforeReply = {
            await Task { @MainActor in c.letGo() }.value
        }
        await c.pinDraftAsRule()
        #expect(c.target == nil)
        #expect(c.draft == "Keep the originals")
        #expect(c.lastError == nil)
        #expect(c.canSend)
    }

    @Test func refreshingTheSelectedRunKeepsItsSendError() async {
        let sender = RecordingSteerSender()
        sender.fail = true
        let c = controller(sender, target: live, draft: "Retry me")
        await c.handle(.returnKey)
        c.select(SteerTargetInfo(id: live.id, task: live.task, isLive: true, stepLabel: "Step 4 of 6"))
        #expect(c.lastError == SteeringCopy.sendFailed)
        c.draft = "Try this instead"
        #expect(c.lastError == nil)
    }

    @Test func escapeLetsGo() async {
        let c = controller(RecordingSteerSender(), target: live, draft: "x")
        await c.handle(.escape)
        #expect(c.target == nil)
    }

    @Test func overlongNoteIsRefusedWithReason() async {
        let sender = RecordingSteerSender()
        let c = controller(sender, target: live, draft: String(repeating: "a", count: 4_001))
        await c.handle(.returnKey)
        #expect(sender.calls.isEmpty)
        #expect(c.lastError == SteeringCopy.tooLong)
    }

    @Test func chipMapsEveryStatus() {
        #expect(SteerChip.chip(status: "sent", step: nil) == SteerChip(text: "Sent", tone: .accent, symbol: "arrow.up.circle", spinning: true))
        #expect(SteerChip.chip(status: "applied", step: 5)?.text == "Applied at step 5")
        #expect(SteerChip.chip(status: "applied", step: 5)?.tone == .success)
        #expect(SteerChip.chip(status: "queued", step: nil)?.text == "Queued")
        #expect(SteerChip.chip(status: "interrupted", step: nil)?.tone == .warning)
        #expect(SteerChip.chip(status: "dropped", step: nil)?.text == "Ended first · Start Follow-Up")
        #expect(SteerChip.chip(status: "bogus", step: nil) == nil)
    }
}
