//
//  EngineIntentDonorIntegrationTests.swift
//  AIAgentCoreTests — Services (Phase 2 P2.3 — Wave 5 integration)
//
//  Covers the engine -> donor seam added in Wave 5:
//
//    - On a `.complete` stream event the engine calls
//      `IntentDonor.donateIfReady(...)` with `session.intentName`.
//    - When `session.intentName == nil` the engine does NOT call the
//      donor (back-compat with non-AppIntent callers).
//    - On the error / cancel paths the donor is never called.
//

import XCTest
@testable import AIAgentCore

@available(iOS 17.0, macOS 14.0, *)
final class EngineIntentDonorIntegrationTests: XCTestCase {

    // MARK: - Fakes

    /// No-op tool executor — none of these tests actually dispatch a
    /// tool call.
    private final class NoopExecutor: ToolExecutorProtocol, @unchecked Sendable {
        func execute(tool: String, args: [String: Any], sessionID: UUID) async throws -> String {
            "{}"
        }
    }

    /// Build an isolated donor wired to an in-memory sink + a fresh
    /// learner so the global singleton's state is never touched.
    private func makeDonor() -> (IntentDonor, InMemoryIntentDonationSink) {
        let sink = InMemoryIntentDonationSink()
        let storage = InMemoryAppGroupStorage()
        let learner = UserPhrasingLearner(storage: storage)
        let donor = IntentDonor(sink: sink, learner: learner)
        return (donor, sink)
    }

    /// Call the donor directly `threshold - 1` times so the next
    /// `donateIfReady` from the engine crosses the threshold and
    /// produces a donation. Uses distinct session IDs so the
    /// per-session idempotency guard in `IntentDonor` does not
    /// short-circuit before we intend it to.
    private func primeDonor(
        _ donor: IntentDonor,
        intent: String,
        query: String
    ) async {
        for _ in 0..<(IntentDonor.donationThreshold - 1) {
            await donor.donateIfReady(
                intent: intent,
                originalQuery: query,
                sessionID: UUID()
            )
        }
    }

    // MARK: - Happy path

    func test_engine_onComplete_callsDonor() async {
        let (donor, sink) = makeDonor()
        // Prime to one call below threshold so the engine's single
        // `.complete` triggers the donation.
        await primeDonor(donor, intent: "AskAgentIntent", query: "find my resume")

        let mock = MockLLMProvider(.events([
            .text(delta: "Found it."),
            .complete(finalContent: "Found it."),
        ]))

        let sessionID = UUID()
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(
                sessionID: sessionID,
                originalQuery: "find my resume",
                intentName: "AskAgentIntent"
            ),
            llmProvider: mock,
            toolExecutor: NoopExecutor(),
            intentDonor: donor
        )

        let outcome = await engine.submitQuery("find my resume")
        guard case .completed = outcome else {
            XCTFail("Expected .completed outcome, got \(outcome)")
            return
        }

        let donations = sink.donations
        XCTAssertEqual(donations.count, 1, "Engine must donate exactly once on successful completion.")
        XCTAssertEqual(donations.first?.intent, "AskAgentIntent")
        XCTAssertEqual(donations.first?.query, "find my resume")
        XCTAssertEqual(donations.first?.sessionID, sessionID)
    }

    // MARK: - Nil intentName => no donation

    func test_engine_noIntentName_doesNotCallDonor() async {
        let (donor, sink) = makeDonor()
        // Prime above threshold — if the engine *did* call the donor
        // this would definitely produce a donation.
        await primeDonor(donor, intent: "AskAgentIntent", query: "find my resume")

        let mock = MockLLMProvider(.events([
            .complete(finalContent: "done"),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            // intentName defaults to nil.
            session: SessionContext(originalQuery: "find my resume"),
            llmProvider: mock,
            toolExecutor: NoopExecutor(),
            intentDonor: donor
        )

        _ = await engine.submitQuery("find my resume")

        XCTAssertTrue(
            sink.donations.isEmpty,
            "Engine must NOT donate when session.intentName is nil (non-AppIntent caller)."
        )
    }

    // MARK: - Nil donor => engine still completes

    func test_engine_nilDonor_stillCompletes() async {
        // Back-compat: passing `intentDonor: nil` must not break the
        // engine's success path.
        let mock = MockLLMProvider(.events([
            .complete(finalContent: "ok"),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(
                originalQuery: "hi",
                intentName: "AskAgentIntent"
            ),
            llmProvider: mock,
            toolExecutor: NoopExecutor(),
            intentDonor: nil
        )

        let outcome = await engine.submitQuery("hi")
        if case .completed(let dialog, _) = outcome {
            XCTAssertEqual(dialog, "ok")
        } else {
            XCTFail("Expected .completed, got \(outcome)")
        }
    }

    // MARK: - Error path must not donate

    func test_engine_onError_doesNotCallDonor() async {
        let (donor, sink) = makeDonor()
        await primeDonor(donor, intent: "AskAgentIntent", query: "x")

        let mock = MockLLMProvider(.events([
            .error(message: "network down"),
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(
                originalQuery: "x",
                intentName: "AskAgentIntent"
            ),
            llmProvider: mock,
            toolExecutor: NoopExecutor(),
            intentDonor: donor
        )

        _ = await engine.submitQuery("x")

        XCTAssertTrue(
            sink.donations.isEmpty,
            "Engine must NOT donate when the LLM stream errored out."
        )
    }

    // MARK: - Cancellation path must not donate

    func test_engine_onCancel_doesNotCallDonor() async {
        let (donor, sink) = makeDonor()
        await primeDonor(donor, intent: "AskAgentIntent", query: "x")

        let mock = MockLLMProvider(.events([
            .text(delta: "starting..."),
            .cancelled,
        ]))
        let engine = SiriAgentEngine(
            hostContext: .extensionProcess,
            session: SessionContext(
                originalQuery: "x",
                intentName: "AskAgentIntent"
            ),
            llmProvider: mock,
            toolExecutor: NoopExecutor(),
            intentDonor: donor
        )

        _ = await engine.submitQuery("x")

        XCTAssertTrue(
            sink.donations.isEmpty,
            "Engine must NOT donate when the user cancelled."
        )
    }
}
