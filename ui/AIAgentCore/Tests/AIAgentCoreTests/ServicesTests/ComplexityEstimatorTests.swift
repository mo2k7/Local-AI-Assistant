import XCTest
@testable import AIAgentCore

final class ComplexityEstimatorTests: XCTestCase {

    // MARK: - estimate

    func test_estimate_emptyQuery_likelyShort() {
        XCTAssertEqual(ComplexityEstimator.estimate(query: "", historyLength: 0), .likelyShort)
    }

    func test_estimate_simpleQuery_likelyShort() {
        XCTAssertEqual(
            ComplexityEstimator.estimate(query: "find my resume", historyLength: 0),
            .likelyShort
        )
    }

    func test_estimate_compoundQuery_likelyLong() {
        // "and" triggers compound (+1). No complex verbs. So compound alone
        // scores 1 — below threshold 2. Add history > 3 to push it over.
        let verdict = ComplexityEstimator.estimate(
            query: "find my resume and my tax receipts",
            historyLength: 5
        )
        XCTAssertEqual(verdict, .likelyLong)
    }

    func test_estimate_destructiveVerb_likelyLong() {
        // "delete" is complex (+2) — alone clears threshold.
        XCTAssertEqual(
            ComplexityEstimator.estimate(query: "delete my duplicate photos", historyLength: 0),
            .likelyLong
        )
    }

    func test_estimate_organizeVerb_likelyLong() {
        XCTAssertEqual(
            ComplexityEstimator.estimate(query: "organize my downloads", historyLength: 0),
            .likelyLong
        )
    }

    func test_estimate_compoundPlusComplex_likelyLong() {
        XCTAssertEqual(
            ComplexityEstimator.estimate(
                query: "organize my downloads and move old files",
                historyLength: 0
            ),
            .likelyLong
        )
    }

    func test_estimate_longHistoryAlone_likelyShort() {
        // History > 3 contributes 1 but no other signals — still short.
        XCTAssertEqual(
            ComplexityEstimator.estimate(query: "yes", historyLength: 10),
            .likelyShort
        )
    }

    func test_estimate_veryLongQuery_contributes() {
        // >200-char query (+1 length) plus compound "and" (+1) = score 2 → long.
        let long = String(repeating: "a", count: 200) + " and please do it all"
        let verdict = ComplexityEstimator.estimate(query: long, historyLength: 0)
        XCTAssertEqual(verdict, .likelyLong)
    }

    func test_estimate_atExactThreshold_likelyLong() {
        // Score >= 2 is long; score == 2 is boundary.
        let verdict = ComplexityEstimator.estimate(
            query: "find files and also list them",  // compound(+1) + >200 requires length
            historyLength: 5  // history+1 → total 2
        )
        XCTAssertEqual(verdict, .likelyLong)
    }

    // MARK: - systemPromptNudge

    func test_systemPromptNudge_likelyShort_isNil() {
        XCTAssertNil(ComplexityEstimator.systemPromptNudge(for: .likelyShort))
    }

    func test_systemPromptNudge_likelyLong_containsKeyPhrase() {
        let nudge = ComplexityEstimator.systemPromptNudge(for: .likelyLong)
        XCTAssertNotNil(nudge)
        XCTAssertTrue(nudge!.contains("8 seconds"))
        XCTAssertTrue(nudge!.contains("Dynamic Island"))
    }
}
