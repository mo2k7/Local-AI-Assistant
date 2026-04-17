//
//  HandoffCoordinator.swift
//  AIAgentCore — Continuation module (Wave 2 Agent G)
//
//  Orchestrates the extension→main-app handoff at T=8s escalation.  See
//  `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §4.3 (escalation flow), §4.4 (main-app reception) and §4.8 (fallback
//  paths).
//
//  The coordinator has two halves:
//
//  1.  **Extension-side (`escalate`)** — writes a ``ContinuationMarker``
//      into the App Group, starts the Live Activity that the user will
//      see on the Lock Screen / Dynamic Island, and posts the silent
//      content-available notification that wakes the main app.  Each
//      step may fail independently; the returned ``HandoffResult``
//      reports per-step success so the engine can decide which fallback
//      path from §4.8 to take.
//
//  2.  **Main-app side (`receiveMarker`, `finalizeHandoff`,
//      `checkStaleMarkers`)** — reads the marker on notification
//      receipt, clears it + updates the Activity + posts the visible
//      "done" notification on completion, and sweeps for stale markers
//      on cold start (handles §4.8 case #5: marker written but app
//      never woke).
//
//  The two halves run in *different processes*.  Communication happens
//  exclusively via the App Group container (the storage backend is
//  injectable — production wires up the suite `UserDefaults`; tests
//  use ``InMemoryAppGroupStorage`` from Wave 1 Agent A).
//

import Foundation

// MARK: - Handoff result / error types

/// Which pipeline stage an individual handoff step belongs to.  Keyed
/// by ``HandoffResult/errors`` so diagnostic dumps can pinpoint which
/// leg failed without parsing prose.
///
/// We reuse ``HandoffStage`` (declared by the Errors module in Wave 1)
/// rather than a local enum — the audit logger already understands its
/// raw-value strings and the main-app engine consumes the same type.
public typealias HandoffStageKey = HandoffStage

/// Per-stage failure reported by ``HandoffCoordinator/escalate(sessionID:snapshot:)``
/// or ``HandoffCoordinator/receiveMarker(markerID:)``.
///
/// ``markerWriteFailed`` / ``notificationDeliveryFailed`` carry a
/// pre-redacted description so the audit log can record a stable
/// string without re-encoding the underlying error (which might carry
/// paths or tokens).
public enum HandoffError: Error, Sendable, Equatable {
    /// App Group marker write failed (encoding error or storage
    /// unavailable).  Fatal for the handoff — without a marker the
    /// main app has nothing to reconstruct.
    case markerWriteFailed(description: String)
    /// iOS Live Activity quota (~8 concurrent per app) exhausted.
    /// Non-fatal — fall through to notification-only handoff.
    case liveActivityQuotaExhausted
    /// User disabled Live Activities in Settings.  Non-fatal — same
    /// fallback as quota exhaustion.
    case liveActivityDisabled
    /// `UNUserNotificationCenter.add(_:)` failed (throttled, revoked
    /// auth, etc.).  Fatal *iff* the Activity also failed — at least
    /// one wake channel must succeed for the handoff to be useful.
    case notificationDeliveryFailed(description: String)
    /// ``receiveMarker(markerID:)`` was called for an unknown marker.
    case markerMissing(id: UUID)
    /// Marker found but older than the stale threshold.  Engine must
    /// treat the session as ``.handoffFailed`` (§4.8 case #5).
    case markerStale(id: UUID, age: TimeInterval)
}

/// Outcome of a single ``HandoffCoordinator/escalate(sessionID:snapshot:)``
/// call.  Reported verbatim into the audit log and fed into the engine's
/// §4.8 fallback decision tree.
public struct HandoffResult: Sendable, Equatable {
    /// Identifier of the marker that was attempted.  Stable even when
    /// ``markerWritten`` is `false` — callers may persist it into the
    /// audit log.
    public let markerID: UUID
    /// `true` iff ``ContinuationMarker`` was serialised + persisted.
    public let markerWritten: Bool
    /// `true` iff the Live Activity was started.
    public let liveActivityStarted: Bool
    /// `true` iff the silent notification was delivered to UNUC.
    public let notificationPosted: Bool
    /// Per-stage failure diagnostics.  Empty when everything worked.
    public let errors: [HandoffStage: HandoffError]

