//
//  ProgressStore.swift
//  AIAgentCore — Progress module (Wave 1 Agent A)
//
//  The single source of truth for in-flight Siri session state.  All
//  mutations funnel through ``apply(_:sessionID:)``; each flush
//  serialises the touched session via ``AppGroupBridge`` and posts a
//  Darwin notification so the snippet view reloads.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §3.2–§3.5.
//

import Foundation
#if canImport(Observation)
import Observation
#endif

// MARK: - Clock abstraction

/// Monotonic clock used for flush throttling.  Injected so tests can
/// scrub time deterministically.
public protocol ProgressClock: Sendable {
    /// Current wall-clock moment.
    func now() -> Date
}

/// Production clock backed by `Date()`.
public struct SystemProgressClock: ProgressClock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - Flush scheduler

/// Schedules the 50 ms text-delta flush and the 2 s forced checkpoint.
/// Injected so tests can fire the callbacks synchronously instead of
/// waiting on real timers.
public protocol FlushScheduler: AnyObject, Sendable {
    /// Request a flush in at most 50 ms.  Repeated calls before the
    /// pending fire coalesce (only one flush actually runs).
    func scheduleCoalescedFlush(_ action: @escaping @Sendable () -> Void)
    /// Cancel any coalesced flush that hasn't fired yet.  Called when
    /// an immediate-flush event arrives — the coalesced payload is
    /// already rolled into that write so firing again would be a
    /// wasted disk + Darwin round-trip.
    func cancelPendingFlush()
    /// Start the recurring 2 s checkpoint timer.
    func startCheckpointTimer(_ action: @escaping @Sendable () -> Void)
    /// Cancel all scheduled work (called at teardown).
    func cancelAll()
}

/// Default `DispatchQueue`-backed scheduler for production.
public final class SystemFlushScheduler: FlushScheduler, @unchecked Sendable {
    /// Maximum delay for a coalesced flush (50 ms ≈ 20 Hz).
    public static let coalesceInterval: DispatchTimeInterval = .milliseconds(50)
    /// Forced-checkpoint cadence.
    public static let checkpointInterval: DispatchTimeInterval = .seconds(2)

    private let queue: DispatchQueue
    private var pendingFlush: DispatchWorkItem?
    private var checkpointTimer: DispatchSourceTimer?
    private let lock = NSLock()

    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    public func scheduleCoalescedFlush(_ action: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if pendingFlush != nil { return }
        let work = DispatchWorkItem { [weak self] in
            self?.lock.lock()
            self?.pendingFlush = nil
            self?.lock.unlock()
            action()
        }
        pendingFlush = work
        queue.asyncAfter(deadline: .now() + Self.coalesceInterval, execute: work)
    }

    public func cancelPendingFlush() {
        lock.lock(); defer { lock.unlock() }
        pendingFlush?.cancel()
        pendingFlush = nil
    }

    public func startCheckpointTimer(_ action: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        checkpointTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.checkpointInterval,
                       repeating: Self.checkpointInterval)
        timer.setEventHandler(handler: action)
        timer.resume()
        checkpointTimer = timer
    }

    public func cancelAll() {
        lock.lock(); defer { lock.unlock() }
        pendingFlush?.cancel()
        pendingFlush = nil
        checkpointTimer?.cancel()
        checkpointTimer = nil
    }

    deinit {
        cancelAll()
    }
}

/// Manually-driven scheduler for tests.  Callbacks are stored and the
/// test drives them via ``firePendingFlush()`` / ``fireCheckpoint()``.
public final class ManualFlushScheduler: FlushScheduler, @unchecked Sendable {
    private var pendingFlush: (@Sendable () -> Void)?
    private var checkpoint: (@Sendable () -> Void)?
    private let lock = NSLock()

    public init() {}

    public func scheduleCoalescedFlush(_ action: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if pendingFlush != nil { return }
        pendingFlush = action
    }

    public func cancelPendingFlush() {
        lock.lock(); defer { lock.unlock() }
        pendingFlush = nil
    }

    public func startCheckpointTimer(_ action: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        checkpoint = action
    }

    public func cancelAll() {
        lock.lock(); defer { lock.unlock() }
        pendingFlush = nil
        checkpoint = nil
    }

