import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 3, lead + workers: the budgets for the agents a chat starts (docs/mission-protocol.md
// §2 `spend.helper_caps` / `spend.set_helper_caps`, §10), edited beside the daily limit and shown
// on the chat's delegate and collect steps.

private let child1 = "run-" + String(repeating: "1", count: 32)
private let child2 = "run-" + String(repeating: "2", count: 32)

@MainActor
private final class BudgetTransport: MissionTransport {
    var calls: [(method: String, params: [String: Any])] = []
    var replies: [String: String] = [:]
    var log: [String] = []
    var refusals: [Error] = []

    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String {
        log.append("rpc:\(method)")
        calls.append((method, params.mapValues(\.value)))
        if !refusals.isEmpty { throw refusals.removeFirst() }
        return replies[method] ?? "{}"
    }
}

private struct Cancelled: Error {}

private func capsReply(_ helper: Double?, _ total: Double?) -> String {
    func json(_ value: Double?) -> String { value.map { String($0) } ?? "null" }
    return #"{"per_helper_usd": \#(json(helper)), "per_request_usd": \#(json(total))}"#
}

private let defaults = HelperCaps(perHelperUSD: 0.5, perRequestUSD: 2.0)

// MARK: - Model and client

@Test
func decodesTheHelperCapsFixture() throws {
    let caps = try JSONDecoder().decode(HelperCaps.self, from: missionFixture("helper_caps"))
    #expect(caps == defaults)
    #expect(caps.audit == nil)
}

@Test
func raisingOrClearingEitherBudgetIsLoosening() {
    #expect(!HelperCaps(perHelperUSD: 0.25, perRequestUSD: 1.0).loosens(defaults))
    #expect(!defaults.loosens(defaults))
    #expect(HelperCaps(perHelperUSD: 1.0, perRequestUSD: 2.0).loosens(defaults))
    #expect(HelperCaps(perHelperUSD: 0.5, perRequestUSD: 3.0).loosens(defaults))
    #expect(HelperCaps(perHelperUSD: nil, perRequestUSD: 2.0).loosens(defaults))
    #expect(HelperCaps(perHelperUSD: 0.5, perRequestUSD: nil).loosens(defaults))
    // Setting a budget where there was none tightens.
    #expect(!defaults.loosens(HelperCaps(perHelperUSD: nil, perRequestUSD: nil)))
}

@Test @MainActor
func helperCapsReadsTheBudgets() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.helper_caps"] = capsReply(0.5, 2.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    #expect(try await client.helperCaps() == defaults)
    #expect(transport.log == ["rpc:spend.helper_caps"])
}

@Test @MainActor
func raisingAnAgentBudgetRunsOwnerAuthFirst() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.set_helper_caps"] = capsReply(1.0, 2.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    let updated = try await client.setHelperCaps(HelperCaps(perHelperUSD: 1.0, perRequestUSD: 2.0),
                                                 current: defaults)
    #expect(transport.log == ["auth", "rpc:spend.set_helper_caps"])
    #expect(transport.calls[0].params["per_helper_usd"] as? Double == 1.0)
    #expect(transport.calls[0].params["per_request_usd"] as? Double == 2.0)
    #expect(transport.calls[0].params["owner_authenticated"] as? Bool == true)
    #expect(updated.perHelperUSD == 1.0)
}

@Test @MainActor
func loweringAgentBudgetsSkipsOwnerAuthAndClearingSendsNull() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.set_helper_caps"] = capsReply(0.25, 1.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    _ = try await client.setHelperCaps(HelperCaps(perHelperUSD: 0.25, perRequestUSD: 1.0), current: defaults)
    #expect(transport.log == ["rpc:spend.set_helper_caps"])
    #expect(transport.calls[0].params["owner_authenticated"] == nil)
    transport.log = []
    _ = try await client.setHelperCaps(HelperCaps(perHelperUSD: nil, perRequestUSD: 2.0), current: defaults)
    #expect(transport.log == ["auth", "rpc:spend.set_helper_caps"])
    #expect(transport.calls[1].params["per_helper_usd"] is NSNull)
}

@Test @MainActor
func staleAgentBudgetsRetryOnceWithOwnerAuth() async throws {
    let transport = BudgetTransport()
    transport.refusals = [IPCRequestError.refused(reason: "owner_auth_required",
                                                  message: "Raising an agent budget needs Touch ID.")]
    transport.replies["spend.set_helper_caps"] = capsReply(0.4, 2.0)
    let client = MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") })
    _ = try await client.setHelperCaps(HelperCaps(perHelperUSD: 0.4, perRequestUSD: 2.0), current: defaults)
    #expect(transport.log == ["rpc:spend.set_helper_caps", "auth", "rpc:spend.set_helper_caps"])
    #expect(transport.calls[1].params["owner_authenticated"] as? Bool == true)
}

