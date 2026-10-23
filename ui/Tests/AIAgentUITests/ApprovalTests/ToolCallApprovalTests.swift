import Foundation
import Testing
@testable import AIAgentApp

@Test func approvalCardIsRecognisedWithFullDetail() {
    let detail = String(repeating: "x", count: 5000)
    let call = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-123"),
        "title": .string("Run command"),
        "detail": .string(detail),
        "reasons": .array([.string("network"), .int(3)]),
    ])
    #expect(call.isApprovalRequest)
    #expect(call.approvalId == "approval-123")
    #expect(call.approvalTitle == "Run command")
    #expect(call.approvalDetail.count == 5000)
    #expect(call.approvalReasons == ["network"])
}

@Test func ordinaryToolCallsAreNotApprovals() {
    #expect(!ToolCall(name: "shell", arguments: ["command": .string("ls")]).isApprovalRequest)
    // Only backend-minted ids count; a model-chosen argument can't raise a card.
    #expect(!ToolCall(name: "shell", arguments: ["approval_id": .string("mine")]).isApprovalRequest)
}