    /// Fire the pending coalesced flush, if any.
    public func firePendingFlush() {
        lock.lock()
        let action = pendingFlush
        pendingFlush = nil
        lock.unlock()
        action?()
    }

    /// Whether a coalesced flush is currently pending.
    public var hasPendingFlush: Bool {
        lock.lock(); defer { lock.unlock() }
        return pendingFlush != nil
    }

    /// Fire the 2 s checkpoint callback, if installed.
    public func fireCheckpoint() {
        lock.lock()
        let action = checkpoint
        lock.unlock()
        action?()
    }
}

// MARK: - ProgressStore

/// Observable, main-actor-bound single source of truth for Siri
/// session state.
///
/// Retains up to ``maxSessions`` sessions (LRU eviction on
/// `lastUpdated`).  Each ``apply(_:sessionID:)`` either flushes
/// immediately or coalesces text deltas at 20 Hz per §3.4.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
@Observable
public final class ProgressStore {

    // MARK: Configuration

    /// LRU cap on in-memory + persisted sessions.  Spec §3.2 line 423.
    public static let maxSessions: Int = 5

    // MARK: Observable state

    /// All sessions currently tracked by the store, keyed by ID.
    public private(set) var sessions: [UUID: SiriSession] = [:]

    /// ID of the session currently receiving events.  `nil` when
    /// between sessions.
    public private(set) var activeSessionID: UUID?

    // MARK: Dependencies

    private let bridge: AppGroupBridge
    private let clock: ProgressClock
    private let scheduler: FlushScheduler

    // MARK: Internal throttling state

    /// Pending text delta accumulated inside the 50 ms window.  Keyed
    /// by session ID so concurrent sessions don't cross-pollute.
    private var pendingTextDelta: [UUID: String] = [:]
    /// Sessions that have an in-flight coalesced flush scheduled.
    private var scheduledFlushes: Set<UUID> = []
    /// Last time the store flushed a given session — used to bound
    /// the forced 2 s checkpoint.
    private var lastFlushedAt: [UUID: Date] = [:]

    // MARK: Shared instance

    /// Process-wide shared store.  Initialised lazily; the first
    /// access performs the App Group rehydrate.
    public static let shared: ProgressStore = ProgressStore()

    // MARK: Init

    /// Convenience initialiser used by ``shared``.
    public convenience init() {
        self.init(
            bridge: AppGroupBridge.shared,
            clock: SystemProgressClock(),
            scheduler: SystemFlushScheduler(queue: .main)
        )
    }

    /// Designated initialiser.  All collaborators are injectable so
    /// tests can run without timers / real UserDefaults.
    public init(
        bridge: AppGroupBridge,
        clock: ProgressClock,
        scheduler: FlushScheduler
    ) {
        self.bridge = bridge
        self.clock = clock
        self.scheduler = scheduler
        rehydrate()
        installCheckpointTimer()
    }

    // MARK: - Public API

    /// Create a new session and mark it active.
    ///
    /// Returns the new session ID.  Evicts the LRU session if the cap
    /// is exceeded.  Session starts in `.idle` status; call
    /// ``apply(_:sessionID:)`` with `.routed` to move to `.executing`.
    @discardableResult
    public func createSession(originalQuery: String) -> UUID {
        let id = UUID()
        let now = clock.now()
        let session = SiriSession(
            id: id,
            status: .idle,
            currentAction: "",
            responseText: "",
            activeTool: nil,
            permissionPrompt: nil,
            history: [],
            toolResults: [],
            grantedPermissions: [],
            startedAt: now,
            lastUpdated: now,
            originalQuery: originalQuery
        )
        sessions[id] = session
        activeSessionID = id
        bridge.activeSessionID = id
        evictIfNeeded()
        flushNow(sessionID: id)
        return id
    }

    /// Look up a session by ID.  Returns `nil` for unknown IDs.
    public func session(id: UUID) -> SiriSession? {
        sessions[id]
    }

