import Foundation
import Testing
@testable import AIAgentApp

/// Session 7 (M10 rollout): Settings › Model › Speed and Cost against `arch.flags` (protocol §2).
@MainActor
private final class FakeOptimizations: OptimizationClient {
    var calls: [(String, [String: AnyCodable])] = []
    var reply = ""
    var failure: Error?

    func optimizationRPC(_ method: String, _ params: [String: AnyCodable]) async throws -> String {
        calls.append((method, params))
        if let failure { throw failure }
        return reply
    }
}

private func flag(_ name: String, enabled: Bool, available: Bool = true, forced: Bool = false,
                  stopped: String = "") -> String {
    #"{"name":"\#(name)","label":"L \#(name)","why":"Why \#(name)","enabled":\#(enabled),"default":true,"set":\#(enabled),"available":\#(available),"forced_off":\#(forced),"stopped_reason":"\#(stopped)"}"#
}

@MainActor
@Suite struct OptimizationFlagsTests {
    @Test func eachSwitchSaysWhyAndOnlyMovesWhenItCan() async {
        let client = FakeOptimizations()
        client.reply = #"{"flags":[\#(flag("a", enabled: true)),\#(flag("b", enabled: false, available: false)),\#(flag("c", enabled: false, forced: true)),\#(flag("d", enabled: false, stopped: "ValueError while compacting"))]}"#
        let model = OptimizationFlagsModel(client: client)
        await model.load()
        #expect(model.loaded && model.flags.map(\.name) == ["a", "b", "c", "d"])
        #expect(model.flags[0].canSwitch && model.flags[0].detail == "Why a")
        #expect(!model.flags[1].canSwitch)                      // not built: can't be switched
        #expect(!model.flags[2].canSwitch && model.flags[2].detail == OptimizationCopy.forcedOff)
        #expect(model.flags[3].canSwitch && model.flags[3].detail == OptimizationCopy.stopped)
        #expect(!model.flags[3].detail.contains("ValueError"))   // never the internal reason

        await model.set(model.flags[1], on: true)               // refused locally
        await model.set(model.flags[2], on: true)
        #expect(client.calls.map(\.0) == ["arch.flags"])
        client.reply = #"{"flags":[\#(flag("a", enabled: false))]}"#
        await model.set(model.flags[0], on: false)
        #expect(client.calls.last?.0 == "arch.flags_set")
        #expect(client.calls.last?.1["name"]?.value as? String == "a")
        #expect(client.calls.last?.1["enabled"]?.value as? Bool == false)
        #expect(model.flags.first?.enabled == false)             // the backend's answer is shown
    }

    @Test func aFailedChangeSaysSoAndKeepsTheState() async {
        let client = FakeOptimizations()
        client.reply = #"{"flags":[\#(flag("a", enabled: true))]}"#
        let model = OptimizationFlagsModel(client: client)
        await model.load()
        client.failure = IPCRequestError.disconnected
        await model.set(model.flags[0], on: false)
        #expect(model.message == OptimizationCopy.failed && model.flags[0].enabled)
    }

    @Test func anOlderBackendWithoutAvailabilityStillLoads() async throws {
        let json = #"{"name":"a","label":"L","why":"W","enabled":true,"default":true,"set":true,"forced_off":false,"stopped_reason":""}"#
        let decoded = try JSONDecoder().decode(OptimizationFlag.self, from: Data(json.utf8))
        #expect(decoded.available && decoded.canSwitch)
    }
}
