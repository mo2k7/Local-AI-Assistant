//
//  ToolResultFormatter.swift
//  AIAgentUI
//
//  Normalizes raw backend tool JSON into human-readable markdown.
//  The Python backend is the PRIMARY formatter — this Swift layer
//  acts as a DEFENSIVE FALLBACK for any raw JSON that slips through.
//

import Foundation

enum ToolResultFormatter {
    static func normalizeContent(_ content: String) -> String {
        guard let payload = decodeJSONObject(from: content) else {
            return content
        }

        let toolName = (payload["tool"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        // Dispatch to per-tool fallback renderers
        switch toolName {
        case "files":
            return renderFiles(payload: payload) ?? content
        case "run_automation":
            return renderRunAutomation(payload: payload) ?? content
        case "browse_web":
            return renderBrowseWeb(payload: payload) ?? content
        default:
            // Try the file-match heuristic for untagged payloads
            if let rendered = renderFileMatches(payload: payload) {
                return rendered
            }
            return content
        }
    }

    private static func renderFiles(payload: [String: Any]) -> String? {
        let output = payload["output"] as? [String: Any] ?? payload
        if let lines = output["diff_lines"] as? [String] {
            return lines.map { "- " + $0 }.joined(separator: "\n")
        }
        if let text = output["text"] as? String {
            var body = text.isEmpty ? (output["message"] as? String ?? "No readable text found.") : text
            body = placeTables(output["tables"] as? [String] ?? [], in: body)
            return body + ((output["truncated"] as? Bool == true) ? "\n\nMore content is available." : "")
        }
        if output["applied"] != nil { return renderFileApply(payload: payload) }
        if let rows = output["results"] as? [[String: Any]] {
            var compatible = output
            compatible["matches"] = rows
            let body = renderFileMatches(payload: ["output": compatible]) ?? "No files found."
            let notes = output["notes"] as? [String] ?? []
            return ([body] + notes).joined(separator: "\n")
        }
        if let token = output["undo_token"] as? String {
            return "File change complete. Undo token: `\(token)` (1 hour)."
        }
        if let undone = output["undone"] as? String {
            return "Undid the file change: \(undone)."
        }
        if let kind = output["kind"] as? String {
            return "Type: \(kind). Size: \(humanSize(output["size"]))."
        }
        return nil
    }

    /// Office reads send each table once, marked in the text as `[Table N]` or
    /// `[Table N, continued]`; put each table back at its marker, in order.
    static func placeTables(_ tables: [String], in text: String) -> String {
        var result = text
        for table in tables {
            if let range = result.range(of: #"\[Table \d+(, continued)?\]"#,
                                        options: .regularExpression) {
                result.replaceSubrange(range, with: table)
            } else {
                result += "\n\n" + table
            }
        }
        return result
    }

    // MARK: - files find

    private static func renderFileMatches(payload: [String: Any]) -> String? {
        var output = payload["output"] as? [String: Any]
        if output == nil, let outputText = payload["output"] as? String {
            output = decodeJSONObject(from: outputText)
        }
        if output == nil, payload["query"] != nil || payload["matches"] != nil {
            output = payload
        }

        guard let data = output else {
            return nil
        }

        let query = (data["query"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawMatches = data["matches"] as? [Any] ?? []
        let matches = rawMatches.compactMap { $0 as? [String: Any] }

        if matches.isEmpty {
            var message = "No files found."
            if !query.isEmpty {
                message += " Query: \(query)."
            }
            message += " Try a more specific filename, extension, or folder keyword."
            return message
        }

        var lines: [String] = ["Found \(matches.count) matching file(s). Click any link to open it:"]
        var rendered = 0

        for item in matches.prefix(20) {
            let path = (item["path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if path.isEmpty {
                continue
            }
            let displayPath = ((item["display_path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? path
            let name = ((item["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ??
                URL(fileURLWithPath: path).lastPathComponent

            let uri = ((item["uri"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ??
                URL(fileURLWithPath: path).absoluteString

            let escapedName = name.replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            let escapedPath = displayPath.replacingOccurrences(of: "`", with: "\\`")
            lines.append("- [\(escapedName)](\(uri)) (`\(escapedPath)`)")
            rendered += 1
        }

        if rendered == 0 {
            var message = "No files found."
            if !query.isEmpty {
                message += " Query: \(query)."
            }
            message += " Try a more specific filename, extension, or folder keyword."
            return message
        }

        if (data["truncated"] as? Bool) == true {
            let reason = (data["truncated_reason"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if reason.isEmpty {
                lines.append("Search scan reached the limit; refine query for deeper results.")
            } else {
                lines.append("Search scan truncated: \(reason). Refine query for deeper results.")
            }
        }
        if let scannedEntries = data["scanned_entries"] as? Int {
            lines.append("Scanned entries: \(scannedEntries).")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - files apply

    private static func renderFileApply(payload: [String: Any]) -> String? {
        let planId = (payload["plan_id"] as? String) ?? ""
        let applied = (payload["applied"] as? Int) ?? 0
        let failed = (payload["failed"] as? Int) ?? 0
        guard let results = payload["results"] as? [[String: Any]] else { return nil }

        var lines: [String] = [
            "**Operations Applied** — plan `\(planId)`",
            "Applied: \(applied) | Failed: \(failed)",
            ""
        ]
        for result in results {
            let idx = (result["index"] as? Int) ?? 0
            let opKind = (result["op"] as? String) ?? "—"
            let ok = (result["ok"] as? Bool) == true
            let src = (result["src"] as? String) ?? "—"
            let dest = result["dest"] as? String
            let error = (result["error"] as? String) ?? ""
            let deleteMode = (result["delete_mode"] as? String) ?? ""
            let icon = ok ? "✅" : "❌"

            if ok, let d = dest {
                lines.append("\(idx + 1). \(icon) **\(opKind)** `\(src)` → `\(d)`")
            } else if ok && opKind == "delete" {
                let suffix = deleteMode.contains("trash") ? " (moved to Trash)" : ""
                lines.append("\(idx + 1). \(icon) **\(opKind)** `\(src)`\(suffix)")
            } else if ok {
                lines.append("\(idx + 1). \(icon) **\(opKind)** `\(src)`")
            } else {
                lines.append("\(idx + 1). \(icon) **\(opKind)** `\(src)` — \(error)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - run_automation

    private static func renderRunAutomation(payload: [String: Any]) -> String? {
        let output = extractOutput(from: payload)
        let name = (output["name"] as? String) ?? (payload["name"] as? String) ?? "unknown"
        let exitCode = output["exit_code"] ?? payload["exit_code"]
        let ok = (payload["ok"] as? Bool) ?? (output["ok"] as? Bool) ?? false
        let timedOut = (output["timed_out"] as? Bool) ?? (payload["timed_out"] as? Bool) ?? false
        let stdout = ((output["stdout"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = ((output["stderr"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let error = ((output["error"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let exitDisplay: String
        if let ec = exitCode as? Int {
            exitDisplay = "\(ec)"
        } else {
            exitDisplay = "—"
        }
        let icon = timedOut ? "⏱️" : (ok ? "✅" : "❌")

        var lines: [String] = ["**Automation**: `\(name)` — Exit code: \(exitDisplay) \(icon)"]
        if !error.isEmpty {
            lines.append("\n⚠️ \(error)")
        }
        if !stdout.isEmpty {
            lines.append(contentsOf: ["", "**stdout**:", "```", stdout, "```"])
        }
        if !stderr.isEmpty {
            lines.append(contentsOf: ["", "**stderr**:", "```", stderr, "```"])
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - browse_web

    private static func renderBrowseWeb(payload: [String: Any]) -> String? {
        let output = extractOutput(from: payload)
        guard output["final_url"] != nil || output["url"] != nil || output["content"] != nil || output["text"] != nil else {
            return nil
        }

        let finalURL = ((output["final_url"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((output["url"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let title = ((output["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let profile = ((output["effective_browse_profile"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let content = ((output["text"] as? String ?? output["content"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        let contentType = ((output["content_type"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let warningLine = compactWarningLine(from: output["policy_warnings"], limit: 1)

        var lines: [String] = ["**Web Browse**"]
        if let finalURL {
            let label = (title ?? finalURL).replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            lines.append("Source: [\(label)](\(finalURL))")
        } else {
            lines.append("Source: \(title ?? "unknown")")
        }
        if let profile, profile.lowercased() != "strict" {
            lines.append("Browse profile: `\(profile.lowercased())`")
            if !warningLine.isEmpty {
                lines.append("Policy notice: `\(profile.lowercased())` browsing allowed this result with policy warnings.")
            } else {
                lines.append("Policy notice: relaxed `\(profile.lowercased())` browsing rules were active for this fetch.")
            }
        }
        if !warningLine.isEmpty {
            lines.append("")
            lines.append("Caution: \(warningLine)")
        }
        if content.isEmpty {
            lines.append("")
            lines.append("No extractable text was returned (`\(contentType)`).")
        } else {
            lines.append("")
            lines.append(content)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func extractOutput(from payload: [String: Any]) -> [String: Any] {
        if let output = payload["output"] as? [String: Any] {
            return output
        }
        if let outputText = payload["output"] as? String,
           let parsed = decodeJSONObject(from: outputText) {
            return parsed
        }
        return payload
    }

    private static func decodeJSONObject(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else {
            return nil
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return parsed as? [String: Any]
    }

    private static func compactWarningLine(from value: Any?, limit: Int) -> String {
        guard let warnings = value as? [Any] else { return "" }
        var normalized: [String] = []
        for warning in warnings {
            guard let text = warning as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                normalized.append(trimmed)
            }
        }
        guard !normalized.isEmpty else { return "" }
        let cappedLimit = max(1, limit)
        let visible = Array(normalized.prefix(cappedLimit))
        var summary = visible.joined(separator: " | ")
        if summary.count > 180 {
            summary = String(summary.prefix(177)).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
        }
        let remaining = normalized.count - visible.count
        if remaining > 0 {
            summary += " (+\(remaining) more)"
        }
        return summary
    }

    private static func humanSize(_ value: Any?) -> String {
        guard let bytes = value as? Int else { return "—" }
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var size = Double(bytes)
        for unit in units {
            size /= 1024.0
            if size < 1024.0 {
                return String(format: "%.1f %@", size, unit)
            }
        }
        return String(format: "%.1f PB", size / 1024.0)
    }
}
