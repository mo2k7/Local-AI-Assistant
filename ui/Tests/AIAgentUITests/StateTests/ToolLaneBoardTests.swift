import Foundation
import Testing
@testable import AIAgentApp

private func web(_ url: String, _ status: ToolCallStatus) -> ToolCall {
    ToolCall(name: "browse_web", arguments: ["url": .string(url)], status: status)
}

@Test
func parallelCallsOfOneToolShareALaneAndKeepTheirOwnStatus() {
    var calls: [ToolCall] = []
    calls = ToolLaneBoard.apply(calls, incoming: web("https://a.example/x", .executing))
    calls = ToolLaneBoard.apply(calls, incoming: web("https://b.example/y", .executing))
    calls = ToolLaneBoard.apply(calls, incoming: web("https://a.example/x", .success))

    #expect(calls.count == 2)
    #expect(calls.map(\.status) == [.success, .executing])
    let lanes = ToolLaneBoard.lanes(calls)
    #expect(lanes.map(\.name) == ["browse_web"])
    #expect(lanes.first?.runningCount == 1)
}

@Test
func lanesFollowFirstAppearanceOfEachTool() {
    let calls = [
        ToolCall(name: "shell", arguments: ["command": .string("ls")], status: .success),
        web("https://a.example", .success),
        ToolCall(name: "shell", arguments: ["command": .string("pwd")], status: .success),
    ]
    let lanes = ToolLaneBoard.lanes(calls)
    #expect(lanes.map(\.name) == ["shell", "browse_web"])
    #expect(lanes.first?.calls.count == 2)
}

@Test
func aFinishedCallRunAgainIsANewChip() {
    var calls = ToolLaneBoard.apply([], incoming: web("https://a.example", .success))
    calls = ToolLaneBoard.apply(calls, incoming: web("https://a.example", .executing))
    #expect(calls.count == 2)
}

@Test
func approvalCardsNeverBecomeChips() {
    let card = ToolCall(name: "shell", arguments: ["approval_id": .string("approval-1")],
                        status: .pending)
    #expect(ToolLaneBoard.apply([], incoming: card).isEmpty)
}

@Test
func chipLabelPrefersTheHost() {
    #expect(ToolLaneBoard.label(for: web("https://developer.apple.com/vz", .success))
        == "developer.apple.com")
    let query = ToolCall(name: "browse_web", arguments: ["query": .string("swift vz")])
    #expect(ToolLaneBoard.label(for: query) == "swift vz")
}

@Test
func chipLabelShowsAWebSearchQuery() {
    let search = ToolCall(name: "browse_web", arguments: ["search_query": .string("kotlinlang tagline")])
    #expect(ToolLaneBoard.label(for: search) == "kotlinlang tagline")
}
