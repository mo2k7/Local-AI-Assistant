//
//  SiriSimulatorController.swift
//  AIAgentUI — Debug Siri Simulator (Wave 3b Agent L)
//
//  View-model that binds the simulator UI (``SiriSimulatorView``) to
//  the real production engine + store + broker.  Maintains fixture
//  selection, timing controls, permission mode, and a running event
//  log.  Only instantiated behind `#if DEBUG`; in Release builds the
//  type does not exist.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.2.
//

#if DEBUG
import Foundation
import AIAgentCore
#if canImport(Observation)
import Observation
#endif

/// Observable controller for the Debug Siri Simulator.
///
/// All state is main-actor bound because it feeds a SwiftUI view;
/// long-running work (firing the engine, replaying fixtures) happens
/// inside async methods that hop off the main actor as needed.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
@Observable
public final class SiriSimulatorController {

    // MARK: Nested types

    /// How the simulator should answer permission requests.
    public enum PermissionMode: String, CaseIterable, Sendable {
        case autoApprove
        case denyAll
        case interactive

        public var displayName: String {
            switch self {
            case .autoApprove: return "Auto-approve"
            case .denyAll:     return "Deny all"
            case .interactive: return "Interactive"
            }
        }
    }

    // MARK: Intent controls

    /// Currently-selected intent string.  Free-form so we can preview
    /// intents the rest of the app doesn't yet wire up.
    public var selectedIntent: String = "AskAgentIntent"

    /// Query text to send through the engine.
    public var query: String = "Find my resume"

    // MARK: Timing controls

    /// When `true`, the simulator uses a `SimulatedClock`; otherwise
    /// it uses the real `SystemBudgetClock`.
    public var simulatedClockEnabled: Bool = true

    /// Artificial LLM delay slider (0-30s).  The simulator injects
    /// this between streamed `MockLLMProvider` events.
    public var llmDelay: Double = 5.0

    /// Whether the T=8s escalation milestone should fire.
    public var escalationEnabled: Bool = true

    // MARK: Permission controls

    /// Broker response mode.
    public var permissionMode: PermissionMode = .autoApprove

    // MARK: Handoff / fixture / recording controls

    /// Whether to simulate extension → main app migration at T=8s.
    public var simulateHandoff: Bool = false

    /// Name of the fixture currently loaded into the player.
    public var selectedFixture: FixtureName?

    /// Whether the recorder is actively capturing events.
    public var isRecording: Bool = false

    // MARK: Running state

    /// Text log of emitted events.  Each line is timestamped.
    public var eventLog: [String] = []

    /// The active simulated clock (nil when real clock is selected).
    public var simulatedClock: SimulatedClock?

    /// The active fixture player, if any.
    public var player: FixturePlayer?

    /// The active fixture recorder, if any.
    public var recorder: FixtureRecorder?

    /// Session ID bound to the current simulator run.
    public private(set) var currentSessionID: UUID?

    // MARK: Init

    public init() {}

    // MARK: Actions — intent execution (stubs)

    /// Entry point for the "Fire" button.  Composes a MockLLMProvider
    /// from either ``selectedFixture`` (replay mode) or a synthesised
    /// event list, installs a ``SimulatedClock`` if requested, and
    /// kicks off the engine.  Implementation is minimal and expected
    /// to be fleshed out in Wave 5 once the engine ↔ UI wiring lands
    /// (see §9.11).
    public func fire() async {
        let sessionID = UUID()
        currentSessionID = sessionID
        appendLog("fire() — intent=\(selectedIntent) query=\(query)")

        if simulatedClockEnabled {
            simulatedClock = SimulatedClock()
        } else {
            simulatedClock = nil
        }

        // If a fixture is selected, replay it via FixturePlayer.
        if let fixture = selectedFixture {
            await replay(fixture)
        }
    }

    /// Cancel the active simulator run.  Logs the cancel; real
    /// engine cancellation is a forward-reference handled at Wave 5.
    public func cancel() async {
        appendLog("cancel() requested")
        currentSessionID = nil
    }

    // MARK: Actions — fixture replay

    /// Replay the named fixture into ``ProgressStore.shared`` via a
    /// fresh player.  Safe to call repeatedly (each call starts a
    /// new session).
    public func replay(_ name: FixtureName) async {
        guard let url = Self.defaultFixtureDirectory() else {
            appendLog("replay(\(name.rawValue)) — no fixture directory found")
            return
        }
        let loader = FixtureLoader(rootDirectory: url)
        do {
            let fixture = try loader.load(name)
            let clock = simulatedClock ?? SimulatedClock()
            simulatedClock = clock
            let store = ProgressStore.shared
            let sid = UUID()
            currentSessionID = sid
            let p = FixturePlayer(
                fixture: fixture,
                store: store,
                clock: clock,
                sessionID: sid
            )
            self.player = p
            appendLog("replay(\(name.rawValue)) — \(fixture.events.count) events")
            await p.replay(until: fixture.expectedDurationS)
        } catch {
            appendLog("replay(\(name.rawValue)) failed: \(error)")
        }
    }

    // MARK: Actions — recording

    /// Start a new recorder.  Existing recorder is discarded.
    public func startRecording(name: String) {
        recorder = FixtureRecorder(
            name: name,
            query: query,
            intent: selectedIntent
        )
        isRecording = true
        appendLog("startRecording(\(name))")
    }

    /// Stop the active recorder and return the built fixture.
    public func stopRecording(expectedDurationS: Double? = nil) async -> SiriFixture? {
        guard let rec = recorder else { return nil }
        let fixture = await rec.build(expectedDurationS: expectedDurationS)
        recorder = nil
        isRecording = false
        appendLog("stopRecording — captured \(fixture.events.count) events")
        return fixture
    }

    // MARK: Logging

    /// Append a single log line with an ISO-8601 timestamp prefix.
    public func appendLog(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        eventLog.append("[\(stamp)] \(line)")
    }

    /// Clear the event log.
    public func clearLog() {
        eventLog.removeAll(keepingCapacity: true)
    }

    // MARK: Fixture directory resolution

    /// Default bundle location for fixture JSON.  Looks in the
    /// main-bundle resource dir first, falling back to a hard-coded
    /// repo path (useful when running under `swift test` from the
    /// command line).
    public static func defaultFixtureDirectory() -> URL? {
        if let resourceURL = Bundle.main.resourceURL {
            let candidate = resourceURL.appendingPathComponent("siri", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        // Fallback: walk up from the source file to find the repo
        // root's `tests/fixtures/siri/` directory.
        return Self.repoFixtureDirectory()
    }

    /// Locate `tests/fixtures/siri/` by walking up from the current
    /// source file.  Returns `nil` when the directory is not found.
    public static func repoFixtureDirectory() -> URL? {
        let thisFile = URL(fileURLWithPath: #filePath)
        var dir = thisFile.deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir
                .appendingPathComponent("tests")
                .appendingPathComponent("fixtures")
                .appendingPathComponent("siri")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }
}
#endif
