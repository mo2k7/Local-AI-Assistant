import XCTest
@testable import AIAgentCore

@available(iOS 17.0, macOS 14.0, *)
final class CancelAgentTaskIntentTests: XCTestCase {

    // MARK: - Intent parameter handling

    func test_init_default_emptySessionID() {
        let intent = CancelAgentTaskIntent()
        XCTAssertEqual(intent.sessionID, "")
    }

    func test_init_withSessionIDString() {
        let uuid = UUID()
        let intent = CancelAgentTaskIntent(sessionID: uuid.uuidString)
        XCTAssertEqual(intent.sessionID, uuid.uuidString)
    }

    // MARK: - CancelSignalStore — round trip

    func test_cancelSignal_writeAndPoll_roundTrip() async {
        let storage = InMemoryAppGroupStorage()
        let store = CancelSignalStore(storage: storage)
        let sessionID = UUID()

        let polledBefore = await store.pollCancelSignal(for: sessionID)
        XCTAssertNil(polledBefore)

        await store.writeCancelSignal(sessionID: sessionID, source: .liveActivityButton)
        let polledAfter = await store.pollCancelSignal(for: sessionID)
        XCTAssertNotNil(polledAfter)
        XCTAssertEqual(polledAfter?.sessionID, sessionID)
        XCTAssertEqual(polledAfter?.source, .liveActivityButton)
    }

    func test_cancelSignal_clear_removesFromStore() async {
        let storage = InMemoryAppGroupStorage()
        let store = CancelSignalStore(storage: storage)
        let sessionID = UUID()

        await store.writeCancelSignal(sessionID: sessionID, source: .inAppButton)
        let s = await store.pollCancelSignal(for: sessionID); XCTAssertNotNil(s)

        await store.clearCancelSignal(for: sessionID)
        let cleared = await store.pollCancelSignal(for: sessionID); XCTAssertNil(cleared)
    }

    func test_cancelSignal_multipleSessions_independent() async {
        let storage = InMemoryAppGroupStorage()
        let store = CancelSignalStore(storage: storage)
        let a = UUID()
        let b = UUID()

        await store.writeCancelSignal(sessionID: a, source: .liveActivityButton)
        let sa = await store.pollCancelSignal(for: a); XCTAssertNotNil(sa)
        let sb = await store.pollCancelSignal(for: b); XCTAssertNil(sb)

        await store.clearCancelSignal(for: a)
        let saCleared = await store.pollCancelSignal(for: a); XCTAssertNil(saCleared)
    }

    func test_cancelSignal_overwrite_idempotent() async {
        let storage = InMemoryAppGroupStorage()
        let store = CancelSignalStore(storage: storage)
        let sessionID = UUID()

        await store.writeCancelSignal(sessionID: sessionID, source: .siriStopCommand)
        let first = await store.pollCancelSignal(for: sessionID)
        XCTAssertEqual(first?.source, .siriStopCommand)

        await store.writeCancelSignal(sessionID: sessionID, source: .watchButton)
        let second = await store.pollCancelSignal(for: sessionID)
        XCTAssertEqual(second?.source, .watchButton)
    }

    // MARK: - Source enum

    func test_source_allCases_exactlyFour() {
        XCTAssertEqual(CancelSignalStore.Source.allCases.count, 4)
    }

    func test_source_rawValues_stable() {
        XCTAssertEqual(CancelSignalStore.Source.liveActivityButton.rawValue, "liveActivityButton")
        XCTAssertEqual(CancelSignalStore.Source.inAppButton.rawValue, "inAppButton")
        XCTAssertEqual(CancelSignalStore.Source.siriStopCommand.rawValue, "siriStopCommand")
        XCTAssertEqual(CancelSignalStore.Source.watchButton.rawValue, "watchButton")
    }
}
