import Foundation
import Testing
@testable import AIAgentApp

// Each tool call carries the backend's `call_id` on every tool_call message (Session 3, after the
// delegate-spinner bug). The app matches a call's updates on it first; name and arguments are
// the fallback for backends that send none.

private func wire(_ name: String, _ arguments: String, _ status: String, callID: String?) throws -> ToolCall {
    let id = callID.map { #","call_id":"\#($0)""# } ?? ""
    let json = #"{"jsonrpc":"2.0","id":"req-1","type":"tool_call","tool":{"name":"\#(name)","arguments":\#(arguments),"status":"\#(status)"\#(id)}}"#
    return try JSONDecoder().decode(ToolCallResponse.self, from: Data(json.utf8)).toToolCall()
}

@Suite("Tool call ids")
struct ToolCallIDTests {
    @Test func theWireCarriesTheCallID() throws {
        #expect(try wire("files", "{}", "executing", callID: "c-1").callID == "c-1")
        #expect(try wire("files", "{}", "executing", callID: nil).callID == nil)
    }

    /// Two identical calls in parallel: each completion finishes its own call, in any order.
    @Test func identicalParallelCallsFinishByTheirOwnID() throws {
        let args = #"{"url":"https://a.example"}"#
        var lanes: [ToolCall] = []
        lanes = ToolLaneBoard.apply(lanes, incoming: try wire("browse_web", args, "executing", callID: "c-1"))
        lanes = ToolLaneBoard.apply(lanes, incoming: try wire("browse_web", args, "executing", callID: "c-2"))
        lanes = ToolLaneBoard.apply(lanes, incoming: try wire("browse_web", args, "success", callID: "c-1"))
        #expect(lanes.map(\.status) == [.success, .executing])
        #expect(lanes.map(\.callID) == ["c-1", "c-2"])
    }

    /// Any completion that adds a key stays one call when the ids match (no table needed).
    @Test func aCompletionThatAddsAKeyIsTheSameCall() throws {
        var lanes = ToolLaneBoard.apply([], incoming: try wire("files", #"{"path":"a"}"#, "executing", callID: "c-9"))
        lanes = ToolLaneBoard.apply(lanes, incoming: try wire("files", #"{"path":"a","undo_token":"u-1"}"#,
                                                              "success", callID: "c-9"))
        #expect(lanes.count == 1 && lanes[0].status == .success)
        #expect(lanes[0].stringArgument("undo_token") == "u-1")
        // Different ids are different calls, even with equal names and arguments.
        let other = try wire("files", #"{"path":"a"}"#, "success", callID: "c-10")
        #expect(!lanes[0].isSameCall(as: other))
        #expect(lanes[0].merged(with: other).id != lanes[0].id)
    }

    @Test func withoutIDsTheOldMatchingStillApplies() throws {
        var lanes = ToolLaneBoard.apply([], incoming: try wire("files", #"{"path":"a"}"#, "executing", callID: nil))
        lanes = ToolLaneBoard.apply(lanes, incoming: try wire("files", #"{"path":"a"}"#, "success", callID: nil))
        #expect(lanes.count == 1 && lanes[0].status == .success)
    }
}
