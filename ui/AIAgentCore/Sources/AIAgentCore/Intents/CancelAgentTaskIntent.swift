//
//  CancelAgentTaskIntent.swift
//  AIAgentCore — Intents module (Wave 3 Agent I)
//
//  App Intent wired to the [Cancel] button embedded in the Live
//  Activity's Dynamic Island expanded trailing region and Lock Screen
//  banner.  When the user taps the button, iOS launches this intent in
//  a short-lived extension; we write a cross-process "cancel signal"
//  into the App Group so the engine polling loop (Wave 3 Agent H) can
//  notice and tear down the in-flight Gemini request + tool execution.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §4.7 ("`CancelAgentTaskIntent`").
//
//  Design notes
//  ------------
//  * The intent itself CANNOT directly call `engine.cancel()` — the
//    engine instance lives in the main-app process.  Intents dispatched
//    from a Live Activity button run in a separate `AppIntents`
//    extension process, so we use the App Group as the cross-process
//    mailbox.
//  * `CancelSignalStore` is the mailbox.  It is an `actor` to keep
//    concurrent writes from multiple sources (Siri "stop", watch
//    button, in-app button, Live Activity button) race-free.
//  * The intent also emits `.cancelled(reason: .userCancelledViaActivity)`
//    to `ProgressStore.shared` so the Live Activity renders the final
//    "Stopped." frame even if the main app takes a moment to wake.
//  * On an invalid UUID the intent returns silently — the Dynamic
//    Island button should never crash the user's device.
//
//  Cross-wave contract
//  -------------------
//  Wave 3's engine polls ``CancelSignalStore/pollCancelSignal(for:)``
//  every 200 ms from its execution loop.  When a signal lands it calls
//  `Task.cancel()` + `geminiService.cancelCurrentRequest()` and clears
//  the signal via ``CancelSignalStore/clearCancelSignal(for:)``.  If
//  Agent H uses a different channel, the integration wave reconciles;
//  for now this is the authoritative cross-process mechanism.
//

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

// MARK: - CancelAgentTaskIntent

#if canImport(AppIntents)

/// App Intent that cancels the currently running AI Agent task from
/// the Dynamic Island or Lock Screen Live Activity.
///
/// ``openAppWhenRun`` is `false` because the cancel button must feel
/// instant — opening the main app would add seconds of latency and
/// pull the user out of whatever they're doing in Siri.  The actual
/// cancellation is asynchronous: the engine polls
/// ``CancelSignalStore`` and tears down on the next 200 ms tick.
@available(iOS 17.0, macOS 14.0, *)
public struct CancelAgentTaskIntent: AppIntent {

    public static let title: LocalizedStringResource =
        "Cancel AI Agent Task"

    public static let description: IntentDescription = IntentDescription(
        "Cancels the currently running AI Agent task from the Dynamic Island or Lock Screen."
    )

    public static let openAppWhenRun: Bool = false

    /// Session identifier encoded as a string (AppIntents parameter
    /// types are limited — UUID itself is not `AppEntity`-compatible,
    /// so we pass the string and parse on the receiving side).
    @Parameter(title: "Session ID")
    public var sessionID: String

    public init() {
        self.sessionID = ""
    }

    public init(sessionID: String) {
        self.sessionID = sessionID
    }

    public func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: sessionID) else {
            // Silently no-op.  A bad sessionID from a stale Live
            // Activity should never crash the user's device.
            return .result()
        }

        // 1. Cross-process cancel mailbox.  The engine polls this.
        await CancelSignalStore.shared.writeCancelSignal(
            sessionID: id,
            source: .liveActivityButton
        )

        // 2. Optimistic progress-store update.  The Live Activity will
        //    re-render "Stopped." even if the main app takes a tick
        //    to wake and run its own teardown.
        await MainActor.run {
            ProgressStore.shared.apply(
                .cancelled(reason: .userCancelledViaActivity),
                sessionID: id
            )
        }

        return .result()
    }
}

#endif

// MARK: - CancelSignalStore

