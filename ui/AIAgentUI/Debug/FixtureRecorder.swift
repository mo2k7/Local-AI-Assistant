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

/// Appends events + timestamps to an in-memory buffer; calls
/// ``build(expectedDurationS:)`` at the end to emit a fixture.  Safe
/// to share across tasks.
@available(iOS 17.0, macOS 14.0, *)
public actor FixtureRecorder {

    // MARK: Stored

    private let name: String
    private let query: String
    private let intent: String
    private let startedAt: Date
    private var events: [SiriFixture.TimedEvent] = []

    // MARK: Init

    public init(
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
    public func append(_ event: AgentEvent, at date: Date = Date()) {
        let t = date.timeIntervalSince(startedAt)
        let (kind, payload) = Self.encode(event)
        events.append(SiriFixture.TimedEvent(t: t, kind: kind, payload: payload))
    }

    /// Return the number of events recorded so far.
    public var eventCount: Int { events.count }

    /// Return a snapshot of the recorded events (immutable copy).
    public var recordedEvents: [SiriFixture.TimedEvent] { events }

    // MARK: Finalise

    /// Build a ``SiriFixture`` from the recorded events.  If
    /// `expectedDurationS` is omitted, the timestamp of the last event
    /// is used (or 0 for an empty recorder).
    public func build(expectedDurationS: Double? = nil) -> SiriFixture {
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
    static func encode(_ event: AgentEvent) -> (String, [String: AnyCodable]) {
        switch event {
        case .routed(let schema, let originalText):
            return ("routed", [
                "schema": AnyCodable(schema.rawValue),
                "original": AnyCodable(originalText)
            ])
        case .thinking:
            return ("thinking", [:])
        case .toolStart(let name, let humanStatus):
            return ("toolStart", [
                "name": AnyCodable(name),
                "status": AnyCodable(humanStatus)
            ])
        case .toolProgress(let name, let detail):
            return ("toolProgress", [
                "name": AnyCodable(name),
                "detail": AnyCodable(detail)
            ])
        case .toolEnd(let name, let summary):
            return ("toolEnd", [
                "name": AnyCodable(name),
                "summary": AnyCodable(summary)
            ])
        case .textDelta(let delta):
            return ("textDelta", ["delta": AnyCodable(delta)])
        case .complete(let finalText):
            return ("complete", ["finalText": AnyCodable(finalText)])
        case .permissionNeeded(let reason):
            return ("permissionNeeded", [
                "tool": AnyCodable(reason.tool),
                "action": AnyCodable(reason.action),
                "purpose": AnyCodable(reason.purpose),
                "consequence": AnyCodable(reason.consequence)
            ])
        case .error(let err):
            return ("error", [
                "code": AnyCodable(err.code),
                "message": AnyCodable(err.message)
            ])
        case .cancelled(let reason):
            return ("cancelled", ["reason": AnyCodable(reason.rawValue)])
        }
    }
}
#endif