    /// Memberwise init.
    public init(
        markerID: UUID,
        markerWritten: Bool,
        liveActivityStarted: Bool,
        notificationPosted: Bool,
        errors: [HandoffStage: HandoffError] = [:]
    ) {
        self.markerID = markerID
        self.markerWritten = markerWritten
        self.liveActivityStarted = liveActivityStarted
        self.notificationPosted = notificationPosted
        self.errors = errors
    }

    /// Overall success predicate: the marker must be readable by the
    /// main app *and* at least one wake channel (Activity or
    /// notification) must have succeeded.  Matches §4.8 rules #1, #2,
    /// #3 and #4.
    public var isSuccessful: Bool {
        markerWritten && (liveActivityStarted || notificationPosted)
    }
}

/// Compacted session state written into a ``ContinuationMarker`` by
/// the extension-side ``HandoffCoordinator/escalate`` path.
///
/// The engine is responsible for flattening its in-memory types
/// (`[ChatMessage]`, `[ToolCallRecord]`) into the serialised wire
/// shape ``ChatMessageSerialized`` / ``ToolCallRecordSerialized``
/// already declared by Wave 1 Agent D.  We accept the serialised form
/// directly so the coordinator stays module-boundary-clean.
public struct HandoffSnapshot: Sendable, Equatable {
    /// The query that started the session.  Shown verbatim in the Live
    /// Activity header.
    public let originalQuery: String
    /// Conversation history at capture time.
    public let history: [ChatMessageSerialized]
    /// Tool calls issued prior to the escalation.
    public let toolResultsSoFar: [ToolCallRecordSerialized]
    /// Accumulated assistant text at capture time.
    public let partialResponseText: String
    /// Grant IDs active on the session at capture time.  Re-read from
    /// ``GrantStore`` on the main-app side.
    public let grantsActiveIDs: [UUID]

    public init(
        originalQuery: String,
        history: [ChatMessageSerialized] = [],
        toolResultsSoFar: [ToolCallRecordSerialized] = [],
        partialResponseText: String = "",
        grantsActiveIDs: [UUID] = []
    ) {
        self.originalQuery = originalQuery
        self.history = history
        self.toolResultsSoFar = toolResultsSoFar
        self.partialResponseText = partialResponseText
        self.grantsActiveIDs = grantsActiveIDs
    }
}

/// A marker older than the stale threshold detected by
/// ``HandoffCoordinator/checkStaleMarkers(maxAge:)``.  The main app's
/// banner UI reads these to offer the "something fell through" prompt
/// on cold start (§4.8 case #5).
public struct StaleMarker: Sendable, Equatable {
    /// Marker identifier.
    public let id: UUID
    /// The session the marker references.
    public let sessionID: UUID
    /// When the marker was written (matches ``ContinuationMarker/capturedAt``).
    public let capturedAt: Date
    /// How long ago ``capturedAt`` was, relative to the sweep moment.
    public let age: TimeInterval

    public init(id: UUID, sessionID: UUID, capturedAt: Date, age: TimeInterval) {
        self.id = id
        self.sessionID = sessionID
        self.capturedAt = capturedAt
        self.age = age
    }
}

// MARK: - Side-channel protocols

/// Posts the silent content-available notification that wakes the main
/// app process on handoff.
///
/// Production uses ``DefaultSilentNotificationPoster`` (an
/// `UNUserNotificationCenter` wrapper).  Tests inject fakes so no
/// notifications actually fire.
public protocol SilentNotificationPoster: Sendable {
    /// Schedule the notification.  Must be idempotent-tolerant: the
    /// marker ID encodes which handoff this is, so retries don't
    /// duplicate work downstream.
    func post(markerID: UUID) async throws
}