@Test @MainActor
func cancelledOwnerAuthSendsNothing() async throws {
    let transport = BudgetTransport()
    let client = MissionClient(transport: transport, ownerAuth: { throw Cancelled() })
    await #expect(throws: Cancelled.self) {
        _ = try await client.setHelperCaps(HelperCaps(perHelperUSD: 2.0, perRequestUSD: 2.0), current: defaults)
    }
    #expect(transport.log.isEmpty)
}

// MARK: - The editor beside the daily limit

@Test @MainActor
func editorLoadsSavesAndSaysWhatHappened() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.helper_caps"] = capsReply(0.5, 2.0)
    transport.replies["spend.set_helper_caps"] = capsReply(0.25, 1.0)
    var toasts: [String] = []
    let editor = HelperCapsEditor(client: MissionClient(transport: transport, ownerAuth: {}),
                                  onMessage: { toasts.append($0) })
    await editor.load()
    #expect(editor.caps == defaults)
    #expect(editor.draftPerHelper == 0.5 && editor.draftPerRequest == 2.0)
    editor.draftPerHelper = 0.25
    editor.draftPerRequest = 1.0
    await editor.save()
    #expect(editor.caps == HelperCaps(perHelperUSD: 0.25, perRequestUSD: 1.0))
    #expect(editor.message == "Each agent up to $0.25, one request's agents up to $1.00.")
    // Also as a toast: the popover may have closed while Touch ID was up.
    #expect(toasts == ["Each agent up to $0.25, one request's agents up to $1.00."])
}

@Test @MainActor
func editorKeepsTheBudgetsWhenTouchIDIsCancelled() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.helper_caps"] = capsReply(0.5, 2.0)
    let editor = HelperCapsEditor(client: MissionClient(transport: transport, ownerAuth: { throw Cancelled() }))
    await editor.load()
    editor.draftPerHelper = 5.0
    await editor.save()
    #expect(editor.caps == defaults)
    #expect(editor.message == "Nothing changed. The budgets stay as they were.")
    #expect(transport.log == ["rpc:spend.helper_caps"])
}

@Test @MainActor
func editorDescribesBudgetsThatAreOff() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.helper_caps"] = capsReply(0.5, 2.0)
    transport.replies["spend.set_helper_caps"] = capsReply(nil, nil)
    let editor = HelperCapsEditor(client: MissionClient(transport: transport, ownerAuth: {}))
    await editor.load()
    editor.draftPerHelper = nil
    editor.draftPerRequest = nil
    await editor.save()
    #expect(editor.message == "Agent budgets are off. The daily limit still applies.")
    #expect(HelperCapsEditor.summary(HelperCaps(perHelperUSD: 0.5, perRequestUSD: nil))
            == "Each agent up to $0.50, no total per request.")
}

/// The owner typed 0 in both and it stayed at $0.10: $0 is the strictest setting (no helper
/// agents), never ignored and never clamped. A negative value says why, inline.
@Test @MainActor
func zeroTurnsAgentsOffAndANegativeBudgetSaysWhy() {
    #expect(HelperCapsEditor.problem(perHelper: 0, perRequest: 0) == nil)
    #expect(HelperCapsEditor.problem(perHelper: nil, perRequest: 0) == nil)
    #expect(HelperCapsEditor.problem(perHelper: -1, perRequest: 2)
            == "A budget can't be below $0. Use 0 to turn helper agents off.")
    let off = "Agents off: chats won't start helper agents. Set an amount above $0 to allow them."
    #expect(HelperCapsEditor.summary(HelperCaps(perHelperUSD: 0, perRequestUSD: 0)) == off)
    #expect(HelperCapsEditor.summary(HelperCaps(perHelperUSD: 0.5, perRequestUSD: 0)) == off)
    let zero = HelperCaps(perHelperUSD: 0, perRequestUSD: 0)
    #expect(!zero.loosens(HelperCaps(perHelperUSD: 0.1, perRequestUSD: 0.1)))   // $0 tightens
    #expect(defaults.loosens(zero))                                             // raising from $0 asks
}

@Test @MainActor
func savingZeroSendsZeroWithoutTouchIDAndSaysAgentsOff() async throws {
    let transport = BudgetTransport()
    transport.replies["spend.helper_caps"] = capsReply(0.1, 0.1)
    transport.replies["spend.set_helper_caps"] = capsReply(0, 0)
    let editor = HelperCapsEditor(client: MissionClient(transport: transport, ownerAuth: { transport.log.append("auth") }))
    await editor.load()
    editor.draftPerHelper = 0
    editor.draftPerRequest = 0
    #expect(editor.canSave)
    await editor.save()
    #expect(!transport.log.contains("auth"))
    #expect(transport.calls.last?.params["per_helper_usd"] as? Double == 0)
    #expect(editor.caps == HelperCaps(perHelperUSD: 0, perRequestUSD: 0))
    #expect(editor.message == "Agents off: chats won't start helper agents. Set an amount above $0 to allow them.")
    editor.draftPerHelper = -1
    #expect(!editor.canSave && editor.problem == "A budget can't be below $0. Use 0 to turn helper agents off.")
}

