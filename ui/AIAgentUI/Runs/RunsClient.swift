//
//  RunsClient.swift
//  AIAgentUI
//
//  The `run.*` requests (docs/runs-protocol.md §2). Replies carry a JSON string in
//  `result.content`; `IPCClient` conforms below.
//

import Foundation

@MainActor
protocol RunsClient: AnyObject {
    func startRun(_ spec: RunSpec) async throws -> RunSnapshot
    func stopRun(_ id: RunID) async throws -> RunSnapshot
    func listRuns() async throws -> [RunSnapshot]
    func subscribeRun(_ id: RunID, fromSeq: Int) async throws -> RunSnapshot
    func unsubscribeRun(_ id: RunID) async throws
    func steerRun(_ id: RunID, text: String, how: SteerHow) async throws -> String
    func pinRule(_ id: RunID, rule: String) async throws -> String
    func unpinRule(_ id: RunID, ruleID: String) async throws
    func rewindRun(_ id: RunID, checkpoint: String) async throws -> (run: RunSnapshot, undone: Int)
    /// A stopped or failed run goes on from where it ended, with its whole history (§2.10).
    func resumeRun(_ id: RunID) async throws -> RunSnapshot
    /// Pause after this step (§2.12): it finishes the step it is on, then waits.
    func pauseRun(_ id: RunID) async throws -> RunSnapshot
    /// A paused run goes on (one only asked to pause no longer will).
    func continueRun(_ id: RunID) async throws -> RunSnapshot
    func setRunBudget(_ id: RunID, _ budget: RunBudget) async throws -> RunSnapshot
    func answerRun(_ id: RunID, questionID: String, choice: String) async throws
    /// A run's legacy confirm card (permission, computer-use task): `tool.confirm` by its
    /// prompt id (the card's approval id).
    func confirmRunApproval(_ id: String, approved: Bool) async throws
}

enum RunsClientError: Error, Equatable {
    case malformedReply(method: String)
}

private struct RunReply: Decodable { let run: RunSnapshot }
private struct RunsReply: Decodable { let runs: [RunSnapshot] }
private struct SteerReply: Decodable { let steer_id: String }
private struct RuleReply: Decodable { let rule_id: String }
private struct RewindReply: Decodable { let run: RunSnapshot; let undone: Int }

#if os(macOS)
extension IPCClient: RunsClient {
    private func runRPC<Reply: Decodable>(_ method: String, _ params: [String: AnyCodable],
                                          as type: Reply.Type) async throws -> Reply {
        let content = try await sendRunRPC(method: method, params: params)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw RunsClientError.malformedReply(method: method)
        }
        return reply
    }

    func startRun(_ spec: RunSpec) async throws -> RunSnapshot {
        try await runRPC("run.start", spec.wireParams(), as: RunReply.self).run
    }

    func stopRun(_ id: RunID) async throws -> RunSnapshot {
        try await runRPC("run.stop", ["id": AnyCodable(id)], as: RunReply.self).run
    }

    func listRuns() async throws -> [RunSnapshot] {
        try await runRPC("run.list", [:], as: RunsReply.self).runs
    }

    func subscribeRun(_ id: RunID, fromSeq: Int) async throws -> RunSnapshot {
        try await runRPC("run.subscribe", ["id": AnyCodable(id), "from_seq": AnyCodable(fromSeq)],
                         as: RunReply.self).run
    }

    func unsubscribeRun(_ id: RunID) async throws {
        _ = try await sendRunRPC(method: "run.unsubscribe", params: ["id": AnyCodable(id)])
    }

    func steerRun(_ id: RunID, text: String, how: SteerHow) async throws -> String {
        try await runRPC("run.steer", ["id": AnyCodable(id), "text": AnyCodable(text),
                                       "how": AnyCodable(how.rawValue)], as: SteerReply.self).steer_id
    }

    func pinRule(_ id: RunID, rule: String) async throws -> String {
        try await runRPC("run.pin", ["id": AnyCodable(id), "rule": AnyCodable(rule)],
                         as: RuleReply.self).rule_id
    }

    func unpinRule(_ id: RunID, ruleID: String) async throws {
        _ = try await sendRunRPC(method: "run.unpin", params: ["id": AnyCodable(id), "rule_id": AnyCodable(ruleID)])
    }

    func rewindRun(_ id: RunID, checkpoint: String) async throws -> (run: RunSnapshot, undone: Int) {
        let reply = try await runRPC("run.rewind", ["id": AnyCodable(id), "checkpoint": AnyCodable(checkpoint)],
                                     as: RewindReply.self)
        return (reply.run, reply.undone)
    }

    func resumeRun(_ id: RunID) async throws -> RunSnapshot {
        try await runRPC("run.resume", ["id": AnyCodable(id)], as: RunReply.self).run
    }

    func pauseRun(_ id: RunID) async throws -> RunSnapshot {
        try await runRPC("run.pause", ["id": AnyCodable(id)], as: RunReply.self).run
    }

    func continueRun(_ id: RunID) async throws -> RunSnapshot {
        try await runRPC("run.continue", ["id": AnyCodable(id)], as: RunReply.self).run
    }

    func setRunBudget(_ id: RunID, _ budget: RunBudget) async throws -> RunSnapshot {
        let budgetParams: [String: Any] = [
            "max_tokens": budget.maxTokens as Any? ?? NSNull(),
            "max_seconds": budget.maxSeconds as Any? ?? NSNull(),
            "max_cost_usd": budget.maxCostUSD as Any? ?? NSNull(),
        ]
        return try await runRPC("run.budget", ["id": AnyCodable(id), "budget": AnyCodable(budgetParams)],
                                as: RunReply.self).run
    }

    func answerRun(_ id: RunID, questionID: String, choice: String) async throws {
        _ = try await sendRunRPC(method: "run.answer", params: [
            "id": AnyCodable(id), "question_id": AnyCodable(questionID), "choice": AnyCodable(choice)])
    }

    func confirmRunApproval(_ id: String, approved: Bool) async throws {
        try await confirmToolExecution(requestId: id, approved: approved)
    }
}
#endif
