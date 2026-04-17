//
//  PromptConfigurationJSONHelpers.swift
//  AIAgentCore — Services module (Wave 5 Agent)
//
//  Pure, platform-independent JSON encode/decode helpers shared by
//  the iOS `PromptConfigurationBridge`.  They live in AIAgentCore so
//  they can be unit-tested via `swift test` without importing UIKit,
//  SwiftUI, or the main-app target.
//
//  The bridge in the main app target is a thin wrapper that feeds
//  legacy-typed values (`ChatMessage`, `ToolDeclaration`) through
//  these helpers after converting them into the plain-dictionary shape
//  defined below.  Shape is intentionally dictionary-based so the
//  helpers stay free of the legacy `Sendable` types.
//

import Foundation

/// JSON encode/decode helpers for the prompt configuration bridge.
///
/// The helpers use `JSONSerialization` rather than `Codable` because
/// the call sites must interoperate with iOS types (`ChatMessage`,
/// `ToolDeclaration`) that aren't directly `Codable` today — the
/// bridge first projects them into `[[String: Any]]` of strings /
/// booleans / arrays, then these helpers round-trip the projection.
public enum PromptConfigurationJSONHelpers {

    // MARK: - History

    /// Encode a projected history list into a JSON string.
    ///
    /// Each element is expected to contain:
    /// * `"id"`        — `String`
    /// * `"role"`      — `"user"`, `"model"`, or `"system"`
    /// * `"content"`   — `String`
    /// * `"timestamp"` — ISO-8601 `String`
    ///
    /// Unknown keys are preserved so future fields round-trip cleanly.
    /// Keys are sorted for deterministic output (important for tests).
    public static func encodeHistoryJSON(_ messages: [[String: Any]]) -> String {
        guard !messages.isEmpty else { return "[]" }
        do {
            let data = try JSONSerialization.data(
                withJSONObject: messages,
                options: [.sortedKeys]
            )
            return String(data: data, encoding: .utf8) ?? "[]"
        } catch {
            return "[]"
        }
    }

    /// Decode a JSON string into a list of message dictionaries.
    ///
    /// Returns an empty list on any malformed input.  The contract is
    /// defensive: callers should never propagate a decode error to the
    /// LLM request path because history is a best-effort signal.
    public static func decodeHistoryJSON(_ json: String) -> [[String: Any]] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[]",
              let data = json.data(using: .utf8)
        else {
            return []
        }
        guard let arr = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
            return []
        }
        return arr
    }

    // MARK: - Tools

    /// Encode a projected tool-declaration list into a JSON string.
    ///
    /// Each element is expected to contain:
    /// * `"name"` — `String`
    /// * `"description"` — `String`
    /// * `"parameters"` — nested object with `"type"`, `"properties"`,
    ///   `"required"`.
    ///
    /// Keys are sorted for a stable output: tool declarations are part
    /// of the LLM cache key in some providers, so non-deterministic
    /// ordering costs cache hits.
    public static func encodeToolsJSON(_ tools: [[String: Any]]) -> String {
        guard !tools.isEmpty else { return "[]" }
        do {
            let data = try JSONSerialization.data(
                withJSONObject: tools,
                options: [.sortedKeys]
            )
            return String(data: data, encoding: .utf8) ?? "[]"
        } catch {
            return "[]"
        }
    }

    /// Decode a JSON string into a list of tool-declaration dictionaries.
    public static func decodeToolsJSON(_ json: String) -> [[String: Any]] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[]",
              let data = json.data(using: .utf8)
        else {
            return []
        }
        guard let arr = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
            return []
        }
        return arr
    }
}
