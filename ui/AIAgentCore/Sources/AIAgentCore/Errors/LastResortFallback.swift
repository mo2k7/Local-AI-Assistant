//
//  LastResortFallback.swift
//  AIAgentCore — Errors module (Wave 1 Agent C)
//
//  Emergency handler for the outermost `perform()` catch scope —
//  invoked when the normal error pipeline itself has failed (store
//  writes corrupted, audit chain broken, broker crashed, etc.).  No
//  JSON, no crypto, no dependencies — just a plain-text App Group
//  marker and a generic user dialog.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §10.4.
//

import Foundation

// MARK: - LastResortMarker

/// Parsed representation of a last-resort marker previously written to
/// App Group UserDefaults.
///
/// The on-disk format is plain text — see ``LastResortFallback`` for
/// the wire format.  This struct only exists so the main app's
/// foreground-check path can work with typed values instead of
/// re-parsing strings at every call site.
public struct LastResortMarker: Codable, Sendable, Equatable {

    /// Session the emergency happened in.
    public let sessionID: UUID
    /// `error.localizedDescription` captured at emergency time.
    public let errorDescription: String
    /// Wall-clock time the marker was written.
    public let capturedAt: Date

    /// Memberwise initialiser.
    public init(sessionID: UUID, errorDescription: String, capturedAt: Date) {
        self.sessionID = sessionID
        self.errorDescription = errorDescription
        self.capturedAt = capturedAt
    }
}

// MARK: - LastResortFallback

/// Outermost-catch emergency handler.
///
/// Usage (from `SiriAgentEngine.perform()` or equivalent):
///
/// ```swift
/// do {
///     try await runAgentLoop()
/// } catch {
///     let dialog = LastResortFallback.emergencyHandle(
///         error, sessionID: session.id
///     )
///     return .result(dialog: IntentDialog(dialog))
/// }
/// ```
///
/// On next foreground, the main app calls
/// ``checkAndClearStaleMarkers(appGroupIdentifier:)`` to surface any
/// markers via a non-blocking diagnostic banner.
public enum LastResortFallback {

    // MARK: - Storage keys

    /// UserDefaults key under which the newline-separated marker list
    /// is stored.  Kept as a literal string rather than an enum so
    /// emergency code can't trigger a lookup chain.
    static let markerListKey = "ai_agent.last_resort.markers"

    /// Plain-text record separator (`|`) used between fields of a
    /// single marker line.  Chosen to be absent from the canonical
    /// `errorDescription` values — see ``escape(_:)``.
    private static let fieldSeparator = "|"

    /// Line separator — one marker per line.  UserDefaults stores the
    /// whole list as a single `String`; we split on newline when
    /// reading.
    private static let lineSeparator = "\n"

    /// Prefix stamped on every line so unrelated entries in the shared
    /// defaults can't be mistaken for markers.
    static let linePrefix = "last_resort_error"

    // MARK: - Public API

    /// Write a minimal plain-text marker and return the generic
    /// user-facing dialog.
    ///
    /// Intentionally does the absolute minimum work:
    /// 1. Build a plain-text line — no JSON, no encryption.
    /// 2. Append it to the shared list in App Group UserDefaults.
    /// 3. Return the generic dialog.
    ///
    /// Every step is exception-swallowing: this is the *last* resort,
    /// so even if the write fails we still produce a dialog.
    ///
    /// - Parameters:
    ///   - error: The uncaught error that escaped the agent loop.
    ///   - sessionID: Identity of the session at the point of failure.
    ///   - appGroupIdentifier: Override for tests; callers should
    ///     typically accept the default `"group.com.aiagent"`.
    /// - Returns: The dialog to return to the user — a single string,
    ///   never empty.
    @discardableResult
    public static func emergencyHandle(
        _ error: any Error,
        sessionID: UUID,
        appGroupIdentifier: String = "group.com.aiagent"
    ) -> String {
        let now = Date()
        let description = escape(error.localizedDescription)

        // Raw wire format:
        //   "last_resort_error|<sessionID>|<errorDescription>|<iso-timestamp>"
        let line = [
            linePrefix,
            sessionID.uuidString,
            description,
            isoFormatter.string(from: now)
        ].joined(separator: fieldSeparator)

        // Best-effort write — any failure is silently absorbed.
        let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
        var existing = defaults.string(forKey: markerListKey) ?? ""
        if !existing.isEmpty { existing.append(lineSeparator) }
        existing.append(line)
        defaults.set(existing, forKey: markerListKey)

        return "Something went wrong. Open AI Agent to continue."
    }

    /// Read and clear all stored markers.
    ///
    /// Main-app foreground path: call this once per foreground to pull
    /// any stale emergencies into an in-memory list, then render a
    /// non-blocking banner.
    ///
    /// - Parameter appGroupIdentifier: Override for tests.
    /// - Returns: Decoded markers in write order.  Empty when no
    ///   markers are stored or parsing fails completely.
    @discardableResult
    public static func checkAndClearStaleMarkers(
        appGroupIdentifier: String = "group.com.aiagent"
    ) -> [LastResortMarker] {
        let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
        guard let raw = defaults.string(forKey: markerListKey), !raw.isEmpty else {
            return []
        }
        // Clear first — losing a marker after parse failure is strictly
        // better than looping on a poisoned payload on every foreground.
        defaults.removeObject(forKey: markerListKey)

        let lines = raw.components(separatedBy: lineSeparator)
        var out: [LastResortMarker] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            if let marker = parse(line: line) {
                out.append(marker)
            }
            // Unparseable lines are silently dropped — emergency data
            // is best-effort.
        }
        return out
    }

    // MARK: - Parsing helpers

    /// Parse a single plain-text line into a ``LastResortMarker``.
    ///
    /// Returns `nil` if the line doesn't match the expected shape.
    /// Public-ish for tests via `@testable`; not part of the external
    /// API.
    static func parse(line: String) -> LastResortMarker? {
        let parts = line.components(separatedBy: fieldSeparator)
        guard parts.count == 4, parts[0] == linePrefix else { return nil }
        guard let id = UUID(uuidString: parts[1]) else { return nil }
        let description = unescape(parts[2])
        let capturedAt = isoFormatter.date(from: parts[3]) ?? Date()
        return LastResortMarker(
            sessionID: id,
            errorDescription: description,
            capturedAt: capturedAt
        )
    }

    /// Replace pipes / newlines in free-text fields with escape
    /// sequences so the record format stays unambiguous.
    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\p")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Reverse ``escape(_:)``.
    private static func unescape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\p", with: "|")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// ISO 8601 formatter used for wire timestamps.
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
