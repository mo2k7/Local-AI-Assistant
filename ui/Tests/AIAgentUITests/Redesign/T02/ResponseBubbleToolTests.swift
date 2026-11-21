import Testing
@testable import AIAgentApp

@Suite("Command activity in assistant replies")
struct ResponseBubbleToolTests {
    private let command = ToolCall(name: "shell", arguments: ["command": .string("pwd")])
    private let other = ToolCall(name: "files", arguments: ["action": .string("info")])

    @Test func onlyRepresentedCommandInvocationsDisappearFromTheReply() {
        let repeatCommand = ToolCall(name: "shell", arguments: command.arguments)
        let calls = ResponseBubblePresentation.timeline.inlineCalls(
            lanes: [command, other, repeatCommand], last: command, representedShellCallIDs: [command.id])
        #expect(calls == [other, repeatCommand])
    }

    @Test func fallbackCallUsesTheSameDisclosureAndApprovalRule() {
        let presentation = ResponseBubblePresentation.timeline
        #expect(presentation.inlineCalls(lanes: [], last: command, representedShellCallIDs: [command.id]).isEmpty)
        #expect(presentation.inlineCalls(lanes: [], last: command, representedShellCallIDs: []) == [command])
        let approval = ToolCall(name: "shell", arguments: ["approval_id": .string("approval-pending")])
        #expect(presentation.inlineCalls(lanes: [], last: approval, representedShellCallIDs: []).isEmpty)
    }

    @Test func ordinaryChatKeepsItsExistingLanesAndLastCallChip() {
        let presentation = ResponseBubblePresentation.chat
        #expect(presentation.inlineCalls(lanes: [command, other], last: command,
                                         representedShellCallIDs: [command.id]) == [command, other])
        #expect(presentation.inlineCalls(lanes: [command], last: command,
                                         representedShellCallIDs: [command.id]) == [command])
        #expect(presentation.inlineCalls(lanes: [command], last: nil, representedShellCallIDs: []).isEmpty)
    }
}
