//
//  IOSToolExecutor+AIAgentCore.swift
//  AIAgentUI — Services (iOS)
//
//  Wave 5 — conforms the existing `IOSToolExecutor` to
//  `AIAgentCore.ToolExecutorProtocol`.  The real tool dispatch lives
//  in `IOSToolExecutor.execute(name:arguments:) -> [String: Any]`;
//  this extension adapts the signature to the contract
//  (`execute(tool:args:sessionID:) async throws -> String`) by
//  JSON-serializing the result dictionary.
//
//  PermissionBroker routing (spec §5.10 bypass defence):
//  The engine wraps every `ToolExecutorProtocol` it owns in a
//  `ToolExecutorBrokerAdapter` (see
//  `AIAgentCore/Services/ToolExecutorBrokerAdapter.swift`), which is
//  the single choke-point where `PermissionBroker.authorize(...)` is
//  invoked before the underlying tool runs.  This conformance does
//  NOT invoke the broker directly — that is deliberately the engine's
//  responsibility.  If the executor authorized itself it would
//  double-gate legitimate resume paths and create a second code path
//  that could diverge from the broker's policy.  Passing this
//  conformance to the engine (via `SiriAgentEngine(toolExecutor:)`)
//  routes every call through the broker-wrapping adapter, which is
//  the behaviour Wave 3 codified.
//

#if os(iOS)

import Foundation
import AIAgentCore

// `IOSToolExecutor` is a `@MainActor final class`.  `ToolExecutorProtocol`
// is `Sendable` and non-isolated, so we need a `nonisolated` entry point
// that hops to the main actor.  Swift allows a main-actor-isolated async
// call to be awaited from a non-isolated async context — the runtime
// inserts the hop implicitly.

@available(iOS 17.0, *)
extension IOSToolExecutor: ToolExecutorProtocol {

    /// Contract-typed execute.  Delegates to the existing main-actor
    /// dispatch and JSON-serializes the resulting dictionary.
    ///
    /// - Parameters:
    ///   - tool: Tool name (matches `IOSToolExecutor.execute`'s `name`).
    ///   - args: JSON-decoded argument dictionary.  Pre-serialized to
    ///     a JSON string across the actor hop so we avoid shipping a
    ///     non-`Sendable` `[String: Any]` through the boundary.
    ///   - sessionID: Session identifier.  Not used by the legacy
    ///     executor today; reserved for future per-session scoping.
    ///
    /// - Returns: JSON string representation of the result dictionary.
    ///   On serialization failure we fall back to `"{}"` rather than
    ///   throw — tool results are opaque to the engine and an empty
    ///   object is the safest neutral value.
    public nonisolated func execute(
        tool: String,
        args: [String: Any],
        sessionID: UUID
    ) async throws -> String {
        _ = sessionID  // Reserved for future per-session scoping.

        // Pre-serialize args to a JSON string so nothing non-Sendable
        // crosses the actor boundary.
        let argsJSON = Self.serializeArgs(args)

        // Await the main-actor dispatch.  Swift inserts the isolation
        // hop automatically because we're an `async` function calling
        // a `@MainActor async` method.
        return await Self.executeOnMainActor(tool: tool, argsJSON: argsJSON)
    }

    // MARK: - Main-actor dispatch

    @MainActor
    private static func executeOnMainActor(tool: String, argsJSON: String) async -> String {
        let rawArgs: [String: Any]
        if argsJSON == "{}" {
            rawArgs = [:]
        } else if let data = argsJSON.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
            rawArgs = obj
        } else {
            rawArgs = [:]
        }

        let resultDict = await IOSToolExecutor.shared.execute(
            name: tool,
            arguments: rawArgs
        )

        return serializeResult(resultDict)
    }

    // MARK: - Serialization helpers

    private nonisolated static func serializeArgs(_ args: [String: Any]) -> String {
        guard !args.isEmpty else { return "{}" }
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(
                  withJSONObject: args,
                  options: [.sortedKeys]
              ),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    @MainActor
    private static func serializeResult(_ result: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(
                  withJSONObject: result,
                  options: [.sortedKeys]
              ),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }
}

#endif
