//
//  PromptConfigurationBridge.swift
//  AIAgentUI — Services (iOS)
//
//  Wave 5 translation layer that bridges between AIAgentCore's
//  contract-typed `PromptConfigurationContract` / `LLMStreamEvent`
//  and the legacy domain types `PromptConfiguration` / `StreamEvent`
//  that the existing `IOSGeminiService` already understands.
//
//  The real work — JSON encode/decode — lives in AIAgentCore
//  (`PromptConfigurationJSONHelpers`) so it can be unit-tested via
//  `swift test`.  This file wires the helpers to the legacy iOS types.
//
//  Spec refs: `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §1.3 (file migration plan — option 3b adapter shim),
//  §10 (error mapping — malformed payloads must not crash the path).
//

#if os(iOS)

import Foundation
import AIAgentCore

@available(iOS 17.0, *)
enum PromptConfigurationBridge {

    // MARK: - Contract → legacy

    /// Translate an AIAgentCore `PromptConfigurationContract` into
    /// the legacy `PromptConfiguration` that `IOSGeminiService.sendPrompt`
    /// consumes.  Pure function — no side effects, no defaults leak.
    static func toLegacy(_ contract: PromptConfigurationContract) -> PromptConfiguration {
        PromptConfiguration(
            text: contract.text,
            model: contract.model,
            sessionId: contract.sessionID.uuidString,
            memoryMode: nil,
            executionMode: contract.executionMode,
            history: decodeHistory(contract.historyJSON),
            systemInstruction: contract.systemInstruction.isEmpty ? nil : contract.systemInstruction,
            tools: decodeTools(contract.toolsJSON),
            inputPaths: [],
            verbosity: contract.verbosity,
            presentationStyle: "readable_pro",
            streamingAnimation: "wave_reveal",
            browseProfile: contract.browseProfile,
            deepThink: contract.deepThink,
            correlationId: contract.sessionID.uuidString
        )
    }

    // MARK: - Legacy → contract (stream events)

    /// Translate a legacy `StreamEvent` from `IOSGeminiService` into
    /// the contract-typed `LLMStreamEvent` the engine consumes.
    ///
    /// Serialization rules:
    /// * `toolCall` — args are JSON-encoded as `{key: value, ...}`.
    ///   `AnySendable` values are unwrapped via their underlying Swift
    ///   value before encoding.
    /// * `toolResult` — content is passed through unchanged; the
    ///   executor is responsible for emitting a JSON string.
    static func toLLMStreamEvent(_ legacy: StreamEvent) -> LLMStreamEvent {
        switch legacy {
        case .text(let delta):
            return .text(delta: delta)

        case .toolCall(let call):
            let argsJSON = encodeArgs(call.arguments)
            let status = call.status ?? "executing"
            return .toolCall(name: call.name, argsJSON: argsJSON, status: status)

        case .toolResult(let name, let content):
            return .toolResult(name: name, resultJSON: content)

        case .statusUpdate(let status, let detail):
            // Legacy shape uses `status` as a string label rather than
            // a tool name, but the contract's `tool` field is the
            // closest semantic match.  Keep both strings so the engine
            // can distinguish.
            return .statusUpdate(tool: status.isEmpty ? nil : status, detail: detail)

        case .complete(let finalContent):
            return .complete(finalContent: finalContent)

        case .error(let message):
            return .error(message: message)

        case .cancelled:
            return .cancelled
        }
    }

    // MARK: - History helpers

    /// Decode an AIAgentCore history JSON string into legacy `ChatMessage`s.
    ///
    /// Tolerates missing fields — if a record's role is unparseable we
    /// drop that record rather than fail the entire conversion, because
    /// history is a best-effort signal (see spec §10 hygiene rule).
    private static func decodeHistory(_ json: String) -> [ChatMessage] {
        let records = PromptConfigurationJSONHelpers.decodeHistoryJSON(json)
        return records.compactMap { record -> ChatMessage? in
            guard let roleString = record["role"] as? String,
                  let role = ChatRole(rawValue: roleString),
                  let content = record["content"] as? String,
                  !content.isEmpty
            else {
                return nil
            }
            let id = (record["id"] as? String) ?? UUID().uuidString
            let timestamp = parseTimestamp(record["timestamp"] as? String) ?? Date()
            return ChatMessage(id: id, role: role, content: content, timestamp: timestamp)
        }
    }