/// Thin App Group-backed mailbox for cross-process cancel signals.
///
/// Writers: ``CancelAgentTaskIntent`` (Live Activity button) plus —
/// eventually — the Siri "stop" intent, the in-app Cancel button, and
/// the Watch app.  Reader: Wave 3's engine execution loop polls this
/// every 200 ms while executing and cancels on the first hit.
///
/// The store is an `actor` so concurrent writes from independent
/// sources serialise safely without locks.  The underlying
/// ``AppGroupStorage`` is injectable for tests — production wiring
/// uses `UserDefaults(suiteName: "group.com.aiagent")`.
public actor CancelSignalStore {

    // MARK: Public constants

    /// Key prefix for per-session cancel signals.  Full key is
    /// `"cancel.<uuid>"`.  Namespaced so it does not collide with
    /// ``AppGroupBridge/sessionKeyPrefix`` or
    /// ``ResumeAgentTask/capturedContextKeyPrefix``.
    public static let signalKeyPrefix = "cancel."

    // MARK: Source enum

    /// Where the cancel request originated.  Echoed back in the
    /// ``Signal`` record so the engine (or audit log) can distinguish
    /// user-initiated cancels from Siri-initiated cancels.
    public enum Source: String, Codable, Sendable, CaseIterable {
        case liveActivityButton
        case inAppButton
        case siriStopCommand
        case watchButton
    }

    // MARK: Signal record

    /// Wire format for a cancel signal persisted in the App Group.
    public struct Signal: Codable, Sendable, Equatable {
        public let sessionID: UUID
        public let source: Source
        public let postedAt: Date

        public init(sessionID: UUID, source: Source, postedAt: Date) {
            self.sessionID = sessionID
            self.source = source
            self.postedAt = postedAt
        }
    }

    // MARK: Shared instance

    /// Shared store backed by the App Group UserDefaults suite.  Falls
    /// back to an in-memory store if the entitlement is missing (tests
    /// on macOS, targets missing the App Group).
    public static let shared: CancelSignalStore = CancelSignalStore()

    // MARK: State

    private let storage: AppGroupStorage
    private let clock: @Sendable () -> Date

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: Init

    /// Convenience init for ``shared`` — resolves the App Group suite
    /// or falls back to in-memory storage.
    public init() {
        let storage: AppGroupStorage = UserDefaults(
            suiteName: AppGroupBridge.appGroupIdentifier
        ) ?? InMemoryAppGroupStorage()
        self.storage = storage
        self.clock = { Date() }
    }

    /// Designated init.  Injectable storage + clock so tests stay
    /// deterministic without touching real UserDefaults.
    public init(
        storage: AppGroupStorage,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.clock = clock
    }

    // MARK: - Write

    /// Persist a cancel signal for `sessionID`.  Idempotent — the
    /// engine only needs to observe the presence of a signal; repeated
    /// writes just refresh `postedAt`.
    public func writeCancelSignal(sessionID: UUID, source: Source) async {
        let signal = Signal(
            sessionID: sessionID,
            source: source,
            postedAt: clock()
        )
        do {
            let data = try encoder.encode(signal)
            storage.setData(data, forKey: Self.signalKey(for: sessionID))
        } catch {
            // Encoding a fixed-shape struct should never fail; swallow
            // rather than propagate into the intent dispatch.
        }
    }

    // MARK: - Read

    /// Return the cancel signal for `sessionID`, or `nil` if none has
    /// been written.  Called by the engine's polling loop.
    public func pollCancelSignal(for sessionID: UUID) async -> Signal? {
        guard let data = storage.data(
            forKey: Self.signalKey(for: sessionID)
        ) else {
            return nil
        }
        return try? decoder.decode(Signal.self, from: data)
    }

    // MARK: - Clear

    /// Drop the signal for `sessionID`.  Called by the engine after it
    /// observes the cancel and finishes teardown, so a subsequent
    /// session with a recycled UUID would not observe a stale signal.
    public func clearCancelSignal(for sessionID: UUID) async {
        storage.removeObject(forKey: Self.signalKey(for: sessionID))
    }

    // MARK: - Internals

    internal static func signalKey(for sessionID: UUID) -> String {
        signalKeyPrefix + sessionID.uuidString
    }
}
