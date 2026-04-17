//
//  HandoffCoordinatorTests.swift
//  AIAgentCoreTests — Continuation module (Wave 2 Agent G)
//
//  Behavioural coverage for ``HandoffCoordinator`` — extension-side
//  escalation, main-app marker receipt, finalisation, and stale-marker
//  sweeping.  Mocks the silent-notification poster, the Live Activity
//  starter, the Activity updater and the visible-notification poster
//  so no real UNUC / ActivityKit calls fire.
//
//  Spec references: §4.3, §4.4, §4.8.
//

import XCTest
@testable import AIAgentCore

// MARK: - Mocks

/// Records every call without fanning out to real UNUC.
final class MockSilentNotificationPoster: SilentNotificationPoster, @unchecked Sendable {
    struct Call: Equatable {
        let markerID: UUID
    }
    private let lock = NSLock()
    private var _calls: [Call] = []
    /// If non-nil, `post` throws this error.  Reset to `nil` to simulate success.
    var errorToThrow: Error?

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func post(markerID: UUID) async throws {
        if let err = errorToThrow { throw err }
        record(.init(markerID: markerID))
    }

    private func record(_ call: Call) {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
    }
}

/// Records every call to `start`, optionally throwing to simulate
/// quota exhaustion or Settings-disabled Activities.
final class MockLiveActivityStarter: LiveActivityStarter, @unchecked Sendable {
    struct Call: Equatable {
        let sessionID: UUID
        let originalQuery: String
    }
    private let lock = NSLock()
    private var _calls: [Call] = []
    var errorToThrow: Error?
    /// Handle returned on successful start.
    var handleID: String = "activity-mock"

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func start(sessionID: UUID, originalQuery: String) async throws -> LiveActivityHandle {
        if let err = errorToThrow { throw err }
        record(.init(sessionID: sessionID, originalQuery: originalQuery))
        return LiveActivityHandle(id: handleID)
    }

    private func record(_ call: Call) {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
    }
}

/// Records Activity updates.
final class MockLiveActivityUpdater: LiveActivityUpdater, @unchecked Sendable {
    struct Call: Equatable {
        let markerID: UUID
        let status: ActivityStatus
    }
    private let lock = NSLock()
    private var _calls: [Call] = []

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func update(markerID: UUID, to status: ActivityStatus) async throws {
        record(.init(markerID: markerID, status: status))
    }

    private func record(_ call: Call) {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
    }
}

/// Records completion-notification posts.
final class MockCompletionNotificationPoster: CompletionNotificationPoster, @unchecked Sendable {
    struct Call: Equatable {
        let markerID: UUID
        let body: String
    }
    private let lock = NSLock()
    private var _calls: [Call] = []

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func post(markerID: UUID, body: String) async throws {
        record(.init(markerID: markerID, body: body))
    }

    private func record(_ call: Call) {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
    }
}

// MARK: - HandoffCoordinatorTests

final class HandoffCoordinatorTests: XCTestCase {

    // MARK: Fixtures

    var storage: InMemoryAppGroupStorage!
    var poster: MockSilentNotificationPoster!
    var starter: MockLiveActivityStarter!
    var updater: MockLiveActivityUpdater!
    var completion: MockCompletionNotificationPoster!
    var clock: ClockStub!
    var coordinator: HandoffCoordinator!