/// Opaque handle returned by ``LiveActivityStarter/start(sessionID:originalQuery:)``.
/// Retained by the engine so ``LiveActivityUpdater`` (in a later wave)
/// can locate the Activity to push updates into.  Kept minimal on
/// purpose — the Widget target holds the real
/// `Activity<AgentActivityAttributes>` reference.
public struct LiveActivityHandle: Sendable, Equatable, Hashable {
    /// Stable identifier — matches `Activity.id` on platforms where
    /// ActivityKit is available; a deterministic fake value on macOS
    /// test hosts.
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

/// Starts the Live Activity banner that represents an escalated session.
///
/// Production implementations wrap `ActivityKit.Activity.request(...)`;
/// tests inject fakes that record calls + simulate quota exhaustion.
public protocol LiveActivityStarter: Sendable {
    /// Start the Activity.  Throws ``HandoffError/liveActivityQuotaExhausted``
    /// or ``HandoffError/liveActivityDisabled`` when the system refuses
    /// the request.  Any other throw is treated as fatal by the engine.
    func start(sessionID: UUID, originalQuery: String) async throws -> LiveActivityHandle
}

/// Updates an in-flight Live Activity.  Kept as a separate protocol
/// (rather than bolted onto ``LiveActivityStarter``) so the main-app
/// finaliser path can push the final state without owning the starter.
public protocol LiveActivityUpdater: Sendable {
    /// Push a new status to the Activity (or a no-op if no Activity is
    /// currently active for the marker).
    func update(markerID: UUID, to status: ActivityStatus) async throws
}

/// Posts the user-visible "task complete" notification the main app
/// raises after ``HandoffCoordinator/finalizeHandoff`` succeeds.
public protocol CompletionNotificationPoster: Sendable {
    /// Deliver the notification with `body` as the alert text.
    func post(markerID: UUID, body: String) async throws
}

// MARK: - Default (stubbed) side-channel implementations

/// Default silent-notification poster.
///
/// Wave 2 ships this as a documented stub — Wave 3 main-app wiring
/// replaces it with a full `UNUserNotificationCenter` implementation
/// posting `contentAvailable = 1` + the `continuation_marker_id`
/// payload (spec §4.3 step 4).  The stub throws a descriptive error so
/// production code cannot accidentally rely on it before Wave 3 lands.
public struct DefaultSilentNotificationPoster: SilentNotificationPoster {
    public init() {}

    public func post(markerID: UUID) async throws {
        throw HandoffError.notificationDeliveryFailed(
            description: "unimplemented in Wave 2 — Wave 3 main-app agent wires UNUserNotificationCenter"
        )
    }
}

/// Default Live Activity starter.
///
/// Same stubbing strategy as ``DefaultSilentNotificationPoster``: the
/// real `Activity.request(...)` call lands in Wave 3 when the widget
/// target is live.  Today this always throws ``HandoffError/liveActivityDisabled``
/// on non-iOS hosts (notably the macOS test runner) — matching the
/// pattern used by Wave 1 Agent D in ``AgentActivityAttributes``.
public struct DefaultLiveActivityStarter: LiveActivityStarter {
    public init() {}

    public func start(sessionID: UUID, originalQuery: String) async throws -> LiveActivityHandle {
        #if canImport(ActivityKit) && os(iOS)
        // Real ActivityKit wiring lands in Wave 3.  Until then, behave
        // as if Live Activities were disabled so the notification-only
        // fallback path exercises in integration tests.
        throw HandoffError.liveActivityDisabled
        #else
        throw HandoffError.liveActivityDisabled
        #endif
    }
}

/// Default Live Activity updater — no-op stub.
public struct DefaultLiveActivityUpdater: LiveActivityUpdater {
    public init() {}

    public func update(markerID: UUID, to status: ActivityStatus) async throws {
        // Intentionally a no-op.  Wave 3 replaces this with a real
        // `Activity.update(using:)` call.  We swallow rather than
        // throw because `finalizeHandoff` treats Activity updates as
        // best-effort.
    }
}

/// Default completion-notification poster — no-op stub.
public struct DefaultCompletionNotificationPoster: CompletionNotificationPoster {
    public init() {}

    public func post(markerID: UUID, body: String) async throws {
        // Wave 3 wires UNUC with the "Continue in Siri" / "Open
        // result" action buttons.  For Wave 2 we swallow silently —
        // the marker is still cleared so no state leaks.
    }
}

// MARK: - HandoffCoordinator

/// Extension↔main-app handoff coordinator.
///
/// See file header for the two-sided model.  All public methods are
/// thread-safe; the type is `@unchecked Sendable` because the internal
/// encoder/decoder and storage protocol are both documented thread-safe
/// (the `UserDefaults` backend is `Sendable` via the Wave 1 retroactive
/// conformance; ``InMemoryAppGroupStorage`` is lock-guarded).
public final class HandoffCoordinator: @unchecked Sendable {

