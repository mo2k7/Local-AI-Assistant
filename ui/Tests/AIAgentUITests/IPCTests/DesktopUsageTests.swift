import Foundation
import Testing
@testable import AIAgentApp

@Test func desktopUsageDecodesUnknownFieldsWithoutInventingZero() throws {
    let payload = Data(#"{"jsonrpc":"2.0","id":"r","type":"result","result":{"content":"ok","usage":{"model_calls":1,"calls_reported":1,"model":"gemini-test","tokens_in":12,"tokens_thinking":7,"duration_ms":500,"mode":"plan","deep_think":true}}}"#.utf8)
    let result = try JSONDecoder().decode(ResultResponse.self, from: payload)
    #expect(result.result?.usage?.tokensIn == 12)
    #expect(result.result?.usage?.tokensOut == nil)
    #expect(result.result?.usage?.tokensThinking == 7)
    #expect(result.result?.usage?.duration == 0.5)
}

@Test func desktopDeadlineRejectsZeroAndNegative() {
    #expect(RunEventMapper.deadline(from: .int(0)) == nil)
    #expect(RunEventMapper.deadline(from: .int(-1)) == nil)
}

@Test func desktopHostResolutionRejectsUnknownDecisions() {
    #expect(RunEventMapper.hostApprovalDecision("disconnected") == .deny)
    #expect(RunEventMapper.hostApprovalDecision("timedOut") == .timedOut)
    #expect(RunEventMapper.hostApprovalDecision("model-says-approved") == nil)
}

@Test func desktopUsageDispatchesBeforeCompletionAndStaysOnItsRun() throws {
    let response = try JSONDecoder().decode(ResultResponse.self, from: Data(#"{"jsonrpc":"2.0","id":"r","type":"result","result":{"content":"ok","usage":{"model":"test","tokens_in":12,"tokens_out":3,"tokens_thinking":1}}}"#.utf8))
    let dispatcher = MessageDispatcher()
    var order: [String] = []
    dispatcher.onResultUsage = { id, usage in
        #expect(id == "r" && usage?.tokensIn == 12)
        order.append("usage")
    }
    dispatcher.onComplete = { _, _ in order.append("complete") }
    dispatcher.dispatch(.result(response))
    #expect(order == ["usage", "complete"])

    let row = UUID()
    var live = TimelineLiveSnapshot(streamingRowID: row, status: .thinking, toolCall: nil,
        pendingApprovalID: nil, isCancellationInFlight: false, isConnected: true,
        mode: .direct, deepThink: false, attachmentCount: 0)
    var ledger = TimelineRunLedger()
    ledger.observe(live, now: Date(timeIntervalSince1970: 100))
    live.usage = response.result?.usage
    live.streamingRowID = nil
    live.status = .complete
    ledger.observe(live, now: Date(timeIntervalSince1970: 101))
    #expect(ledger.record(for: row)?.usage?.timelineLine == "16 tokens · test")
}