    /// Apply an agent event to a session.
    ///
    /// - Parameters:
    ///   - event: the event to merge.
    ///   - sessionID: target session.  When `nil`, the event targets
    ///     ``activeSessionID``.  If there is no active session, a
    ///     fresh session is created (defensive — matches §3.7 resume
    ///     semantics for cold-start).
    public func apply(_ event: AgentEvent, sessionID: UUID? = nil) {
        let targetID = sessionID ?? activeSessionID ?? createSession(originalQuery: "")
        if sessions[targetID] == nil {
            // Unknown session (caller passed an ID we've never seen).
            // Create it rather than dropping the event — the engine
            // may be rehydrating after handoff.
            let now = clock.now()
            sessions[targetID] = SiriSession(
                id: targetID,
                status: .idle,
                startedAt: now,
                lastUpdated: now
            )
        }

        var session = sessions[targetID]!
        session.lastUpdated = clock.now()
        mutate(&session, with: event)
        sessions[targetID] = session

        if activeSessionID == nil {
            activeSessionID = targetID
            bridge.activeSessionID = targetID
        }

        // Flush policy: text deltas coalesce at 20 Hz; everything
        // else flushes immediately.  See §3.4.
        if event.requiresImmediateFlush {
            // If a coalesced flush was scheduled, fold it in now.
            // We also cancel the scheduler's pending callback — the
            // immediate flush has already written the accumulated
            // state, so firing the coalesced one would be redundant.
            if scheduledFlushes.contains(targetID) {
                scheduledFlushes.remove(targetID)
                scheduler.cancelPendingFlush()
            }
            pendingTextDelta[targetID] = nil
            flushNow(sessionID: targetID)
        } else {
            scheduleCoalescedFlush(for: targetID)
        }
    }

    /// Force-flush every session right now (useful when the extension
    /// is about to suspend).
    public func flushAllNow() {
        for id in sessions.keys {
            flushNow(sessionID: id)
        }
    }

    /// Number of flushes performed since the store was initialised —
    /// exposed for test instrumentation.
    public private(set) var flushCount: Int = 0

    // MARK: - Internals

    /// Merge an event into a mutable session.  Pure function; does
    /// not touch timers / bridge.
    private func mutate(_ session: inout SiriSession, with event: AgentEvent) {
        switch event {
        case .routed(let schema, let originalText):
            session.status = .executing
            session.currentAction = Self.actionLine(for: schema, query: originalText)
            if session.originalQuery.isEmpty { session.originalQuery = originalText }

        case .thinking:
            session.status = .executing
            session.currentAction = "Thinking…"
            session.activeTool = nil

        case .toolStart(let name, let humanStatus):
            session.status = .executing
            session.currentAction = humanStatus
            session.activeTool = ToolProgress(name: name, humanStatus: humanStatus)

        case .toolProgress(let name, let detail):
            session.currentAction = detail
            if var tool = session.activeTool, tool.name == name {
                tool.lastDetail = detail
                session.activeTool = tool
            } else {
                session.activeTool = ToolProgress(name: name, humanStatus: detail, lastDetail: detail)
            }

        case .toolEnd(let name, let summary):
            let record = ToolCallRecord(
                tool: name,
                summary: summary,
                startedAt: session.lastUpdated,
                endedAt: session.lastUpdated
            )
            session.toolResults.append(record)
            // Clear activeTool iff it matches the one that ended.
            if session.activeTool?.name == name {
                session.activeTool = nil
            }
            session.currentAction = summary

        case .textDelta(let chunk):
            // If this delta is arriving outside the coalesced path
            // (e.g. on a forced flush) it still appends correctly.
            session.responseText.append(chunk)

        case .permissionNeeded(let reason):
            let bridge = PermissionReasonBridge(from: reason)
            session.permissionPrompt = bridge
            // Security's `PermissionReason` carries a typed
            // `ResourceIdentifier`; the protocol surface does not.
            // Use the lookup key when available (for the concrete
            // type) and fall back to the tool name otherwise.
            let resourceString: String
            if let concrete = reason as? PermissionReason {
                resourceString = concrete.resource.lookupKey
            } else {
                resourceString = reason.tool
            }
            session.status = .awaitingPermission(tool: reason.tool, resource: resourceString)
            session.currentAction = "Waiting for permission…"

        case .error(let err):
            // Progress tier doesn't route dispositions — Errors
            // module's `DispositionRouter` owns that.  We just mark
            // the session suspended as a safe default; the engine
            // will refine state on the next event.
            session.status = .suspended(reason: .handoffFailed, at: session.lastUpdated)
            session.currentAction = err.message.isEmpty ? "Something went wrong." : err.message

        case .complete(let finalText):
            session.responseText = finalText
            session.status = .complete
            session.activeTool = nil
            session.permissionPrompt = nil
            session.currentAction = "Done."

        case .cancelled(let reason):
            session.status = .aborted
            session.activeTool = nil
            session.permissionPrompt = nil
            session.currentAction = Self.cancelLine(for: reason)
        }
    }

