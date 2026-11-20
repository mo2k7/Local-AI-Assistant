//
//  MissionClient.swift
//  AIAgentUI
//
//  The Session 3 requests (docs/mission-protocol.md §2): `mission.*`, `spend.*`, `layout.*`,
//  `run.compare`, `run.report` and `bestof.*`. Replies carry a JSON string in
//  `result.content`; `IPCClient` conforms to `MissionTransport` below.
//
//  Raising or clearing the daily limit loosens the cap: the client runs owner authentication
//  (Touch ID, injected as `ownerAuth`) first and only then sends `owner_authenticated: true`.
//  Lowering it, or setting the first limit, needs no authentication. The budgets for a chat's
//  agents (`spend.helper_caps`) follow the same rule.
//

import Foundation

@MainActor
protocol MissionTransport: AnyObject {
    func sendMissionRPC(method: String, params: [String: AnyCodable]) async throws -> String
}

enum MissionClientError: Error, Equatable {
    case malformedReply(method: String)
}

private struct GroupsReply: Decodable { let groups: [BestOfGroup] }
private struct StoppedReply: Decodable { let stopped: Int }
private struct MessagesReply: Decodable { let messages: [AgentMessage] }
private struct ComparisonsReply: Decodable { let comparisons: [RunComparison] }

@MainActor
final class MissionClient {
    private let transport: MissionTransport
    private let ownerAuth: @MainActor () async throws -> Void

    init(transport: MissionTransport, ownerAuth: @escaping @MainActor () async throws -> Void) {
        self.transport = transport
        self.ownerAuth = ownerAuth
    }

