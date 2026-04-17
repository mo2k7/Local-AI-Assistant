//
//  FixtureRecorder.swift
//  AIAgentUI — Debug Siri Simulator (Wave 3b Agent L)
//
//  Captures the live stream of `AgentEvent`s from a simulator session
//  into a `SiriFixture`.  When the developer hits "Save as fixture"
//  the current buffer is serialised to `tests/fixtures/siri/<name>.json`.
//
//  This file is DEBUG-only.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.4.
//

#if DEBUG
import Foundation
import AIAgentCore

// NOTE: `AnyCodable` in this file ALWAYS refers to
// `AIAgentCore.AnyCodable` — fully qualified because the app target
// also declares an unrelated `AnyCodable` in IPC/MessageProtocol.swift.

/// Appends events + timestamps to an in-memory buffer; calls
/// ``build(expectedDurationS:)`` at the end to emit a fixture.  Safe
/// to share across tasks.
@available(iOS 17.0, macOS 14.0, *)
actor FixtureRecorder {

    // MARK: Stored

    private let name: String
    private let query: String
    private let intent: String
    private let startedAt: Date
    private var events: [SiriFixture.TimedEvent] = []

    // MARK: Init

    init(
        name: String,
        query: String,
        intent: String,
        startedAt: Date = Date()
    ) {
        self.name = name
        self.query = query
        self.intent = intent
        self.startedAt = startedAt
    }

    // MARK: Recording

    /// Append an event with its wall-clock timestamp.  `date` defaults
    /// to `Date()` so callers can omit it in the common case.
    func append(_ event: AgentEvent, at date: Date = Date()) {
        let t = date.timeIntervalSince(startedAt)
        let (kind, payload) = Self.encode(event)
        events.append(SiriFixture.TimedEvent(t: t, kind: kind, payload: payload))
    }

    /// Return the number of events recorded so far.
    var eventCount: Int { events.count }

    /// Return a snapshot of the recorded events (immutable copy).
    var recordedEvents: [SiriFixture.TimedEvent] { events }

    // MARK: Finalise

    /// Build a ``SiriFixture`` from the recorded events.  If
    /// `expectedDurationS` is omitted, the timestamp of the last event
    /// is used (or 0 for an empty recorder).
    func build(expectedDurationS: Double? = nil) -> SiriFixture {
        let duration = expectedDurationS ?? (events.last?.t ?? 0)
        return SiriFixture(
            name: name,
            query: query,
            intent: intent,
            expectedDurationS: duration,
            events: events
        )
    }

    // MARK: Encoding

    /// Encode one ``AgentEvent`` into the `(kind, payload)` pair that
    /// ``FixturePlayer.decodeEvent(_:)`` knows how to reverse.
    static func encode(_ event: AgentEvent) -> (String, [String: AIAgentCore.AnyCodable]) {
        switch event {
        case .routed(let schema, let originalText):
            return ("routed", [
                "schema": AIAgentCore.AnyCodable(schema.rawValue),
                "original": AIAgentCore.AnyCodable(originalText)
            ])
        case .thinking:
            return ("thinking", [:])
        case .toolStart(let name, let humanStatus):
            return ("toolStart", [
                "name": AIAgentCore.AnyCodable(name),
                "status": AIAgentCore.AnyCodable(humanStatus)
            ])
        case .toolProgress(let name, let detail):
            return ("toolProgress", [
                "name": AIAgentCore.AnyCodable(name),
                "detail": AIAgentCore.AnyCodable(detail)
            ])
        case .toolEnd(let name, let summary):
            return ("toolEnd", [
                "name": AIAgentCore.AnyCodable(name),
                "summary": AIAgentCore.AnyCodable(summary)
            ])
        case .textDelta(let delta):
            return ("textDelta", ["delta": AIAgentCore.AnyCodable(delta)])
        case .complete(let finalText):
            return ("complete", ["finalText": AIAgentCore.AnyCodable(finalText)])
        case .permissionNeeded(let reason):
            return ("permissionNeeded", [
                "tool": AIAgentCore.AnyCodable(reason.tool),
                "action": AIAgentCore.AnyCodable(reason.action),
                "purpose": AIAgentCore.AnyCodable(reason.purpose),
                "consequence": AIAgentCore.AnyCodable(reason.consequence)
            ])
        case .error(let err):
            return ("error", [
                "code": AIAgentCore.AnyCodable(err.code),
                "message": AIAgentCore.AnyCodable(err.message)
            ])
        case .cancelled(let reason):
            return ("cancelled", ["reason": AIAgentCore.AnyCodable(reason.rawValue)])
        }
    }
}
#endif
