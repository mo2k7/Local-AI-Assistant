import XCTest
@testable import AIAgentCore

final class BudgetLadderTests: XCTestCase {

    // MARK: - Milestones

    func test_milestoneValues_matchSpec() {
        XCTAssertEqual(BudgetLadder.livenessProbeAt, 3.0)
        XCTAssertEqual(BudgetLadder.heartbeatAt, 5.0)
        XCTAssertEqual(BudgetLadder.escalationAt, 8.0)
        XCTAssertEqual(BudgetLadder.hardCutAt, 10.0)
        XCTAssertEqual(BudgetLadder.siriCeilingAt, 12.0)
    }

    // MARK: - shouldEscalate

    func test_shouldEscalate_trueAt8s_notComplete() {
        XCTAssertTrue(BudgetLadder.shouldEscalate(elapsed: 8.0, isComplete: false))
    }

    func test_shouldEscalate_trueAfter8s_notComplete() {
        XCTAssertTrue(BudgetLadder.shouldEscalate(elapsed: 9.5, isComplete: false))
    }

    func test_shouldEscalate_falseAt799s() {
        XCTAssertFalse(BudgetLadder.shouldEscalate(elapsed: 7.99, isComplete: false))
    }

    func test_shouldEscalate_falseIfComplete() {
        XCTAssertFalse(BudgetLadder.shouldEscalate(elapsed: 10.0, isComplete: true))
    }

    // MARK: - shouldHardCut

    func test_shouldHardCut_trueAt10s() {
        XCTAssertTrue(BudgetLadder.shouldHardCut(elapsed: 10.0))
    }

    func test_shouldHardCut_falseAt999s() {
        XCTAssertFalse(BudgetLadder.shouldHardCut(elapsed: 9.99))
    }

    func test_shouldHardCut_trueAfter10s() {
        XCTAssertTrue(BudgetLadder.shouldHardCut(elapsed: 15.0))
    }

    // MARK: - shouldPreferEarlyExit

    func test_shouldPreferEarlyExit_falseBeforeHeartbeat() {
        XCTAssertFalse(BudgetLadder.shouldPreferEarlyExit(elapsed: 2.0, lastProgressAt: 1.0))
    }

    func test_shouldPreferEarlyExit_falseAfterHeartbeatWithRecentProgress() {
        // At T=6s, last progress at T=5s → 1s stale → NOT stale enough
        XCTAssertFalse(BudgetLadder.shouldPreferEarlyExit(elapsed: 6.0, lastProgressAt: 5.0))
    }

    func test_shouldPreferEarlyExit_trueAfterHeartbeatWithStaleProgress() {
        // At T=7s, last progress at T=4s → 3s stale → stale enough
        XCTAssertTrue(BudgetLadder.shouldPreferEarlyExit(elapsed: 7.0, lastProgressAt: 4.0))
    }

    func test_shouldPreferEarlyExit_trueAfterHeartbeatNoProgressAtAll() {
        XCTAssertTrue(BudgetLadder.shouldPreferEarlyExit(elapsed: 6.0, lastProgressAt: nil))
    }

    func test_shouldPreferEarlyExit_boundaryAt2sStale() {
        XCTAssertTrue(BudgetLadder.shouldPreferEarlyExit(elapsed: 7.0, lastProgressAt: 5.0))
    }
}