    /// Simple settable clock stub — tests advance ``now`` by writing
    /// to it directly.  We use a class so the coordinator's
    /// `@Sendable () -> Date` closure always reads the latest value.
    final class ClockStub: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: Date
        init(start: Date) { self._now = start }
        var now: Date {
            get { lock.lock(); defer { lock.unlock() }; return _now }
            set { lock.lock(); _now = newValue; lock.unlock() }
        }
    }

    override func setUp() {
        super.setUp()
        storage = InMemoryAppGroupStorage()
        poster = MockSilentNotificationPoster()
        starter = MockLiveActivityStarter()
        updater = MockLiveActivityUpdater()
        completion = MockCompletionNotificationPoster()
        clock = ClockStub(start: Date(timeIntervalSince1970: 1_734_000_000))
        let clockRef = clock!
        coordinator = HandoffCoordinator(
            storage: storage,
            appGroupBridge: AppGroupBridge(storage: storage),
            notificationPoster: poster,
            activityStarter: starter,
            activityUpdater: updater,
            completionPoster: completion,
            clock: { clockRef.now }
        )
    }

    override func tearDown() {
        coordinator = nil
        clock = nil
        completion = nil
        updater = nil
        starter = nil
        poster = nil
        storage = nil
        super.tearDown()
    }

    // MARK: Helpers

    func makeSnapshot(query: String = "find my resume") -> HandoffSnapshot {
        HandoffSnapshot(
            originalQuery: query,
            history: [
                .init(role: "user",
                      content: query,
                      timestamp: clock.now)
            ],
            toolResultsSoFar: [
                .init(toolName: "search_files",
                      argsJSON: #"{"q":"resume"}"#,
                      resultJSON: nil,
                      completedAt: nil)
            ],
            partialResponseText: "Looking…",
            grantsActiveIDs: [UUID()]
        )
    }

    // MARK: - escalate

    func test_escalate_allStepsSucceed_returnsSuccessful() async {
        let sessionID = UUID()
        let snapshot = makeSnapshot()

        let result = await coordinator.escalate(sessionID: sessionID, snapshot: snapshot)

        XCTAssertTrue(result.markerWritten)
        XCTAssertTrue(result.liveActivityStarted)
        XCTAssertTrue(result.notificationPosted)
        XCTAssertTrue(result.isSuccessful)
        XCTAssertTrue(result.errors.isEmpty)

        // Marker actually persisted.
        XCTAssertTrue(coordinator.markerExists(id: result.markerID))
        // Side-channel calls carry the right payload.
        XCTAssertEqual(poster.calls.count, 1)
        XCTAssertEqual(poster.calls.first?.markerID, result.markerID)
        XCTAssertEqual(starter.calls.count, 1)
        XCTAssertEqual(starter.calls.first?.sessionID, sessionID)
        XCTAssertEqual(starter.calls.first?.originalQuery, "find my resume")
    }

    func test_escalate_markerWriteFails_reportsError_notSuccessful() async {
        // Force a marker write failure by replacing the storage with
        // one that rejects writes.  Simplest approach: wire a failing
        // storage double into a fresh coordinator.
        let failingStorage = FailingStorage()
        let clockRef = clock!
        let failing = HandoffCoordinator(
            storage: failingStorage,
            notificationPoster: poster,
            activityStarter: starter,
            activityUpdater: updater,
            completionPoster: completion,
            clock: { clockRef.now }
        )

        let result = await failing.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        XCTAssertFalse(result.markerWritten)
        XCTAssertFalse(result.liveActivityStarted,
                       "Activity start is skipped when the marker can't be written.")
        XCTAssertFalse(result.notificationPosted,
                       "Silent notification is skipped when the marker can't be written.")
        XCTAssertFalse(result.isSuccessful)
        XCTAssertNotNil(result.errors[.writingMarker])
        if case .markerWriteFailed = result.errors[.writingMarker] {} else {
            XCTFail("expected .markerWriteFailed, got \(String(describing: result.errors[.writingMarker]))")
        }
    }

    /// Fallback path #1 — Activity quota is exhausted but the silent
    /// notification still fires.  Overall handoff is still successful.
    func test_escalate_liveActivityQuotaExhausted_notificationStillWorks_overallSuccessful() async {
        starter.errorToThrow = HandoffError.liveActivityQuotaExhausted

        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        XCTAssertTrue(result.markerWritten)
        XCTAssertFalse(result.liveActivityStarted)
        XCTAssertTrue(result.notificationPosted)
        XCTAssertTrue(result.isSuccessful,
                      "Notification-only handoff is still viable per §4.8 case #1.")
        XCTAssertEqual(result.errors[.mainAppWake], .liveActivityQuotaExhausted)
    }

    /// Fallback path #2 — Activity disabled in Settings.  Same outcome as quota.
    func test_escalate_liveActivityDisabled_notificationStillWorks() async {
        starter.errorToThrow = HandoffError.liveActivityDisabled

        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        XCTAssertTrue(result.markerWritten)
        XCTAssertFalse(result.liveActivityStarted)
        XCTAssertTrue(result.notificationPosted)
        XCTAssertTrue(result.isSuccessful)
        XCTAssertEqual(result.errors[.mainAppWake], .liveActivityDisabled)
    }

    /// Fallback path #4 — both Activity and notification fail.  Handoff is not
    /// successful; caller must mark the session .suspended(reason: .handoffFailed).
    func test_escalate_bothActivityAndNotificationFail_notSuccessful() async {
        starter.errorToThrow = HandoffError.liveActivityDisabled
        poster.errorToThrow = HandoffError.notificationDeliveryFailed(
            description: "throttled"
        )

        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        XCTAssertTrue(result.markerWritten,
                      "Marker still makes it to the App Group — future resumes can pick up via checkStaleMarkers.")
        XCTAssertFalse(result.liveActivityStarted)
        XCTAssertFalse(result.notificationPosted)
        XCTAssertFalse(result.isSuccessful)
        XCTAssertEqual(result.errors[.mainAppWake], .liveActivityDisabled)
        if case .notificationDeliveryFailed = result.errors[.postingSilentNotification] {
        } else {
            XCTFail("expected .notificationDeliveryFailed for silent notification stage")
        }
    }

    // MARK: - receiveMarker

    func test_receiveMarker_returnsMarker() async throws {
        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())
        XCTAssertTrue(result.markerWritten)

        let marker = try await coordinator.receiveMarker(markerID: result.markerID)
        XCTAssertEqual(marker.id, result.markerID)
        XCTAssertEqual(marker.originalQuery, "find my resume")
    }

    func test_receiveMarker_staleMarker_throws() async {
        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())
        XCTAssertTrue(result.markerWritten)

        // Advance the clock well past the stale threshold.
        clock.now = clock.now.addingTimeInterval(
            HandoffCoordinator.defaultStaleMarkerMaxAge + 60
        )

        do {
            _ = try await coordinator.receiveMarker(markerID: result.markerID)
            XCTFail("expected .markerStale throw")
        } catch let err as HandoffError {
            if case .markerStale(let id, let age) = err {
                XCTAssertEqual(id, result.markerID)
                XCTAssertGreaterThan(age, HandoffCoordinator.defaultStaleMarkerMaxAge)
            } else {
                XCTFail("expected .markerStale, got \(err)")
            }
        } catch {
            XCTFail("expected HandoffError, got \(error)")
        }
    }

    func test_receiveMarker_missingMarker_throws() async {
        let missingID = UUID()
        do {
            _ = try await coordinator.receiveMarker(markerID: missingID)
            XCTFail("expected .markerMissing throw")
        } catch let err as HandoffError {
            XCTAssertEqual(err, .markerMissing(id: missingID))
        } catch {
            XCTFail("expected HandoffError.markerMissing, got \(error)")
        }
    }

    // MARK: - finalizeHandoff

    func test_finalizeHandoff_clearsMarkerAndUpdatesActivity() async throws {
        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())
        XCTAssertTrue(coordinator.markerExists(id: result.markerID))

        try await coordinator.finalizeHandoff(
            markerID: result.markerID,
            finalState: .complete,
            userVisibleDialog: "All done — I found 3 matches."
        )

        XCTAssertFalse(coordinator.markerExists(id: result.markerID),
                       "Finalisation must clear the marker so subsequent stale-marker sweeps skip it.")
        XCTAssertEqual(updater.calls.count, 1)
        XCTAssertEqual(updater.calls.first?.markerID, result.markerID)
        XCTAssertEqual(updater.calls.first?.status, .complete)
        XCTAssertEqual(completion.calls.count, 1)
        XCTAssertEqual(completion.calls.first?.body, "All done — I found 3 matches.")
    }

    func test_finalizeHandoff_missingMarker_throws() async {
        do {
            try await coordinator.finalizeHandoff(
                markerID: UUID(),
                finalState: .complete,
                userVisibleDialog: nil
            )
            XCTFail("expected .markerMissing throw")
        } catch let err as HandoffError {
            if case .markerMissing = err {} else {
                XCTFail("expected .markerMissing, got \(err)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
    }

    func test_finalizeHandoff_nilDialog_skipsCompletionNotification() async throws {
        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        try await coordinator.finalizeHandoff(
            markerID: result.markerID,
            finalState: .cancelled,
            userVisibleDialog: nil
        )

        XCTAssertEqual(updater.calls.count, 1)
        XCTAssertTrue(completion.calls.isEmpty,
                      "nil dialog means no visible notification is posted.")
    }

    // MARK: - checkStaleMarkers

    func test_checkStaleMarkers_returnsOldOnes() async {
        // Fresh marker.
        let fresh = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        // Advance clock so the "fresh" one is now old.
        clock.now = clock.now.addingTimeInterval(
            HandoffCoordinator.defaultStaleMarkerMaxAge + 120
        )

        // Now write a truly fresh marker after the clock jump.
        let newOne = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())

        let stale = await coordinator.checkStaleMarkers()
        XCTAssertEqual(stale.count, 1,
                       "only the pre-jump marker should show up as stale")
        XCTAssertEqual(stale.first?.id, fresh.markerID)
        XCTAssertGreaterThan(stale.first?.age ?? 0,
                             HandoffCoordinator.defaultStaleMarkerMaxAge)
        // The fresh marker is untouched.
        XCTAssertTrue(coordinator.markerExists(id: newOne.markerID))
    }

    func test_checkStaleMarkers_respectsMaxAge() async {
        let r = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())
        // Advance clock 30 seconds — still below the default threshold
        // (10 min), but *above* a custom 10-second threshold.
        clock.now = clock.now.addingTimeInterval(30)

        let defaultSweep = await coordinator.checkStaleMarkers()
        XCTAssertTrue(defaultSweep.isEmpty,
                      "30s < 10m default threshold — nothing stale")

        let tightSweep = await coordinator.checkStaleMarkers(maxAge: 10)
        XCTAssertEqual(tightSweep.count, 1)
        XCTAssertEqual(tightSweep.first?.id, r.markerID)
    }

    func test_checkStaleMarkers_emptyStore_returnsEmpty() async {
        let stale = await coordinator.checkStaleMarkers()
        XCTAssertTrue(stale.isEmpty)
    }

    // MARK: - Correlation

    func test_markerID_roundTripsNotificationPayload() async {
        // The silent-notification payload carries the marker ID as a
        // UUID string.  Prove the value handed to the poster matches
        // the value the main app later reads back.
        let result = await coordinator.escalate(sessionID: UUID(), snapshot: makeSnapshot())
        let postedID = poster.calls.first?.markerID
        XCTAssertEqual(postedID, result.markerID)

        // Round-trip through the string form the notification uses.
        let asString = postedID?.uuidString
        XCTAssertNotNil(asString)
        let reparsed = UUID(uuidString: asString!)
        XCTAssertEqual(reparsed, result.markerID)
    }

    // MARK: - HandoffResult semantics

    func test_handoffResult_isSuccessful_requiresWrittenMarkerPlusAnyChannel() {
        let id = UUID()
        // Marker written + both channels: success.
        XCTAssertTrue(HandoffResult(
            markerID: id,
            markerWritten: true,
            liveActivityStarted: true,
            notificationPosted: true
        ).isSuccessful)

        // Marker written + only activity: success.
        XCTAssertTrue(HandoffResult(
            markerID: id,
            markerWritten: true,
            liveActivityStarted: true,
            notificationPosted: false
        ).isSuccessful)

        // Marker written + only notification: success.
        XCTAssertTrue(HandoffResult(
            markerID: id,
            markerWritten: true,
            liveActivityStarted: false,
            notificationPosted: true
        ).isSuccessful)

        // Marker written but no channel: failure.
        XCTAssertFalse(HandoffResult(
            markerID: id,
            markerWritten: true,
            liveActivityStarted: false,
            notificationPosted: false
        ).isSuccessful)

        // No marker: always failure.
        XCTAssertFalse(HandoffResult(
            markerID: id,
            markerWritten: false,
            liveActivityStarted: true,
            notificationPosted: true
        ).isSuccessful)
    }
}

// MARK: - Failing storage double

/// ``AppGroupStorage`` that silently swallows writes and reports empty
/// reads — simulates a sandboxed process without the App Group
/// entitlement, or a misconfigured suite name.  The coordinator's
/// read-back probe catches this and returns ``HandoffError/markerWriteFailed``.
final class FailingStorage: AppGroupStorage, @unchecked Sendable {
    let lock = NSLock()
    private var _writeAttempts: [String] = []

    var writeAttempts: [String] {
        lock.lock(); defer { lock.unlock() }
        return _writeAttempts
    }

    func data(forKey key: String) -> Data? { nil }
    func setData(_ data: Data?, forKey key: String) {
        lock.lock(); _writeAttempts.append(key); lock.unlock()
    }
    func string(forKey key: String) -> String? { nil }
    func setString(_ value: String?, forKey key: String) {}
    func removeObject(forKey key: String) {}
    func allKeys() -> [String] { [] }
}
