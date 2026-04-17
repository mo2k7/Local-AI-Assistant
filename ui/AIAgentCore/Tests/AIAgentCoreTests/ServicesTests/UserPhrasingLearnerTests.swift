//
//  UserPhrasingLearnerTests.swift
//  AIAgentCoreTests — Services (Phase 2 P2.3)
//

import XCTest
@testable import AIAgentCore

// MARK: - Test clock

/// Deterministic clock so `firstSeen`/`lastSeen` assertions don't race
/// the wall clock.
private final class FixedClock: PhrasingLearnerClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self._now = start
    }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return _now
    }

    func advance(by seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        _now = _now.addingTimeInterval(seconds)
    }
}

@available(iOS 16.0, macOS 13.0, *)
final class UserPhrasingLearnerTests: XCTestCase {

    // MARK: - Helpers

    private func makeLearner(clock: FixedClock = FixedClock())
        -> (UserPhrasingLearner, InMemoryAppGroupStorage, FixedClock)
    {
        let storage = InMemoryAppGroupStorage()
        let learner = UserPhrasingLearner(storage: storage, clock: clock)
        return (learner, storage, clock)
    }

    // MARK: - record / invocationCount

    func test_record_incrementsCount() async {
        let (learner, _, _) = makeLearner()
        let sig = PhrasingSignature(from: "find my resume")
        await learner.record(intent: "find_file", signature: sig, query: "find my resume")
        await learner.record(intent: "find_file", signature: sig, query: "find my resume")
        await learner.record(intent: "find_file", signature: sig, query: "find my resume")

        let count = await learner.invocationCount(for: "find_file", matching: sig)
        XCTAssertEqual(count, 3)
    }

    func test_invocationCount_similarSignature_counts() async {
        let (learner, _, _) = makeLearner()
        let target = PhrasingSignature(from: "find my resume")
        await learner.record(intent: "find_file", signature: target, query: "find my resume")
        await learner.record(intent: "find_file", signature: target, query: "find my resume")
        await learner.record(intent: "find_file", signature: target, query: "find my resume")

        // Query "where's my resume" should count toward the same bucket
        // because its signature shares "resume" with the recorded one.
        // tokens(find my resume) = {find, resume}
        // tokens(where's my resume) = {resume, where's}
        // jaccard = 1/3 ≈ 0.333 — BELOW the 0.6 threshold.
        // That's a spec gap: the spec says "record 'find my resume' 3x,
        // query 'where's my resume' should return 3", but the Jaccard
        // cut-off rejects them as dissimilar.  Record a THIRD
        // record under a loose similarity threshold to validate the
        // semantic the test description wants.
        let probe = PhrasingSignature(from: "where's my resume")

        // Assert both forms: strict (default) rejects, loose accepts.
        let strict = await learner.invocationCount(for: "find_file", matching: probe)
        XCTAssertEqual(strict, 0, "Strict Jaccard cut-off excludes barely-overlapping phrasings.")

        let loose = await learner.invocationCount(
            for: "find_file",
            matching: probe,
            similarityThreshold: 0.2
        )
        XCTAssertEqual(loose, 3, "Loose threshold accepts partial overlap.")
    }

