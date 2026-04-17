//
//  IntentDonorTests.swift
//  AIAgentCoreTests — Services (Phase 2 P2.3)
//

import XCTest
@testable import AIAgentCore

@available(iOS 16.0, macOS 13.0, *)
final class IntentDonorTests: XCTestCase {

    // MARK: - Fixtures

    private func makeFixtures() -> (IntentDonor, InMemoryIntentDonationSink, UserPhrasingLearner) {
        let sink = InMemoryIntentDonationSink()
        let storage = InMemoryAppGroupStorage()
        let learner = UserPhrasingLearner(storage: storage)
        let donor = IntentDonor(sink: sink, learner: learner)
        return (donor, sink, learner)
    }

    // MARK: - Threshold gate

    func test_donateIfReady_belowThreshold_doesNotDonate() async {
        let (donor, sink, _) = makeFixtures()
        let sessionID = UUID()

        // Two invocations — under the 3-count threshold.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: sessionID
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )

        XCTAssertTrue(sink.donations.isEmpty)
    }

    func test_donateIfReady_atThreshold_donates() async {
        let (donor, sink, _) = makeFixtures()

        // Three invocations → donation fires on the third.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        let finalSession = UUID()
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: finalSession
        )

        XCTAssertEqual(sink.donations.count, 1)
        XCTAssertEqual(sink.donations.first?.intent, "ask")
        XCTAssertEqual(sink.donations.first?.query, "find resume")
        XCTAssertEqual(sink.donations.first?.sessionID, finalSession)
    }

    func test_donateIfReady_aboveThreshold_donatesOnce_perSession() async {
        let (donor, sink, _) = makeFixtures()
        let sessionID = UUID()

        // Get to threshold with different sessions so the per-session
        // idempotency guard doesn't short-circuit before we intend it to.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )

        // First hit within this session crosses the threshold → 1 donation.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: sessionID
        )
        XCTAssertEqual(sink.donations.count, 1)

        // Subsequent hits within the same session — must NOT donate again.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: sessionID
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: sessionID
        )

        XCTAssertEqual(sink.donations.count, 1, "Donor must de-dupe within a session.")
    }

    // MARK: - Similarity-aware counting

    func test_donateIfReady_similarPhrasingsAccumulate() async {
        let (donor, sink, _) = makeFixtures()

        // Three different-but-similar queries, all above the Jaccard
        // cut-off.  Under the "accumulate counts across similar
        // signatures" rule the third call crosses the threshold.
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find the resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "please find resume", sessionID: UUID()
        )

        XCTAssertEqual(sink.donations.count, 1)
    }

    // MARK: - Intent isolation

    func test_donateIfReady_differentIntents_countedSeparately() async {
        let (donor, sink, _) = makeFixtures()

        // 3x on intent A → donates.
        for _ in 0..<3 {
            await donor.donateIfReady(
                intent: "ask", originalQuery: "find resume", sessionID: UUID()
            )
        }
        // 2x on intent B → does NOT donate.
        for _ in 0..<2 {
            await donor.donateIfReady(
                intent: "search", originalQuery: "find resume", sessionID: UUID()
            )
        }

        XCTAssertEqual(sink.donations.count, 1)
        XCTAssertEqual(sink.donations.first?.intent, "ask")
    }

    // MARK: - Reset

    func test_resetLearning_clearsCounts() async {
        let (donor, sink, learner) = makeFixtures()

        // Build up a full threshold but don't donate yet by stopping
        // at 2 invocations …
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        XCTAssertTrue(sink.donations.isEmpty)

        // … reset, then invoke twice more.  Before reset, 2+2=4 would
        // trigger donation on the 3rd call; after reset, the counter
        // resets so only 2 invocations remain — no donation.
        await donor.resetLearning()
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )
        await donor.donateIfReady(
            intent: "ask", originalQuery: "find resume", sessionID: UUID()
        )

        XCTAssertTrue(sink.donations.isEmpty, "Reset must clear the learner's counters.")

        // Verify via the learner directly too.
        let sig = PhrasingSignature(from: "find resume")
        let count = await learner.invocationCount(for: "ask", matching: sig)
        XCTAssertEqual(count, 2, "Counter should reflect only post-reset invocations.")
    }

    func test_resetLearning_clearsPerSessionIdempotency() async {
        let (donor, sink, _) = makeFixtures()

        // Donate once.
        for _ in 0..<3 {
            await donor.donateIfReady(
                intent: "ask", originalQuery: "find resume", sessionID: UUID()
            )
        }
        XCTAssertEqual(sink.donations.count, 1)

        // Reset — global dedupe should reset too, so re-crossing the
        // threshold on the same phrasing should donate again.
        await donor.resetLearning()
        sink.reset()

        for _ in 0..<3 {
            await donor.donateIfReady(
                intent: "ask", originalQuery: "find resume", sessionID: UUID()
            )
        }
        XCTAssertEqual(sink.donations.count, 1)
    }

    // MARK: - Failing sink

    /// Sink that always throws — used to verify the donor swallows
    /// donation errors and never propagates them to the caller.
    private struct FailingSink: IntentDonationSink {
        struct Boom: Error {}
        func donate(intent: String, query: String, sessionID: UUID) async throws {
            throw Boom()
        }
    }

    func test_donateIfReady_sinkThrows_doesNotPropagate() async {
        let storage = InMemoryAppGroupStorage()
        let learner = UserPhrasingLearner(storage: storage)
        let donor = IntentDonor(sink: FailingSink(), learner: learner)

        // Cross the threshold — the donor must not throw.
        for _ in 0..<3 {
            await donor.donateIfReady(
                intent: "ask", originalQuery: "find resume", sessionID: UUID()
            )
        }

        // If we got here, the error was swallowed.  The signature
        // should NOT have been marked as donated (so a retry can
        // succeed later with a working sink).
        let sig = PhrasingSignature(from: "find resume")
        let wasDonated = await donor.hasDonated(signature: sig, in: UUID())
        XCTAssertFalse(wasDonated)
    }
}