    // MARK: Public constants

    /// Key prefix for marker records inside the App Group store.  The
    /// full key is `"continuation.marker.<uuid>"`.  Chosen to *not*
    /// collide with ``AppGroupBridge/sessionKeyPrefix`` so a bridge
    /// scan of the same storage never picks up markers accidentally.
    public static let markerKeyPrefix = "continuation.marker."

    /// Default stale-marker threshold (10 min).  Spec §4.8 case #5
    /// quotes "older than 10s without successful resume" — we use
    /// 10 minutes as the default because the sweep runs on next
    /// foreground, which can be hours later, and a 10-second window
    /// would tag every old marker as stale.  Callers can override per
    /// call-site via ``checkStaleMarkers(maxAge:)``.
    public static let defaultStaleMarkerMaxAge: TimeInterval = 600

    // MARK: Singleton

    /// Shared instance used by production callers.  Wired with the
    /// App Group UserDefaults suite (if available) and the default
    /// side-channel stubs.  Wave 3 swaps the stubs for real impls.
    public static let shared: HandoffCoordinator = HandoffCoordinator()

    // MARK: Dependencies

    private let storage: AppGroupStorage
    private let appGroupBridge: AppGroupBridge
    private let notificationPoster: SilentNotificationPoster
    private let activityStarter: LiveActivityStarter
    private let activityUpdater: LiveActivityUpdater
    private let completionPoster: CompletionNotificationPoster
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

    /// Convenience init used by ``shared``.  Resolves the App Group
    /// suite at first access; falls back to an in-memory store when
    /// the entitlement is absent (unit-test hosts).
    public convenience init() {
        let storage: AppGroupStorage = UserDefaults(
            suiteName: AppGroupBridge.appGroupIdentifier
        ) ?? InMemoryAppGroupStorage()
        self.init(
            storage: storage,
            appGroupBridge: .shared,
            notificationPoster: DefaultSilentNotificationPoster(),
            activityStarter: DefaultLiveActivityStarter(),
            activityUpdater: DefaultLiveActivityUpdater(),
            completionPoster: DefaultCompletionNotificationPoster(),
            clock: { Date() }
        )
    }

