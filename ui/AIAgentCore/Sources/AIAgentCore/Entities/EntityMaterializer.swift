//
//  EntityMaterializer.swift
//  AIAgentCore — Entities module (Phase 2 P2.2)
//
//  Pure function mapping a session's ``ToolCallRecord`` history into
//  typed ``AgentResultEntity`` values consumed by
//  ``AgentResultStore``.
//
//  Tool → entity mapping (keyed by `ToolCallRecord.tool`):
//
//  | `tool`           | Output                              |
//  |------------------|-------------------------------------|
//  | `search_files`   | one `SearchResultEntity` per candidate |
//  | `read_document`  | single `DocumentEntity`             |
//  | `manage_notes`   | `NoteEntity` for create / update    |
//  | `browse_web`     | one `WebResultEntity` per hit       |
//
//  Unknown tool names produce an empty result — this is not an
//  error.  Malformed JSON is also silently skipped; in DEBUG builds
//  the reason is logged via `print` so we can triage materialisation
//  gaps during iteration without spamming release logs.
//
//  The materializer does not currently need the full tool response
//  JSON — `ToolCallRecord.summary` is the structured payload produced
//  by `IOSToolExecutor` (Wave 3).  We parse `summary` as JSON when
//  possible and fall through otherwise.  An additional convenience
//  overload accepts an explicit `[UUID: String]` payload map keyed by
//  `ToolCallRecord.id` for callers that retain raw tool output out-of-
//  band.
//

import Foundation

// MARK: - EntityMaterializer

/// Pure, stateless converter from tool-result records to typed
/// entities.
@available(iOS 16.0, macOS 13.0, *)
public enum EntityMaterializer {

    /// Parse a session's recorded tool calls into typed entities.
    ///
    /// - Parameters:
    ///   - toolResults: Records produced by ``ProgressStore`` over the
    ///     life of a session (accessed via
    ///     `ProgressStore.shared.session(id:)?.toolResults`).
    ///   - sessionID: Session identifier associated with every
    ///     emitted entity.
    ///   - capturedAt: Timestamp stamped on each produced entity.
    ///     Defaults to `Date()`; tests inject a deterministic value.
    ///   - payloadsByRecordID: Optional map of raw JSON payload strings
    ///     keyed by `ToolCallRecord.id`, for when tool output is
    ///     retained out-of-band rather than stuffed into
    ///     `ToolCallRecord.summary`.
    /// - Returns: Flat collection of typed entities.  Order follows
    ///   the order of `toolResults`; within a single multi-candidate
    ///   record, order follows the source JSON array.
    public static func materialize(
        toolResults: [ToolCallRecord],
        sessionID: UUID,
        capturedAt: Date = Date(),
        payloadsByRecordID: [UUID: String] = [:]
    ) -> [any AgentResultEntity] {
        var out: [any AgentResultEntity] = []
        for record in toolResults {
            let payload = payloadsByRecordID[record.id] ?? record.summary
            out.append(contentsOf: materialize(
                tool: record.tool,
                payload: payload,
                sessionID: sessionID,
                capturedAt: capturedAt
            ))
        }
        return out
    }

    /// Single-record variant.  Exposed for callers that have the
    /// tool name + raw payload available but do not hold the
    /// originating ``ToolCallRecord`` (e.g. streaming from
    /// ``AgentEvent``).
    public static func materialize(
        tool: String,
        payload: String,
        sessionID: UUID,
        capturedAt: Date
    ) -> [any AgentResultEntity] {
        guard let json = parseJSON(payload) else {
            debugLog("skip; payload is not JSON for tool '\(tool)'")
            return []
        }
        switch tool {
        case "search_files":
            return searchResults(from: json, sessionID: sessionID, capturedAt: capturedAt)
        case "read_document":
            return document(from: json, sessionID: sessionID, capturedAt: capturedAt)
        case "manage_notes":
            return note(from: json, sessionID: sessionID, capturedAt: capturedAt)
        case "browse_web":
            return webResults(from: json, sessionID: sessionID, capturedAt: capturedAt)
        default:
            return []
        }
    }

    // MARK: - search_files

