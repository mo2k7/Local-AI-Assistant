//
//  FixturePlayer.swift
//  AIAgentUI — Debug Siri Simulator (Wave 3b Agent L)
//
//  Replays a `SiriFixture` into a fresh `ProgressStore` so the
//  simulator's snippet preview can render exactly the frame that
//  corresponds to a given `t` timestamp.  Also used by snapshot tests
//  (`tests/unit/SnippetSnapshotTests.swift`) to produce pixel-perfect
//  output without running the real engine.
//
//  This file is DEBUG-only.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.6.
//

#if DEBUG
import Foundation
import AIAgentCore

/// Replays a ``SiriFixture`` against a ``ProgressStore``.  Supports
/// both frame-accurate replay (``replay(until:)``) and full-timeline
/// replay respecting the simulated clock (``replayFull()``).
///
/// Main-actor bound because it writes to ``ProgressStore`` (also
/// main-actor).  The player is a simple driver, so making it
/// `@MainActor` is cleaner than using an `actor` that must hop onto
/// the main executor for every event.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
public final class FixturePlayer {

    // MARK: Stored

    public let fixture: SiriFixture
    public let store: ProgressStore
    public let clock: SimulatedClock
    public let sessionID: UUID

    // MARK: Init

    public init(
        fixture: SiriFixture,
        store: ProgressStore,
        clock: SimulatedClock,
        sessionID: UUID = UUID()
    ) {
        self.fixture = fixture
        self.store = store
        self.clock = clock
        self.sessionID = sessionID
    }

    // MARK: Replay — frame-accurate

    /// Apply every event whose timestamp is `<= t` to the store.
    /// Idempotent with respect to the timeline — callers can "scrub"
    /// a slider by calling with increasing `t` values against a
    /// fresh store.
    public func replay(until t: Double) async {
        for timed in fixture.events {
            if timed.t > t { break }
            if let event = Self.decodeEvent(timed) {
                store.apply(event, sessionID: sessionID)
            }
        }
    }

    // MARK: Replay — full, clock-driven

    /// Apply every event in order, yielding to the simulated clock
    /// between events.  The clock advancement is the caller's
    /// responsibility — this method only issues `sleep(seconds: 0)`
    /// calls as cooperative yield points so interleaved tasks can
    /// make progress.
    public func replayFull() async {
        for timed in fixture.events {
            try? await clock.sleep(seconds: 0) // cooperative yield
            if let event = Self.decodeEvent(timed) {
                store.apply(event, sessionID: sessionID)
            }
        }
    }

    // MARK: Decoding

    /// Map a fixture's timed event into a concrete ``AgentEvent``.
    /// Returns `nil` for unknown / unsupported event kinds — the
    /// caller simply skips the entry.
    public static func decodeEvent(_ timed: SiriFixture.TimedEvent) -> AgentEvent? {
        switch timed.kind {
        case "routed":
            let original = (timed.payload["original"]?.value as? String) ?? ""
            let schemaRaw = timed.payload["schema"]?.value as? String
            let schema = schemaRaw.flatMap(RoutingSchema.init(rawValue:)) ?? .custom
            return .routed(schema: schema, originalText: original)
        case "thinking":
            return .thinking
        case "toolStart":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let status = (timed.payload["status"]?.value as? String) ?? ""
            return .toolStart(name: name, humanStatus: status)
        case "toolProgress":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let detail = (timed.payload["detail"]?.value as? String) ?? ""
            return .toolProgress(name: name, detail: detail)
        case "toolEnd":
            let name = (timed.payload["name"]?.value as? String) ?? ""
            let summary = (timed.payload["summary"]?.value as? String) ?? ""
            return .toolEnd(name: name, summary: summary)
        case "textDelta":
            let delta = (timed.payload["delta"]?.value as? String) ?? ""
            return .textDelta(delta)
        case "complete":
            let text = (timed.payload["finalText"]?.value as? String) ?? ""
            return .complete(finalText: text)
        case "cancelled":
            let reasonRaw = (timed.payload["reason"]?.value as? String) ?? "timeout"
            let reason = CancelReason(rawValue: reasonRaw) ?? .timeout
            return .cancelled(reason: reason)
        case "permissionNeeded":
            let bridge = PermissionReasonBridge(
                tool: (timed.payload["tool"]?.value as? String) ?? "",
                action: (timed.payload["action"]?.value as? String) ?? "",
                purpose: (timed.payload["purpose"]?.value as? String) ?? "",
                consequence: (timed.payload["consequence"]?.value as? String) ?? ""
            )
            return .permissionNeeded(bridge)
        case "error":
            let code = (timed.payload["code"]?.value as? String) ?? "unknown"
            let message = (timed.payload["message"]?.value as? String) ?? ""
            return .error(PlaceholderAgentError(code: code, message: message))
        default:
            return nil
        }
    }
}
#endif
