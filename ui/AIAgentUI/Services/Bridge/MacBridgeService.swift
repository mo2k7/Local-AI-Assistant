#if os(macOS)
import AgentVM
import Foundation

/// The Mac side of the `mac` bridge (agent environment, Phase F3). agentd's stamped call
/// arrives from the VM (BridgeRelay checked the stamp); the backend redeems the one-time
/// ticket for that run and those exact words and decides by the owner's mode, asking on a
/// card or with Touch ID when the policy says so (`bridge.redeem`). Only what the backend
/// allowed is carried out, by `HostActionExecutor`, which re-checks paths at use. If the
/// backend can't be reached the call is refused: nothing acts on the app's say alone.
@MainActor
final class MacBridgeService {
    static let shared = MacBridgeService()

    typealias Redeem = @MainActor ([String: Any]) async throws -> String
    typealias Roots = @MainActor (String) -> [String]?

    private let redeem: Redeem
    private let roots: Roots
    private let executor: HostActionExecutor

    init(redeem: @escaping Redeem = MacBridgeService.backendRedeem,
         roots: @escaping Roots = { ShellBridgeLink.rootsForRun?($0) },
         executor: HostActionExecutor = HostActionExecutor()) {
        self.redeem = redeem
        self.roots = roots
        self.executor = executor
    }

    static func backendRedeem(_ params: [String: Any]) async throws -> String {
        guard let ipc = ShellBridgeLink.ipc else { throw CocoaError(.featureUnsupported) }
        return try await ipc.sendBridgeRedeem(params)
    }

    func handle(_ request: BridgeRequest, services: ServiceRelay?) async -> BridgeReply {
        guard let ticket = (try? JSONSerialization.jsonObject(with: request.ticket)) as? [String: Any] else {
            return .refused("mac: malformed ticket")
        }
        let answer: String
        do {
            var params: [String: Any] = ["run_id": request.runId, "argv": request.argv, "ticket": ticket]
            if let cwd = request.cwd { params["cwd"] = cwd }  // the backend decides where it may start
            answer = try await redeem(params)
        } catch {
            return .refused("mac: the agent's backend didn't answer, so nothing ran", code: 127)
        }
        guard let decision = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any],
              let ok = decision["ok"] as? Bool else {
            return .refused("mac: the backend's answer was malformed, so nothing ran", code: 127)
        }
        guard ok else {
            return .refused(decision["reason"] as? String ?? "mac: the call was refused")
        }
        guard let route = decision["route"] as? String else {
            return .refused("mac: the backend's answer was malformed, so nothing ran", code: 127)
        }
        var plan: HostActionExecutor.OpenPlan?
        if let open = decision["open"] as? [String: Any] {
            guard let raw = open["kind"] as? String, let kind = HostActionExecutor.OpenPlan.Kind(rawValue: raw),
                  let target = open["target"] as? String else {
                return .refused("mac: the backend's answer was malformed, so nothing ran", code: 127)
            }
            plan = HostActionExecutor.OpenPlan(kind: kind, target: target)
        }
        return await executor.execute(route: route, argv: request.argv, open: plan, stdin: request.stdin,
                                      runId: request.runId, roots: roots(request.runId), services: services,
                                      cwd: decision["cwd"] as? String,
                                      shareRoots: decision["share_roots"] as? [String] ?? [])
    }

    /// The VM command ended: host commands its `mac` calls started end with it.
    func runEnded(_ runId: String) async {
        await FullAccessHelper.shared.stop(vmRunId: runId)
        await HiddenMac.shared.stop(vmRunId: runId)
    }
}
#endif