    /// Expected shape:
    ///
    /// ```json
    /// { "candidates": [ { "path": "...", "filename": "...", "preview": "..." }, ... ] }
    /// ```
    ///
    /// `filename` falls back to `lastPathComponent` of `path` if the
    /// tool omits it.  `preview` is optional.
    private static func searchResults(
        from json: Any,
        sessionID: UUID,
        capturedAt: Date
    ) -> [any AgentResultEntity] {
        guard let root = json as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]]
        else {
            debugLog("skip search_files; missing 'candidates' array")
            return []
        }
        return candidates.compactMap { c -> SearchResultEntity? in
            guard let path = c["path"] as? String else { return nil }
            let filename = (c["filename"] as? String)
                ?? (path as NSString).lastPathComponent
            let snippet = c["preview"] as? String ?? c["snippet"] as? String
            return SearchResultEntity(
                path: path,
                filename: filename,
                snippetPreview: snippet,
                sessionID: sessionID,
                capturedAt: capturedAt
            )
        }
    }

    // MARK: - read_document

    /// Expected shape:
    ///
    /// ```json
    /// { "path": "...", "filename": "...", "preview": "..." }
    /// ```
    private static func document(
        from json: Any,
        sessionID: UUID,
        capturedAt: Date
    ) -> [any AgentResultEntity] {
        guard let root = json as? [String: Any],
              let path = root["path"] as? String
        else {
            debugLog("skip read_document; missing 'path'")
            return []
        }
        let filename = (root["filename"] as? String)
            ?? (path as NSString).lastPathComponent
        let preview = root["preview"] as? String
        return [
            DocumentEntity(
                path: path,
                filename: filename,
                preview: preview,
                sessionID: sessionID,
                capturedAt: capturedAt
            )
        ]
    }

    // MARK: - manage_notes

    /// Expected shape for create / update:
    ///
    /// ```json
    /// { "action": "create"|"update",
    ///   "title": "...",
    ///   "bodyPreview": "...",
    ///   "externalID": "..." }
    /// ```
    ///
    /// Other actions (e.g. list / delete) produce no entity — we only
    /// materialize records the user can plausibly reference later.
    private static func note(
        from json: Any,
        sessionID: UUID,
        capturedAt: Date
    ) -> [any AgentResultEntity] {
        guard let root = json as? [String: Any] else {
            debugLog("skip manage_notes; payload is not an object")
            return []
        }
        let action = (root["action"] as? String)?.lowercased() ?? ""
        guard action == "create" || action == "update" else { return [] }
        guard let title = root["title"] as? String else {
            debugLog("skip manage_notes; missing 'title'")
            return []
        }
        let body = root["bodyPreview"] as? String ?? root["body"] as? String
        let externalID = root["externalID"] as? String ?? root["id"] as? String
        return [
            NoteEntity(
                title: title,
                bodyPreview: body,
                externalID: externalID,
                sessionID: sessionID,
                capturedAt: capturedAt
            )
        ]
    }

    // MARK: - browse_web

    /// Expected shape:
    ///
    /// ```json
    /// { "results": [ { "title": "...", "url": "...", "snippet": "..." }, ... ] }
    /// ```
    ///
    /// A legacy / alternate top-level shape that is itself an array
    /// of hits is also accepted.
    private static func webResults(
        from json: Any,
        sessionID: UUID,
        capturedAt: Date
    ) -> [any AgentResultEntity] {
        let hits: [[String: Any]]
        if let root = json as? [String: Any],
           let rs = root["results"] as? [[String: Any]] {
            hits = rs
        } else if let arr = json as? [[String: Any]] {
            hits = arr
        } else {
            debugLog("skip browse_web; no 'results' array")
            return []
        }
        return hits.compactMap { h -> WebResultEntity? in
            guard let title = h["title"] as? String,
                  let url = h["url"] as? String
            else { return nil }
            let snippet = h["snippet"] as? String
            return WebResultEntity(
                title: title,
                url: url,
                snippet: snippet,
                sessionID: sessionID,
                capturedAt: capturedAt
            )
        }
    }

    // MARK: - Helpers

    private static func parseJSON(_ raw: String) -> Any? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(
            with: data,
            options: [.fragmentsAllowed]
        )
    }

    private static func debugLog(_ reason: String) {
        #if DEBUG
        print("Entity materialization skipped: \(reason)")
        #endif
    }
}