@Test @MainActor
func editorWithoutTheBackendDoesNothing() async {
    let editor = HelperCapsEditor(client: nil)
    await editor.load()
    await editor.save()
    #expect(editor.caps == nil && editor.message == nil)
}

// MARK: - The chat's delegate and collect steps

private func delegateCall(cap: ArgumentValue?, status: ToolCallStatus = .success) -> ToolCall {
    var arguments: [String: ArgumentValue] = ["task": .string("Research hugo"), "run_id": .string(child1)]
    if let cap { arguments["cap_usd"] = cap }
    return ToolCall(name: "delegate", arguments: arguments, status: status,
                    result: status == .success ? "Started agent: Research hugo" : nil)
}

private func collectCall(cutShort: [String]) -> ToolCall {
    ToolCall(name: "collect", arguments: ["ids": .array([.string(child1), .string(child2)]),
                                          "cut_short": .array(cutShort.map { .string($0) })],
             status: .success, result: "Collected 2 agents, 1 cut short by its budget")
}

@MainActor
private func snap(_ id: String, _ state: RunState, cost: Double = 0.12) -> RunSnapshot {
    RunSnapshot(id: id, spec: RunSpec(task: "Research hugo", workspaceID: "general"), state: state,
                step: "Reading gohugo.io", startedMs: 1, tokens: 900, costUSD: cost, filesTouched: 0,
                approvalsWaiting: 0)
}

@Suite("Agent budgets in the chat timeline")
@MainActor
struct AgentBudgetTimelineTests {
    @Test func aDelegateStepCarriesItsAgentsBudget() {
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .double(0.5))) == 0.5)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .int(1))) == 1.0)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: nil)) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .null)) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .double(-1))) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .double(.nan))) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .double(20_000))) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .string("0.5"))) == nil)
        #expect(TimelineDelegation.budgetUSD(delegateCall(cap: .double(0.5), status: .executing)) == nil)
        #expect(TimelineDelegation.budgetUSD(collectCall(cutShort: [])) == nil)
    }

    @Test func aCollectStepNamesTheAgentsCutShort() {
        #expect(TimelineDelegation.cutShortRunIDs(collectCall(cutShort: [child2, "run-bad", child2]))
                == [child2])
        #expect(TimelineDelegation.cutShortRunIDs(collectCall(cutShort: [])).isEmpty)
        #expect(TimelineDelegation.cutShortRunIDs(delegateCall(cap: .double(0.5))).isEmpty)
    }

    @Test func childFactsShowTheBudgetAndCutShort() {
        let store = RunStore()
        #expect(DelegatedAgentFacts.make(store.entry(child1), budgetUSD: 0.5).cost == "Budget $0.50")
        store.upsert(snap(child1, .working))
        #expect(DelegatedAgentFacts.make(store.entry(child1), budgetUSD: 0.5).cost == "$0.12 of $0.50")
        #expect(DelegatedAgentFacts.make(store.entry(child1)).cost == "$0.12")
        store.upsert(snap(child1, .stopped, cost: 0.51))
        let cut = DelegatedAgentFacts.make(store.entry(child1), cutShort: true)
        #expect(cut.stateTitle == "Stopped")
        #expect(cut.detail == "Cut short by its budget")
        #expect(cut.cutShort)
    }

    @Test func stepsRenderWithBudgetsAndACutShortAgent() throws {
        let store = RunStore()
        store.upsert(snap(child1, .working))
        store.upsert(snap(child2, .stopped, cost: 0.5))
        let delegate = delegateCall(cap: .double(0.5))
        let collect = collectCall(cutShort: [child2])
        let view = VStack(alignment: .leading, spacing: 12) {
            TimelineToolContent(node: TimelineToolNode(call: delegate, presentation: .describe(delegate),
                                                       status: .done, startedAt: nil, duration: 1.0, liveDetail: ""),
                                stepIndex: 1)
            TimelineToolContent(node: TimelineToolNode(call: collect, presentation: .describe(collect),
                                                       status: .done, startedAt: nil, duration: 2.0, liveDetail: ""),
                                stepIndex: 2)
        }
        .environment(\.delegatedAgentStore, store)
        .padding(16)
        .frame(width: 520)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 1
            #expect(renderer.nsImage != nil)
        }
    }
}
