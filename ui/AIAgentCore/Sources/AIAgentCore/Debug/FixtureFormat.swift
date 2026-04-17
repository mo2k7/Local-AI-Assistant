//
//  FixtureFormat.swift
//  AIAgentCore — Debug module (Wave 3b Agent L)
//
//  Codable schema for the 12 canonical Siri fixtures.  Used by:
//  * `FixturePlayer` (DEBUG-only, replays a fixture to a ProgressStore)
//  * `FixtureRecorder` (DEBUG-only, serialises a live session)
//  * Snapshot / unit tests that load fixtures from
//    `tests/fixtures/siri/*.json`
//
//  The format intentionally carries untyped payloads (`AnyCodable`)
//  rather than the 10-case `AgentEvent` taxonomy so the on-disk shape
//  is resilient to future additions — a new event case does not
//  invalidate existing fixtures, it only means older fixtures cannot
//  exercise it.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.4.
//

import Foundation

// MARK: - SiriFixture

/// On-disk representation of one canonical Siri session.  A fixture
/// carries enough information for the debug simulator to replay the
/// session against a fresh ``ProgressStore`` and for snapshot tests
/// to produce deterministic pixel output.
public struct SiriFixture: Codable, Sendable, Equatable {
    /// Short machine-readable name — matches the JSON filename without
    /// the `.json` extension.  Also stored as `FixtureName.rawValue`.
    public let name: String

    /// Original user query that triggered the session (spoken or typed).
    public let query: String

    /// Intent identifier that surfaced the query.  Free-form string so
    /// tests can reference intents that may not yet exist in the code
    /// (e.g. `"AskAgentIntent"`, `"QuickFileSearchIntent"`).
    public let intent: String

    /// Expected wall-clock duration (seconds) of the session.  Used by
    /// the simulator's progress bar and by the recorder to cap replay
    /// time.  May be `>= events.last?.t`.
    public let expectedDurationS: Double

    /// Ordered timeline of events.  Monotonically increasing `t`.
    public let events: [TimedEvent]

    public init(
        name: String,
        query: String,
        intent: String,
        expectedDurationS: Double,
        events: [TimedEvent]
    ) {
        self.name = name
        self.query = query
        self.intent = intent
        self.expectedDurationS = expectedDurationS
        self.events = events
    }

    /// One event + its timestamp in the session.
    public struct TimedEvent: Codable, Sendable, Equatable {
        /// Seconds from T=0 (session start).
        public let t: Double
        /// Event tag — matches ``AgentEvent.tag`` (e.g. `"routed"`,
        /// `"toolStart"`).
        public let kind: String
        /// Untyped payload dictionary.  Shape depends on `kind`.
        public let payload: [String: AnyCodable]

        public init(t: Double, kind: String, payload: [String: AnyCodable] = [:]) {
            self.t = t
            self.kind = kind
            self.payload = payload
        }
    }
}

// MARK: - AnyCodable

/// Minimal `Any`-Codable box used inside ``SiriFixture.TimedEvent/payload``.
///
/// Supports the common JSON scalar types (`Bool`, `Int`, `Double`,
/// `String`), arrays of `AnyCodable`, and nested dictionaries.
/// Unknown types encode as `null`.
///
/// The stored `value` is `Any?` rather than `Sendable?` because
/// Swift's `Sendable` is a marker-only protocol and cannot be used as
/// an existential type for a stored property.  The struct as a whole
/// is marked `@unchecked Sendable` — safe because the only values we
/// accept are immutable value types (and nested `AnyCodable` boxes).
public struct AnyCodable: Codable, Equatable, @unchecked Sendable {
    public let value: Any?

    public init(_ value: Any?) { self.value = value }

    // MARK: Decodable

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self.value = nil
        } else if let v = try? c.decode(Bool.self) {
            self.value = v
        } else if let v = try? c.decode(Int.self) {
            self.value = v
        } else if let v = try? c.decode(Double.self) {
            self.value = v
        } else if let v = try? c.decode(String.self) {
            self.value = v
        } else if let v = try? c.decode([AnyCodable].self) {
            self.value = v
        } else if let v = try? c.decode([String: AnyCodable].self) {
            self.value = v
        } else {
            self.value = nil
        }
    }

    // MARK: Encodable

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        case nil:
            try c.encodeNil()
        case let v as Bool:
            try c.encode(v)
        case let v as Int:
            try c.encode(v)
        case let v as Double:
            try c.encode(v)
        case let v as String:
            try c.encode(v)
        case let v as [AnyCodable]:
            try c.encode(v)
        case let v as [String: AnyCodable]:
            try c.encode(v)
        default:
            try c.encodeNil()
        }
    }

    // MARK: Equatable

    /// Equality by re-encoded JSON form.  This tolerates the fact that
    /// `Any?` doesn't itself conform to `Equatable`.
    public static func == (a: AnyCodable, b: AnyCodable) -> Bool {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let aData = try? enc.encode(a)
        let bData = try? enc.encode(b)
        return aData == bData
    }
}

// MARK: - JSON convenience

extension SiriFixture {
    /// Decode a fixture from raw JSON bytes.
    public static func load(fromJSON data: Data) throws -> SiriFixture {
        let decoder = JSONDecoder()
        return try decoder.decode(SiriFixture.self, from: data)
    }

    /// Encode the fixture to pretty-printed, sorted-keys JSON.
    public func toJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