    /// Encode a list of legacy `ChatMessage`s into the history JSON
    /// shape AIAgentCore expects.  Provided for the reverse direction
    /// (call sites that want to send a legacy history through the
    /// contract — e.g. future handoff replay).
    ///
    /// Internal (not `public`) because `ChatMessage` is an internal
    /// main-app type; a public signature would leak an internal name.
    static func encodeHistory(_ messages: [ChatMessage]) -> String {
        let iso = ISO8601DateFormatter()
        let records: [[String: Any]] = messages.map { m in
            [
                "id": m.id,
                "role": m.role.rawValue,
                "content": m.content,
                "timestamp": iso.string(from: m.timestamp),
            ]
        }
        return PromptConfigurationJSONHelpers.encodeHistoryJSON(records)
    }

    // MARK: - Tool helpers

    /// Decode an AIAgentCore tools JSON string into legacy
    /// `ToolDeclaration`s.  Records with a missing `name` are dropped.
    private static func decodeTools(_ json: String) -> [ToolDeclaration] {
        let records = PromptConfigurationJSONHelpers.decodeToolsJSON(json)
        return records.compactMap { record -> ToolDeclaration? in
            guard let name = record["name"] as? String, !name.isEmpty else {
                return nil
            }
            let description = (record["description"] as? String) ?? ""
            let params = (record["parameters"] as? [String: Any]) ?? [:]
            return ToolDeclaration(
                name: name,
                description: description,
                parameters: decodeParameters(params)
            )
        }
    }

    private static func decodeParameters(_ dict: [String: Any]) -> ToolParameters {
        let propsDict = (dict["properties"] as? [String: Any]) ?? [:]
        let required = (dict["required"] as? [String]) ?? []
        var props: [String: ToolProperty] = [:]
        for (key, raw) in propsDict {
            guard let obj = raw as? [String: Any] else { continue }
            let type = (obj["type"] as? String) ?? "string"
            let desc = (obj["description"] as? String) ?? ""
            let enumValues = obj["enum"] as? [String]
            let items = (obj["items"] as? [String: Any]).flatMap { itemDict -> ToolPropertyItems? in
                guard let itemType = itemDict["type"] as? String else { return nil }
                return ToolPropertyItems(type: itemType)
            }
            props[key] = ToolProperty(
                type: type,
                description: desc,
                enumValues: enumValues,
                items: items
            )
        }
        return ToolParameters(properties: props, required: required)
    }

    /// Encode a list of legacy `ToolDeclaration`s into the tools JSON
    /// shape AIAgentCore expects.  Useful when the main-app code path
    /// wants to hand a legacy tool registry to a contract-typed
    /// consumer.
    ///
    /// Internal (not `public`) because `ToolDeclaration` is an
    /// internal main-app type.
    static func encodeTools(_ tools: [ToolDeclaration]) -> String {
        let records: [[String: Any]] = tools.map { tool in
            var propsDict: [String: Any] = [:]
            for (key, prop) in tool.parameters.properties {
                var entry: [String: Any] = [
                    "type": prop.type,
                    "description": prop.description,
                ]
                if let enumValues = prop.enumValues {
                    entry["enum"] = enumValues
                }
                if let items = prop.items {
                    entry["items"] = ["type": items.type]
                }
                propsDict[key] = entry
            }
            return [
                "name": tool.name,
                "description": tool.description,
                "parameters": [
                    "type": tool.parameters.type,
                    "properties": propsDict,
                    "required": tool.parameters.required,
                ],
            ]
        }
        return PromptConfigurationJSONHelpers.encodeToolsJSON(records)
    }

    // MARK: - Arg encoding for toolCall events

    /// Encode an `[String: AnySendable]` argument dictionary into a
    /// JSON string.  Returns `"{}"` on any serialization failure.
    private static func encodeArgs(_ args: [String: AnySendable]) -> String {
        guard !args.isEmpty else { return "{}" }
        var plain: [String: Any] = [:]
        for (k, v) in args {
            plain[k] = v.value
        }
        guard JSONSerialization.isValidJSONObject(plain),
              let data = try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    // MARK: - Timestamp parsing

    /// Fault-tolerant ISO-8601 parse.  Returns nil on any failure so
    /// the caller can fall back to `Date()`.
    private static func parseTimestamp(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        // Try fractional seconds first (more common in our encoded output),
        // then plain ISO-8601.
        let formatters: [ISO8601DateFormatter] = [
            {
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return f
            }(),
            ISO8601DateFormatter(),
        ]
        for f in formatters {
            if let date = f.date(from: raw) {
                return date
            }
        }
        return nil
    }
}

#endif
