import Foundation
import Testing
@testable import AIAgentApp

/// The owner's cost cap per background task ("routine budgets") and the Inbox's Running group.
@MainActor
@Suite struct BackgroundCapTests {
    @Test func labelsAreExactDollarAmounts() {
        #expect(BackgroundCap.choices.map(\.id) == ["No Cap", "$0.25", "$0.50", "$1", "$2", "$5"])
        #expect(BackgroundCap.label(0.75) == "$0.75")
        #expect(BackgroundCap.label(1.5) == "$1.50")
        #expect(BackgroundCap.spend(cost: 0.123, cap: 0.5) == "$0.12 of $0.50")
        #expect(BackgroundCap.spend(cost: 0.123, cap: 1) == "$0.12 of $1")
        #expect(BackgroundCap.spend(cost: 0.03, cap: nil) == "$0.03 spent")
    }

    @Test func aRunningTaskCanOnlyBeCappedAboveWhatItSpent() {
        #expect(BackgroundCap.choices(spent: 0.6, current: nil).map(\.usd) == [nil, 1, 2, 5])
        #expect(BackgroundCap.choices(spent: 0, current: 2).map(\.usd) == [nil, 0.25, 0.5, 1, 2, 5])
        // A cap that isn't one of the presets (an older default) stays selectable.
        #expect(BackgroundCap.choices(spent: 0.1, current: 0.75).map(\.usd)
                == [nil, 0.25, 0.5, 0.75, 1, 2, 5])
        // Spent past every preset: only No Cap (and the current cap) remain.
        #expect(BackgroundCap.choices(spent: 7, current: 5).map(\.usd) == [nil, 5])
    }

    @Test func changingTheCostCapKeepsTheTokenAndTimeCaps() {
        let budget = RunBudget(maxTokens: 9_000, maxSeconds: 600, maxCostUSD: 0.5)
        #expect(BackgroundCap.budget(budget, cap: 2)
                == RunBudget(maxTokens: 9_000, maxSeconds: 600, maxCostUSD: 2))
        #expect(BackgroundCap.budget(budget, cap: nil)
                == RunBudget(maxTokens: 9_000, maxSeconds: 600, maxCostUSD: nil))
    }

    @Test func theNewTaskCapIsRememberedAndOnlyPresetsAreAccepted() throws {
        let suite = "BackgroundCapTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BackgroundCapStore(defaults: defaults)
        #expect(store.cap == nil)
        store.cap = 1
        #expect(BackgroundCapStore(defaults: defaults).cap == 1)
        store.cap = nil
        #expect(BackgroundCapStore(defaults: defaults).cap == nil)
        defaults.set(0.3, forKey: BackgroundCapStore.key)        // not a preset
        #expect(BackgroundCapStore(defaults: defaults).cap == nil)
        defaults.set("five", forKey: BackgroundCapStore.key)     // not a number
        #expect(BackgroundCapStore(defaults: defaults).cap == nil)
    }

    // MARK: Wire (the backend's own fixtures, tests/fixtures/skills_inbox)

    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()   // Background, AIAgentUITests
        .deletingLastPathComponent().deletingLastPathComponent()   // Tests, ui
        .deletingLastPathComponent()                               // repo root
        .appendingPathComponent("tests/fixtures/skills_inbox")

    @Test func decodesTheBackendsRunningTaskFixture() throws {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("inbox_running.json"))
        let task = try JSONDecoder().decode(InboxRunningWire.self, from: data)
        #expect(task == InboxRunningWire(
            runID: "run-0123456789abcdef0123456789abcdef", title: "Compare M4 laptop prices",
            state: "working", startedMs: 1_793_059_200_000, costUSD: 0.0123,
            budget: RunBudget(maxCostUSD: 0.5)))
        #expect(task.id == task.runID)
    }

    @Test func aListFromAnOlderBackendHasNoRunningTasks() throws {
        let item = try String(contentsOf: Self.fixtures.appendingPathComponent("inbox_item.json"),
                              encoding: .utf8)
        let json = #"{"items": [\#(item)], "open_count": 0, "running_background": 1}"#
        let list = try JSONDecoder().decode(InboxListWire.self, from: Data(json.utf8))
        #expect(list.running.isEmpty && list.items.map(\.kind) == ["result"])
        #expect(list.runningBackground == 1)
    }

    // MARK: The Inbox's Running group

    private func inbox(_ transport: FakeSkillsInboxTransport) -> InboxModel {
        InboxModel(transport: transport, reloadDelay: .zero)
    }

    private static let task = InboxRunningWire(
        runID: "run-0000000000000000000000000000000a", title: "Compare prices", state: "working",
        startedMs: 2_000, costUSD: 0.12,
        budget: RunBudget(maxTokens: 9_000, maxSeconds: nil, maxCostUSD: 0.5))

    @Test func setCapSendsTheNewCostCapWithTheOtherCapsUnchanged() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [Self.task])
        let model = inbox(transport)
        await model.reload()
        #expect(model.running == [Self.task])
        await model.setCap(runID: Self.task.runID, usd: 2)
        #expect(transport.calls.suffix(2) == [
            "run.budget run-0000000000000000000000000000000a tokens=9000 seconds=nil cost=2.0",
            "inbox.list"])
        await model.setCap(runID: Self.task.runID, usd: nil)
        #expect(transport.calls.contains(
            "run.budget run-0000000000000000000000000000000a tokens=9000 seconds=nil cost=nil"))
        #expect(model.errorMessage == nil)
    }

    @Test func setCapForATaskThatAlreadyFinishedSendsNothing() async {
        let transport = FakeSkillsInboxTransport()
        let model = inbox(transport)
        await model.reload()
        await model.setCap(runID: Self.task.runID, usd: 1)
        #expect(!transport.calls.contains { $0.hasPrefix("run.budget") })
    }

    @Test func stopEndsTheTaskAndReloads() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [Self.task])
        let model = inbox(transport)
        await model.reload()
        await model.stop(runID: Self.task.runID)
        #expect(transport.calls.suffix(2) == ["run.stop run-0000000000000000000000000000000a",
                                              "inbox.list"])
        #expect(model.running.isEmpty)
    }

    @Test func aRefusedCapOrStopShowsTheErrorAndKeepsTheTask() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [Self.task])
        transport.runControlError = IPCRequestError.backend(message: "That task already ended.",
                                                           code: nil)
        let model = inbox(transport)
        await model.reload()
        await model.setCap(runID: Self.task.runID, usd: 1)
        #expect(model.errorMessage == "That task already ended.")
        await model.stop(runID: Self.task.runID)
        #expect(model.errorMessage == "That task already ended.")
        #expect(model.running == [Self.task])
    }

    @Test func followRunningRefreshesOncePerTickOnlyWhileTasksRun() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [Self.task])
        let model = inbox(transport)
        await model.reload()
        func lists() -> Int { transport.calls.filter { $0 == "inbox.list" }.count }
        // Ticks by hand, not a clock: exact counts however busy the machine is (a starved main
        // actor only delays them; the deadline is a hang guard, not the assertion).
        let (ticks, tick) = AsyncStream<Void>.makeStream()
        let follow = Task { await model.followRunning(ticks: ticks) }
        tick.yield(); tick.yield(); tick.yield()
        #expect(await Self.eventually { lists() == 4 })                       // one per tick
        transport.inbox.running = []
        transport.inbox.runningBackground = 0
        tick.yield()
        #expect(await Self.eventually { lists() == 5 && model.running.isEmpty }) // saw it end
        tick.yield(); tick.yield(); tick.yield()
        tick.finish()
        await follow.value                                                     // all taken
        #expect(lists() == 5)                                                  // none ran
    }

    @Test func followingOnAClockEndsWhenTheViewGoesAway() async {
        let transport = FakeSkillsInboxTransport()
        transport.inbox = InboxListWire(items: [], openCount: 0, runningBackground: 1,
                                        running: [Self.task])
        let model = inbox(transport)
        await model.reload()
        let follow = Task { await model.followRunning(every: .milliseconds(5)) }
        #expect(await Self.eventually { transport.calls.filter { $0 == "inbox.list" }.count >= 2 })
        follow.cancel()
        await follow.value               // returns: no refresh loop outlives its view
    }

    private static func eventually(within seconds: Double = 120,
                                   _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: Run in Background's own errors say what happened

    @Test func anEmptyBackgroundTaskSaysSoInsteadOfBlamingTheBackend() {
        #expect(BackgroundTaskLauncher.Failure.emptyTask.skillsInboxMessage
                == "Type what the background task should do first.")
        #expect(SkillsInboxError.malformedReply(method: "inbox.list").skillsInboxMessage
                == "The backend didn't answer. Try again.")
    }

    // MARK: Run in Background applies the new-task cap

    @Test func runInBackgroundStartsWithTheNewTaskCap() async throws {
        let runs = FakeRunsClient()
        let transport = FakeSkillsInboxTransport()
        _ = try await BackgroundTaskLauncher.start(draft: RunSpec(task: "Compare prices"), attachments: [], mode: .research, cap: 0.5,
                                                   runs: runs, transport: transport)
        _ = try await BackgroundTaskLauncher.start(draft: RunSpec(task: "Tidy"), attachments: [], mode: .assistant, cap: nil,
                                                   runs: runs, transport: transport)
        #expect(runs.started.map(\.budget) == [RunBudget(maxCostUSD: 0.5), RunBudget()])
    }

    /// Session 4's New Run sheet: turning on Run in Background fills in the new-task cap.
    @Test func theNewRunSheetFillsInTheNewTaskCapOnlyWhenNoneIsSet() throws {
        #expect(NewRunDraft.costCap(background: true, current: nil, newTaskCap: 0.5) == 0.5)
        #expect(NewRunDraft.costCap(background: true, current: 2, newTaskCap: 0.5) == 2)  // typed
        #expect(NewRunDraft.costCap(background: false, current: 0.5, newTaskCap: 1) == 0.5) // off
        #expect(NewRunDraft.costCap(background: false, current: nil, newTaskCap: 1) == nil)
        // No default spend limit: without a new-task cap the field stays empty.
        #expect(NewRunDraft.costCap(background: true, current: nil, newTaskCap: nil) == nil)
        var draft = NewRunDraft(task: "Compare laptop prices")
        draft.background = true
        draft.maxCostUSD = NewRunDraft.costCap(background: draft.background,
                                               current: draft.maxCostUSD, newTaskCap: 1)
        #expect(draft.spec(workspaceID: "general").budget.maxCostUSD == 1)   // it reaches the run
        let sheet = try IntegrationSource.read("Workspace/Views/NewRunSheet.swift")
        #expect(sheet.contains(".onChange(of: draft.background)"))
        #expect(sheet.contains("NewRunDraft.costCap(background: on, current: draft.maxCostUSD,"))
    }
}