    private func call<Reply: Decodable>(_ method: String, _ params: [String: Any] = [:],
                                        as type: Reply.Type) async throws -> Reply {
        let content = try await transport.sendMissionRPC(method: method,
                                                         params: params.mapValues(AnyCodable.init))
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(content.utf8)) else {
            throw MissionClientError.malformedReply(method: method)
        }
        return reply
    }

    // MARK: A chat's helpers

    /// Stops these helpers (only agents a lead started; audited as the owner's stop).
    func helpersStop(_ ids: [RunID], withChat: Bool = false) async throws -> Int {
        var params: [String: Any] = ["ids": ids]
        if withChat { params["with_chat"] = true }
        return try await call("mission.helpers_stop", params, as: StoppedReply.self).stopped
    }

    /// Ends the lead's waiting collect now: finished answers return, the rest are stopped.
    func helpersContinue(_ ids: [RunID]) async throws -> Int {
        try await call("mission.helpers_continue", ["ids": ids], as: StoppedReply.self).stopped
    }

    /// Every message of these agents' team (agent-written text; shown plain and escaped).
    func agentMessages(_ ids: [RunID]) async throws -> [AgentMessage] {
        try await call("mission.agent_messages", ["ids": ids], as: MessagesReply.self).messages
    }

    // MARK: Mission control and spend

    func snapshot(endedLimit: Int = 50, cursor: String? = nil) async throws -> MissionSnapshot {
        var params: [String: Any] = ["ended_limit": endedLimit]
        if let cursor { params["ended_cursor"] = cursor }
        return try await call("mission.snapshot", params, as: MissionSnapshot.self)
    }

    func spendStatus() async throws -> SpendStatus {
        try await call("spend.status", as: SpendStatus.self)
    }

    /// Raising the limit or turning it off (nil) loosens the cap.
    nonisolated static func isLoosening(_ new: Double?, current: Double?) -> Bool {
        guard let current else { return false }
        guard let new else { return true }
        return new > current
    }

    func setSpendLimit(_ usd: Double?, current: SpendStatus) async throws -> SpendStatus {
        var params: [String: Any] = ["limit_usd": usd.map { $0 as Any } ?? NSNull()]
        let loosening = Self.isLoosening(usd, current: current.limitUSD)
        if loosening {
            try await ownerAuth()
            params["owner_authenticated"] = true
        }
        do {
            return try await call("spend.set_limit", params, as: SpendStatus.self)
        } catch let error as IPCRequestError where !loosening && error.reason == "owner_auth_required" {
            // `current` was stale (another device set or lowered the limit): the backend calls
            // this a loosening. Ask the owner once, then send it again.
            try await ownerAuth()
            params["owner_authenticated"] = true
            return try await call("spend.set_limit", params, as: SpendStatus.self)
        }
    }

    /// The budgets for the agents a chat starts.
    func helperCaps() async throws -> HelperCaps {
        try await call("spend.helper_caps", as: HelperCaps.self)
    }

    /// Lowering applies at once; raising either budget or turning one off asks the owner first.
    func setHelperCaps(_ caps: HelperCaps, current: HelperCaps) async throws -> HelperCaps {
        var params: [String: Any] = ["per_helper_usd": caps.perHelperUSD.map { $0 as Any } ?? NSNull(),
                                     "per_request_usd": caps.perRequestUSD.map { $0 as Any } ?? NSNull()]
        let loosening = caps.loosens(current)
        if loosening {
            try await ownerAuth()
            params["owner_authenticated"] = true
        }
        do {
            return try await call("spend.set_helper_caps", params, as: HelperCaps.self)
        } catch let error as IPCRequestError where !loosening && error.reason == "owner_auth_required" {
            // `current` was stale: ask the owner once, then send it again.
            try await ownerAuth()
            params["owner_authenticated"] = true
            return try await call("spend.set_helper_caps", params, as: HelperCaps.self)
        }
    }

    // MARK: Layouts

    func layout(_ run: RunID) async throws -> RunLayout {
        try await call("layout.get", ["run_id": run], as: RunLayout.self)
    }

    func pin(_ run: RunID) async throws -> RunLayout {
        try await call("layout.pin", ["run_id": run], as: RunLayout.self)
    }

    func unpin(_ run: RunID) async throws -> RunLayout {
        try await call("layout.unpin", ["run_id": run], as: RunLayout.self)
    }

    func undo(_ run: RunID) async throws -> RunLayout {
        try await call("layout.undo", ["run_id": run], as: RunLayout.self)
    }

    func setLayout(_ run: RunID, intent: LayoutIntent) async throws -> RunLayout {
        try await call("layout.set", ["run_id": run, "intent": intent.rawValue], as: RunLayout.self)
    }

    // MARK: Reports and comparison

    func compare(_ a: RunID, _ b: RunID) async throws -> RunComparison {
        try await call("run.compare", ["a": a, "b": b], as: RunComparison.self)
    }

    func report(_ run: RunID) async throws -> RunReportDocument {
        try await call("run.report", ["run_id": run, "format": "markdown"],
                       as: RunReportDocument.self)
    }

    // MARK: Best-of-N

    func bestOfStart(task: String, n: Int, workspaceID: String = "general",
                     mode: AgentMode = .direct, model: String? = nil,
                     approaches: [Approach]? = nil, models: [String?]? = nil,
                     deepThink: Bool = false, edits: Bool = false) async throws -> BestOfGroup {
        var params: [String: Any] = ["task": task, "n": n, "workspace_id": workspaceID,
                                     "mode": mode.rawValue, "deep_think": deepThink]
        if edits { params["edits"] = true }   // only when asked: older backends refuse it
        if let model { params["model"] = model }
        if let approaches { params["approaches"] = approaches.map(\.rawValue) }
        if let models { params["models"] = models.map { $0.map { $0 as Any } ?? NSNull() } }
        return try await call("bestof.start", params, as: BestOfGroup.self)
    }

    func bestOf(_ group: String) async throws -> BestOfGroup {
        try await call("bestof.get", ["group_id": group], as: BestOfGroup.self)
    }

    func bestOfList() async throws -> [BestOfGroup] {
        try await call("bestof.list", as: GroupsReply.self).groups
    }

    func bestOfChoose(_ group: String, run: RunID) async throws -> BestOfGroup {
        try await call("bestof.choose", ["group_id": group, "run_id": run], as: BestOfGroup.self)
    }

    func bestOfCancel(_ group: String) async throws -> BestOfGroup {
        try await call("bestof.cancel", ["group_id": group], as: BestOfGroup.self)
    }

    func bestOfCompare(_ group: String) async throws -> [RunComparison] {
        try await call("bestof.compare", ["group_id": group], as: ComparisonsReply.self).comparisons
    }

    /// What one version changed in its own copy (landing 2).
    func bestOfDiff(_ group: String, run: RunID) async throws -> HeldDiff {
        try await call("bestof.diff", ["group_id": group, "run_id": run], as: HeldDiff.self)
    }

    /// What a group may cost, before it starts.
    func bestOfEstimate(n: Int, model: String?) async throws -> BestOfEstimate {
        var params: [String: Any] = ["n": n]
        if let model { params["model"] = model }
        return try await call("bestof.estimate", params, as: BestOfEstimate.self)
    }

    /// Lands the chosen version's reviewed changes: Touch ID first, then exactly the reviewed
    /// diff (its digest); the backend refuses if the copy changed since.
    func bestOfLand(_ group: String, run: RunID, digest: String) async throws -> BestOfGroup {
        try await ownerAuth()
        return try await call("bestof.choose", ["group_id": group, "run_id": run, "digest": digest,
                                                "owner_authenticated": true], as: BestOfGroup.self)
    }

    /// The whole group as one report: every variant's answer and which one was chosen.
    func bestOfReport(_ group: String) async throws -> RunReportDocument {
        try await call("bestof.report", ["group_id": group], as: RunReportDocument.self)
    }
}

#if os(macOS)
extension IPCClient: MissionTransport {}
#endif