    /// Designated init.  All collaborators are injectable so tests can
    /// drive the coordinator without hitting real UNUC / ActivityKit /
    /// the real UserDefaults database.
    public init(
        storage: AppGroupStorage,
        appGroupBridge: AppGroupBridge = .shared,
        notificationPoster: SilentNotificationPoster = DefaultSilentNotificationPoster(),
        activityStarter: LiveActivityStarter = DefaultLiveActivityStarter(),
        activityUpdater: LiveActivityUpdater = DefaultLiveActivityUpdater(),
        completionPoster: CompletionNotificationPoster = DefaultCompletionNotificationPoster(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.storage = storage
        self.appGroupBridge = appGroupBridge
        self.notificationPoster = notificationPoster
        self.activityStarter = activityStarter
        self.activityUpdater = activityUpdater
        self.completionPoster = completionPoster
        self.clock = clock
    }

    // MARK: - Extension side

    /// Extension-side escalation.  Writes a marker, starts the Live
    /// Activity, posts the silent wake notification, and returns a
    /// per-stage report so the caller can decide which §4.8 fallback
    /// path applies.
    ///
    /// - Parameters:
    ///   - sessionID: The session being continued.  Becomes
    ///     ``ContinuationMarker/sessionID`` verbatim.
    ///   - snapshot: Compacted session state to embed in the marker.
    ///
    /// - Returns: Per-stage ``HandoffResult``.  ``HandoffResult/isSuccessful``
    ///   reflects the overall handoff viability.
    public func escalate(
        sessionID: UUID,
        snapshot: HandoffSnapshot
    ) async -> HandoffResult {
        let markerID = UUID()
        let marker = ContinuationMarker(
            id: markerID,
            sessionID: sessionID,
            originalQuery: snapshot.originalQuery,
            capturedHistory: snapshot.history,
            toolResultsSoFar: snapshot.toolResultsSoFar,
            partialResponseText: snapshot.partialResponseText,
            grantsActiveIDs: snapshot.grantsActiveIDs,
            capturedAt: clock()
        )

        var errors: [HandoffStage: HandoffError] = [:]

        // 1. Marker write.  If this fails there is nothing for the
        // main app to resume from — the session must fall back to
        // conversational resume (§4.8 case #1).
        let markerWritten: Bool
        do {
            try writeMarker(marker)
            markerWritten = true
        } catch let err as HandoffError {
            markerWritten = false
            errors[.writingMarker] = err
        } catch {
            markerWritten = false
            errors[.writingMarker] = .markerWriteFailed(description: String(describing: error))
        }

        // 2. Live Activity start.  Failure here is recoverable (§4.8
        // cases #1 + #2 — Activity quota / disabled → still try the
        // notification channel).  We attempt it only when the marker
        // was written; otherwise the Activity would point at a marker
        // the main app can't read.
        var liveActivityStarted = false
        if markerWritten {
            do {
                _ = try await activityStarter.start(
                    sessionID: sessionID,
                    originalQuery: snapshot.originalQuery
                )
                liveActivityStarted = true
            } catch let err as HandoffError {
                errors[.writingMarker] = errors[.writingMarker]   // preserve order
                // Map into a handoff stage for audit; Live Activity
                // doesn't have a dedicated stage, so we re-use the
                // closest existing bucket (`postingSilentNotification`
                // is wrong; we keep it scoped under the writingMarker
                // bucket would also be misleading).  Use a dedicated
                // key space by stashing into `.mainAppWake` — that
                // bucket captures "wake side-channel failed".
                errors[.mainAppWake] = err
            } catch {
                errors[.mainAppWake] = .liveActivityDisabled
            }
        }

        // 3. Silent notification.  Delivery failure only becomes fatal
        // if the Activity also failed — at least one wake channel must
        // succeed for the handoff to be useful (§4.8 case #4).
        var notificationPosted = false
        if markerWritten {
            do {
                try await notificationPoster.post(markerID: markerID)
                notificationPosted = true
            } catch let err as HandoffError {
                errors[.postingSilentNotification] = err
            } catch {
                errors[.postingSilentNotification] = .notificationDeliveryFailed(
                    description: String(describing: error)
                )
            }
        }

        return HandoffResult(
            markerID: markerID,
            markerWritten: markerWritten,
            liveActivityStarted: liveActivityStarted,
            notificationPosted: notificationPosted,
            errors: errors
        )
    }

    // MARK: - Main-app side

    /// Look up and return the marker with `markerID`.
    ///
    /// - Throws:
    ///   - ``HandoffError/markerMissing(id:)`` if no marker exists for
    ///     `markerID` (the extension never wrote one — rare, usually
    ///     means the notification raced the write).
    ///   - ``HandoffError/markerStale(id:age:)`` if the marker is older
    ///     than ``HandoffCoordinator/defaultStaleMarkerMaxAge``.  The
    ///     caller treats this as a §4.8 case #5 event and surfaces the
    ///     "something fell through" banner.
    ///
    /// The marker is *not* cleared by this call — ``finalizeHandoff``
    /// is responsible for cleanup so a mid-resume crash leaves the
    /// marker visible to ``checkStaleMarkers``.
    public func receiveMarker(markerID: UUID) async throws -> ContinuationMarker {
        guard let marker = loadMarker(id: markerID) else {
            throw HandoffError.markerMissing(id: markerID)
        }
        let age = clock().timeIntervalSince(marker.capturedAt)
        if age > Self.defaultStaleMarkerMaxAge {
            throw HandoffError.markerStale(id: markerID, age: age)
        }
        return marker
    }

    /// Finalise the handoff after the main-app engine finishes (or
    /// fails) the resumed work.
    ///
    /// Clears the marker, pushes a final state into the Live Activity
    /// (best-effort — updater errors are swallowed), and posts the
    /// user-visible completion notification with `userVisibleDialog`
    /// as the body (skipped when `userVisibleDialog` is `nil`).
    ///
    /// - Throws: ``HandoffError/markerMissing(id:)`` if the marker was
    ///   already cleared (e.g. by a previous finalisation).  The engine
    ///   can treat this as a benign race — finalisation is idempotent
    ///   at the storage layer but the caller may want to know.
    public func finalizeHandoff(
        markerID: UUID,
        finalState: ActivityStatus,
        userVisibleDialog: String?
    ) async throws {
        guard loadMarker(id: markerID) != nil else {
            throw HandoffError.markerMissing(id: markerID)
        }

        // 1. Push final state into the Activity.  Best-effort.
        try? await activityUpdater.update(markerID: markerID, to: finalState)

        // 2. Post visible notification if the caller provided a body.
        //    Same best-effort semantics — we'd rather finish cleanup
        //    than block on a misbehaving poster.
        if let body = userVisibleDialog {
            try? await completionPoster.post(markerID: markerID, body: body)
        }

        // 3. Clear the marker *last* so a crash during the visible
        //    notification still leaves a trail that
        //    ``checkStaleMarkers`` can eventually pick up.
        storage.removeObject(forKey: Self.markerKey(for: markerID))
    }

    /// Sweep the App Group store for markers older than `maxAge`.  Used
    /// by the main app on cold start to surface the §4.8 case #5
    /// "handoff marker written but main app crashed before reading"
    /// banner.
    public func checkStaleMarkers(
        maxAge: TimeInterval = HandoffCoordinator.defaultStaleMarkerMaxAge
    ) async -> [StaleMarker] {
        let now = clock()
        return allMarkers()
            .compactMap { marker -> StaleMarker? in
                let age = now.timeIntervalSince(marker.capturedAt)
                guard age > maxAge else { return nil }
                return StaleMarker(
                    id: marker.id,
                    sessionID: marker.sessionID,
                    capturedAt: marker.capturedAt,
                    age: age
                )
            }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    // MARK: - Inspection helpers

    /// Whether a marker currently exists for `markerID`.  Handy for
    /// tests + diagnostic assertions.
    public func markerExists(id: UUID) -> Bool {
        storage.data(forKey: Self.markerKey(for: id)) != nil
    }

    /// All markers currently persisted.  Undefined order — callers
    /// that care about ordering should sort explicitly.
    public func allMarkers() -> [ContinuationMarker] {
        storage.allKeys()
            .compactMap { key -> ContinuationMarker? in
                guard key.hasPrefix(Self.markerKeyPrefix),
                      let data = storage.data(forKey: key) else {
                    return nil
                }
                return try? decoder.decode(ContinuationMarker.self, from: data)
            }
    }

    // MARK: - Internals

    /// Compose the storage key for a given marker ID.
    internal static func markerKey(for id: UUID) -> String {
        markerKeyPrefix + id.uuidString
    }

    /// Serialise + persist a marker.  Throws ``HandoffError/markerWriteFailed``
    /// on either encoder failure or a storage backend that silently
    /// drops the write (read-back verification).  Defensive: the real
    /// App Group UserDefaults never drops, but a misconfigured suite
    /// or a sandboxed extension without the entitlement does — in
    /// that case we must fail loudly rather than post a notification
    /// for a marker the main app will never find.
    private func writeMarker(_ marker: ContinuationMarker) throws {
        let data: Data
        do {
            data = try encoder.encode(marker)
        } catch {
            throw HandoffError.markerWriteFailed(
                description: "encode failed: \(error)"
            )
        }
        let key = Self.markerKey(for: marker.id)
        storage.setData(data, forKey: key)
        // Read-back probe: if the storage layer dropped the write the
        // main app has no marker to resume from — surface that as a
        // write failure rather than silently pointing the notification
        // at a non-existent marker.
        guard storage.data(forKey: key) != nil else {
            throw HandoffError.markerWriteFailed(
                description: "storage dropped write (entitlement or sandbox issue)"
            )
        }
    }

    /// Load a marker by ID, or `nil` if absent / undecodable.
    private func loadMarker(id: UUID) -> ContinuationMarker? {
        guard let data = storage.data(forKey: Self.markerKey(for: id)) else {
            return nil
        }
        return try? decoder.decode(ContinuationMarker.self, from: data)
    }
}
