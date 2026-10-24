import Foundation
import Testing
@testable import AIAgentApp

@Suite("T01 RunEventStream")
struct RunEventMapperTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    private func approvalCall(_ extra: [String: ArgumentValue] = [:], drop: Set<String> = []) -> ToolCall {
        var args: [String: ArgumentValue] = [
            "approval_id": .string("approval-1234"),
            "title": .string("Run command"),
            "detail": .string("rm -rf build/"),
            "reasons": .array([.string("network"), .string("writes outside allowed folders: /opt/x")]),
            "risk": .string("medium"),
            "offers_always": .bool(true),
            "requires_owner_auth": .bool(false),
        ]
        for key in drop { args.removeValue(forKey: key) }
        args.merge(extra) { _, new in new }
        return ToolCall(name: "shell", arguments: args, status: .pending, result: "Run command")
    }

    @Test func streamDeltasBecomeAssistantText() {
        var mapper = RunEventMapper()
        #expect(mapper.map(.stream(delta: "Hel", done: false), now: t0) == [.assistantText(delta: "Hel", isDone: false)])
        #expect(mapper.map(.stream(delta: "", done: false), now: t0).isEmpty)
        #expect(mapper.map(.stream(delta: "", done: true), now: t0) == [.assistantText(delta: "", isDone: true)])
    }

    @Test func approvalToolCallBecomesNeedsApprovalOnce() throws {
        var mapper = RunEventMapper()
        let events = mapper.map(.toolCall(approvalCall()), now: t0)
        guard case .needsApproval(let request)? = events.first, events.count == 1 else {
            Issue.record("expected one needsApproval, got \(events)")
            return
        }
        #expect(request.id == "approval-1234")
        #expect(request.risk == .medium)
        #expect(request.tool == "Shell" && request.icon == "terminal")
        #expect(request.title == "Run command")
        #expect(request.verbatim == "rm -rf build/")
        #expect(request.permission == "network · writes outside allowed folders: /opt/x")
        #expect(request.deadline == nil)                       // host sends none (R1)
        #expect(request.offersAlways == true)
        #expect(request.requiresOwnerAuth == false)
        #expect(request.undo == .cantUndo(""))                 // never promise an undo
        #expect(request.why.isEmpty && request.askedBy.isEmpty)
        // The same card re-sent doesn't raise a second card.
        #expect(mapper.map(.toolCall(approvalCall()), now: t0).isEmpty)
    }

    @Test func missingApprovalFlagsReadAsStrictest() throws {
        let request = try #require(RunEventMapper.approvalRequest(
            from: approvalCall(drop: ["risk", "offers_always", "requires_owner_auth"])))
        #expect(request.risk == .high)
        #expect(request.offersAlways == false)
        #expect(request.requiresOwnerAuth == true)
    }

    @Test func hostDeadlineIsUsedWhenSent() throws {
        let request = try #require(RunEventMapper.approvalRequest(from: approvalCall(["expires_at_ms": .int(1_700_000_060_000)])))
        #expect(request.deadline == Date(timeIntervalSince1970: 1_700_000_060))
    }

    @Test func modelAuthoredApprovalIdIsNotACard() {
        // Only "approval-" ids from the host count (the backend strips others; belt and braces).
        var mapper = RunEventMapper()
        let call = approvalCall(["approval_id": .string("fake-1")])
        let events = mapper.map(.toolCall(call), now: t0)
        #expect(events.allSatisfy { if case .needsApproval = $0 { false } else { true } })
    }

    @Test func toolCallStatesStartAndUpdateOneStep() throws {
        var mapper = RunEventMapper()
        let args: [String: ArgumentValue] = ["action": .string("propose"), "paths": .array([.string("~/Downloads")])]
        let started = mapper.map(.toolCall(ToolCall(name: "files", arguments: args, status: .executing)), now: t0)
        guard case .stepStarted(let step)? = started.first else { Issue.record("\(started)"); return }
        #expect(step.id == "step-1" && step.index == 1)
        #expect(step.title == "Files · propose")
        #expect(step.status == .running)
        #expect(step.toolCall?.tool == .files)
        #expect(step.toolCall?.arguments["action"] == "propose")

        let done = mapper.map(.toolCall(ToolCall(name: "files", arguments: args, status: .success, result: "3 ops")),
                              now: t0.addingTimeInterval(2.5))
        #expect(done.count == 2)
        guard case .stepUpdated(let updated)? = done.first else { Issue.record("\(done)"); return }
        #expect(updated.id == "step-1" && updated.status == .ok && updated.duration == 2.5)
        #expect(done[1] == .toolOutput(stepID: "step-1", chunk: "3 ops"))

        // Same call again after it finished is a new step.
        let again = mapper.map(.toolCall(ToolCall(name: "files", arguments: args, status: .executing)), now: t0)
        guard case .stepStarted(let second)? = again.first else { Issue.record("\(again)"); return }
        #expect(second.index == 2)
    }

    @Test func failedToolCallCarriesItsError() {
        var mapper = RunEventMapper()
        let events = mapper.map(.toolCall(ToolCall(name: "shell", arguments: ["command": .string("ls")], status: .failed, error: "denied")), now: t0)
        guard case .stepStarted(let step)? = events.first else { Issue.record("\(events)"); return }
        #expect(step.status == .fail && step.meta == "denied")
    }

    @Test func planReadyStatusBecomesPlanProposed() {
        var mapper = RunEventMapper()
        #expect(mapper.map(.status(.planReady(detail: "Plan ready: plan-0123456789ab")), now: t0) == [.planProposed(planID: "plan-0123456789ab")])
        #expect(mapper.map(.status(.planReady(detail: "")), now: t0).isEmpty)
        #expect(mapper.map(.status(.thinking), now: t0).isEmpty)
    }

    @Test func errorsAndCompletion() {
        var mapper = RunEventMapper()
        #expect(mapper.map(.status(.error(message: "boom")), now: t0) == [.error("boom")])
        #expect(mapper.map(.failure(message: "Request failed"), now: t0) == [.error("Request failed")])
        // No journal-backed receipt exists yet (R5): never a made-up `.finished`.
        #expect(mapper.map(.result(content: "Done"), now: t0) == [.runCompleted])
    }

    @Test @MainActor func streamYieldsMappedEventsAndOwnerAnswers() async {
        let stream = RunEventStream(clock: { Date(timeIntervalSince1970: 0) })
        stream.ingest(.stream(delta: "Hi", done: true))
        stream.ingest(.toolCall(approvalCall()))
        stream.approvalAnswered(id: "approval-1234", decision: .allowOnce)
        stream.ingest(.result(content: nil))
        stream.finish()

        var collected: [RunEvent] = []
        for await event in stream.events { collected.append(event) }
        #expect(collected.count == 4)
        #expect(collected[0] == .assistantText(delta: "Hi", isDone: true))
        if case .needsApproval(let request) = collected[1] { #expect(request.id == "approval-1234") } else { Issue.record("\(collected[1])") }
        #expect(collected[2] == .approvalResolved("approval-1234", .allowOnce))
        #expect(collected[3] == .runCompleted)
    }

    @Test func decisionWireValues() {
        #expect(ApprovalDecision.deny.wireDecision == "deny")
        #expect(ApprovalDecision.allowOnce.wireDecision == "once")
        #expect(ApprovalDecision.alwaysAllow.wireDecision == "always")
        #expect(ApprovalDecision.timedOut.wireDecision == nil)
    }

    @Test func parsedIPCMessagesConvert() throws {
        let line = #"{"jsonrpc":"2.0","id":"r1","type":"status","status":"plan_ready","detail":"Plan ready: plan-abc"}"#
        let decoded = try JSONDecoder().decode(StatusResponse.self, from: Data(line.utf8))
        #expect(AgentHostMessage(.status(decoded)) == .status(.planReady(detail: "Plan ready: plan-abc")))
    }
}