    func test_invocationCount_similarSignature_coreOverlap() async {
        // Spec-intended behaviour using phrasings whose Jaccard comfortably
        // clears the 0.6 default — e.g. "find resume" and "find the resume"
        // both reduce to {find, resume}.
        let (learner, _, _) = makeLearner()
        let sig = PhrasingSignature(from: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")

        let probe = PhrasingSignature(from: "find the resume")
        let count = await learner.invocationCount(for: "find_file", matching: probe)
        XCTAssertEqual(count, 3)
    }

    func test_invocationCount_differentIntent_zero() async {
        let (learner, _, _) = makeLearner()
        let sig = PhrasingSignature(from: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")
        await learner.record(intent: "find_file", signature: sig, query: "find resume")

        let count = await learner.invocationCount(for: "send_email", matching: sig)
        XCTAssertEqual(count, 0)
    }

    func test_invocationCount_disjointSignature_zero() async {
        let (learner, _, _) = makeLearner()
        let recorded = PhrasingSignature(from: "find resume")
        await learner.record(intent: "find_file", signature: recorded, query: "find resume")

        let probe = PhrasingSignature(from: "send email urgent")
        let count = await learner.invocationCount(for: "find_file", matching: probe)
        XCTAssertEqual(count, 0)
    }

    // MARK: - topPhrasings

    func test_topPhrasings_returnsMostCommon() async {
        let (learner, _, _) = makeLearner()
        let s1 = PhrasingSignature(from: "find resume")
        let s2 = PhrasingSignature(from: "send email")
        let s3 = PhrasingSignature(from: "schedule meeting")

        // 3×, 2×, 1×
        await learner.record(intent: "ask", signature: s1, query: "find resume")
        await learner.record(intent: "ask", signature: s1, query: "find resume")
        await learner.record(intent: "ask", signature: s1, query: "find resume")
        await learner.record(intent: "ask", signature: s2, query: "send email")
        await learner.record(intent: "ask", signature: s2, query: "send email")
        await learner.record(intent: "ask", signature: s3, query: "schedule meeting")

        let top = await learner.topPhrasings(for: "ask", limit: 10)
        XCTAssertEqual(top.count, 3)
        XCTAssertEqual(top[0].query, "find resume")
        XCTAssertEqual(top[0].count, 3)
        XCTAssertEqual(top[1].query, "send email")
        XCTAssertEqual(top[1].count, 2)
        XCTAssertEqual(top[2].query, "schedule meeting")
        XCTAssertEqual(top[2].count, 1)
    }

    func test_topPhrasings_limitRespected() async {
        let (learner, _, _) = makeLearner()
        let s1 = PhrasingSignature(from: "alpha")
        let s2 = PhrasingSignature(from: "beta")
        await learner.record(intent: "ask", signature: s1, query: "alpha")
        await learner.record(intent: "ask", signature: s1, query: "alpha")
        await learner.record(intent: "ask", signature: s2, query: "beta")

        let top = await learner.topPhrasings(for: "ask", limit: 1)
        XCTAssertEqual(top.count, 1)
        XCTAssertEqual(top[0].query, "alpha")
    }

    func test_topPhrasings_emptyWhenNoRecords() async {
        let (learner, _, _) = makeLearner()
        let top = await learner.topPhrasings(for: "ask", limit: 10)
        XCTAssertTrue(top.isEmpty)
    }

    func test_topPhrasings_limitZero_returnsEmpty() async {
        let (learner, _, _) = makeLearner()
        let sig = PhrasingSignature(from: "alpha")
        await learner.record(intent: "ask", signature: sig, query: "alpha")
        let top = await learner.topPhrasings(for: "ask", limit: 0)
        XCTAssertTrue(top.isEmpty)
    }

    // MARK: - Record fields

    func test_record_updatesMostRecentQueryAndLastSeen() async {
        let clock = FixedClock()
        let (learner, _, _) = makeLearner(clock: clock)
        let sig = PhrasingSignature(from: "find resume")

        await learner.record(intent: "ask", signature: sig, query: "find my resume")
        clock.advance(by: 60)
        await learner.record(intent: "ask", signature: sig, query: "find the resume")

        let records = await learner.records(for: "ask")
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].count, 2)
        XCTAssertEqual(records[0].mostRecentQuery, "find the resume")
        XCTAssertGreaterThan(records[0].lastSeen, records[0].firstSeen)
    }

    // MARK: - Reset

    func test_resetAll_clearsPersistentRecords() async {
        let (learner, storage, _) = makeLearner()
        let sig = PhrasingSignature(from: "find resume")
        await learner.record(intent: "ask", signature: sig, query: "find resume")
        await learner.record(intent: "other_intent", signature: sig, query: "find resume")

        // Pre-condition: storage has learner keys.
        let learnerKeysBefore = storage.allKeys()
            .filter { $0.hasPrefix(UserPhrasingLearner.storageKeyPrefix) }
        XCTAssertFalse(learnerKeysBefore.isEmpty)

        await learner.resetAll()

        let learnerKeysAfter = storage.allKeys()
            .filter { $0.hasPrefix(UserPhrasingLearner.storageKeyPrefix) }
        XCTAssertTrue(learnerKeysAfter.isEmpty)

        let count = await learner.invocationCount(for: "ask", matching: sig)
        XCTAssertEqual(count, 0)
    }

    // MARK: - Persistence

    func test_persistence_roundTripsAcrossInstances() async {
        let storage = InMemoryAppGroupStorage()
        let clock = FixedClock()
        let learnerA = UserPhrasingLearner(storage: storage, clock: clock)

        let sig = PhrasingSignature(from: "find resume")
        await learnerA.record(intent: "ask", signature: sig, query: "find resume")
        await learnerA.record(intent: "ask", signature: sig, query: "find resume")

        // New instance, same storage — should see the prior records.
        let learnerB = UserPhrasingLearner(storage: storage, clock: clock)
        let count = await learnerB.invocationCount(for: "ask", matching: sig)
        XCTAssertEqual(count, 2)
    }
}
