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

@Test func approvalRiskOfferAlwaysAndOwnerAuthAreParsed() {
    let call = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-1"),
        "risk": .string("medium"),
        "offers_always": .bool(true),
        "requires_owner_auth": .bool(true),
    ])
    #expect(call.approvalRisk == .medium)
    #expect(call.approvalOffersAlways)
    #expect(call.approvalRequiresOwnerAuth)
}

@Test func approvalFlagsFailClosedWhenMissingOrMalformed() {
    let bare = ToolCall(name: "shell", arguments: ["approval_id": .string("approval-1")])
    #expect(bare.approvalRisk == .high)          // unknown risk: no keyboard, no shortcuts
    #expect(!bare.approvalOffersAlways)          // "always" only when offered
    #expect(bare.approvalRequiresOwnerAuth)      // unknown: ask for Touch ID rather than skip it
    let odd = ToolCall(name: "shell", arguments: [
        "approval_id": .string("approval-1"),
        "risk": .int(1),
        "offers_always": .string("true"),
    ])
    #expect(odd.approvalRisk == .high)
    #expect(!odd.approvalOffersAlways)
}