    /// Persist + notify for a single session.
    private func flushNow(sessionID: UUID) {
        guard let session = sessions[sessionID] else { return }
        bridge.save(session)
        bridge.postDarwinNotification()
        lastFlushedAt[sessionID] = clock.now()
        flushCount &+= 1
    }

    /// Schedule a 50 ms coalesced flush for the given session.
    private func scheduleCoalescedFlush(for sessionID: UUID) {
        guard !scheduledFlushes.contains(sessionID) else { return }
        scheduledFlushes.insert(sessionID)
        scheduler.scheduleCoalescedFlush { [weak self] in
            // Callback comes back on the scheduler's queue (main for
            // production, synchronous for tests).  Hop to main-actor
            // isolation without enqueuing a Task — tests need the
            // flush to complete before the test observer reads.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduledFlushes.remove(sessionID)
                self.flushNow(sessionID: sessionID)
            }
        }
    }

    /// Install the recurring forced-checkpoint timer (§3.4).
    private func installCheckpointTimer() {
        scheduler.startCheckpointTimer { [weak self] in
            MainActor.assumeIsolated {
                self?.runCheckpoint()
            }
        }
    }

    /// Forced checkpoint: flush any session whose last flush is older
    /// than the checkpoint interval.
    private func runCheckpoint() {
        let threshold = clock.now().addingTimeInterval(-2.0)
        for (id, _) in sessions {
            let last = lastFlushedAt[id] ?? .distantPast
            if last <= threshold {
                flushNow(sessionID: id)
            }
        }
    }

    /// Evict the least-recently-updated session if the cap is
    /// exceeded.  Called after every mutation path that adds a
    /// session.
    private func evictIfNeeded() {
        guard sessions.count > Self.maxSessions else { return }
        // Sort ascending by lastUpdated and drop the oldest until
        // under the cap.
        let sortedIDs = sessions
            .sorted { $0.value.lastUpdated < $1.value.lastUpdated }
            .map { $0.key }
        let overflow = sessions.count - Self.maxSessions
        for id in sortedIDs.prefix(overflow) {
            sessions.removeValue(forKey: id)
            pendingTextDelta.removeValue(forKey: id)
            lastFlushedAt.removeValue(forKey: id)
            scheduledFlushes.remove(id)
            bridge.remove(id: id)
            if activeSessionID == id { activeSessionID = nil }
        }
        if activeSessionID == nil {
            bridge.activeSessionID = nil
        }
    }

    /// Rehydrate in-memory sessions from App Group on startup.
    private func rehydrate() {
        let persisted = bridge.allSessions()
        for session in persisted.suffix(Self.maxSessions) {
            sessions[session.id] = session
            lastFlushedAt[session.id] = session.lastUpdated
        }
        activeSessionID = bridge.activeSessionID.flatMap { id in
            sessions[id] != nil ? id : nil
        }
    }

    // MARK: - Derivations

    /// Generate the default "currentAction" line for a routed event.
    static func actionLine(for schema: RoutingSchema, query: String) -> String {
        switch schema {
        case .filesSearch: return "Searching files…"
        case .browserSearch: return "Looking online…"
        case .notesCreate: return "Jotting that down…"
        case .filesOpenFile: return "Opening file…"
        case .custom:
            return query.isEmpty ? "On it…" : "On it — “\(query)”"
        }
    }

    static func cancelLine(for reason: CancelReason) -> String {
        switch reason {
        case .userCancelledViaSiri, .userCancelledViaActivity: return "Stopped."
        case .timeout: return "Timed out."
        case .systemInterrupt: return "Interrupted."
        }
    }
}
