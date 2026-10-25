import Foundation
import Testing
@testable import AIAgentApp

/// The backend sends no per-call id, so each tool_call message parses into a ToolCall with a
/// fresh id. These pin down how the app keeps ONE identity per call — in particular across an
/// owner-approval card, which arrives mid-call as its own pending tool_call (same tool name,
/// the card's fields as arguments). Before the fix the decision's updates got a new identity,
/// so the timeline showed a "Ran" row plus a stuck "Running" twin for every carded command.
@Suite("Tool call continuity")
struct ToolCallContinuityTests {
    let command: [String: ArgumentValue] = ["command": .string("mkdir -p ~/agent-terminal-test")]

    func call(_ status: ToolCallStatus, args: [String: ArgumentValue]? = nil, name: String = "shell") -> ToolCall {
        ToolCall(name: name, arguments: args ?? command, status: status)
    }

    func card() -> ToolCall {
        ToolCall(name: "shell", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Run command"),
            "detail": .string("mkdir -p ~/agent-terminal-test"), "risk": .string("medium"),
        ], status: .pending)
    }

    /// Feeds updates through the resolver the way AppState does.
    func run(_ updates: [ToolCall]) -> [ToolCall] {
        var current: ToolCall?
        var interrupted: ToolCall?
        var shown: [ToolCall] = []
        for update in updates {
            let r = ToolCallContinuity.resolve(current: current, interrupted: interrupted, incoming: update)
            current = r.call
            interrupted = r.interrupted
            shown.append(r.call)
        }
        return shown
    }

    @Test func anApprovalCardDoesNotSplitTheCallItInterrupts() {
        let shown = run([call(.executing), card(), call(.success)])
        #expect(shown[1].isApprovalRequest)                 // the card is shown while it waits
        #expect(shown[2].id == shown[0].id)                  // the decision resumes the same call
        #expect(shown[2].status == .success)
        #expect(!shown[2].isApprovalRequest)
    }

    @Test func aDeniedCardEndsTheSameCall() {
        let shown = run([call(.executing), card(), call(.failed)])
        #expect(shown[2].id == shown[0].id)
        #expect(shown[2].status == .failed)
    }

    @Test func aCardlessCallKeepsOneIdentity() {
        let shown = run([call(.executing), call(.success)])
        #expect(shown[1].id == shown[0].id)
    }

    @Test func aDifferentCallAfterTheCardIsANewCall() {
        let other: [String: ArgumentValue] = ["command": .string("pwd")]
        let shown = run([call(.executing), card(), call(.executing, args: other)])
        #expect(shown[2].id != shown[0].id)
    }

    @Test func aFinishedCallNeverStartsRunningAgain() {
        // The same command twice in a row is two runs, even before the first is cleared.
        let shown = run([call(.executing), call(.success), call(.executing), call(.success)])
        #expect(shown[1].id == shown[0].id)
        #expect(shown[2].id != shown[0].id)
        #expect(shown[3].id == shown[2].id)
        #expect(shown[1].status == .success)
    }

    @Test func noResumeOnceTheCardIsGone() {
        // After the request ended (current cleared), a later identical command is a new call.
        let first = run([call(.executing), card()])
        let r = ToolCallContinuity.resolve(current: nil, interrupted: first[0], incoming: call(.executing))
        #expect(r.call.id != first[0].id)
        #expect(r.interrupted == nil)
    }

    @Test func theTimelineShowsOneFinishedRowForACardedCommand() {
        let rowID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func live(_ tool: ToolCall?, approval: String? = nil) -> TimelineLiveSnapshot {
            TimelineLiveSnapshot(streamingRowID: rowID, status: .callingTool(toolName: "shell"), toolCall: tool,
                                 pendingApprovalID: approval, isCancellationInFlight: false, isConnected: true,
                                 mode: .direct, deepThink: false, attachmentCount: 0)
        }
        let shown = run([call(.executing), card(), call(.success)])
        var ledger = TimelineRunLedger()
        ledger.observe(live(shown[0]), now: t0)
        ledger.observe(live(shown[1], approval: "approval-1"), now: t0.addingTimeInterval(1))
        ledger.observe(live(shown[2]), now: t0.addingTimeInterval(4))
        let tools = ledger.record(for: rowID)?.tools ?? []
        #expect(tools.count == 1)
        #expect(tools.first?.call.status == .success)
        #expect(tools.first?.endedAt != nil)
    }
}
