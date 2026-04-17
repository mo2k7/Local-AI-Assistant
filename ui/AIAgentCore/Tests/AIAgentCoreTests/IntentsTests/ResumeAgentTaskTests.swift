//
//  ResumeAgentTaskTests.swift
//  AIAgentCoreTests — Intents module (Wave 2 Agent G)
//
//  Behavioural coverage for ``ResumeAgentTask`` — capture / load /
//  resume round-trips with an injected ``ToolExecutorProtocol`` fake
//  and an injected ``ResumeProgressAdapter`` spy.  Validates the
//  spec §6.4 auto-resume contract without standing up a real
//  ``PermissionBroker`` or a real ``ProgressStore``.
//

import XCTest
@testable import AIAgentCore

// MARK: - Mock executor

/// ``ToolExecutorProtocol`` double that returns a canned result (or a
/// canned error) and records every call.
final class MockToolExecutor: ToolExecutorProtocol, @unchecked Sendable {
    struct Call: Equatable {
        let tool: String
        let sessionID: UUID
        let argsJSON: String
    }
    private let lock = NSLock()
    private var _calls: [Call] = []

    /// Canned result returned on success.
    var resultJSON: String = #"{"ok":true}"#
    /// If set, `execute` throws this instead of returning a result.
    var errorToThrow: Error?

    var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    func execute(
        tool: String,
        args: [String: Any],
        sessionID: UUID
    ) async throws -> String {
        // Preserve args as a sorted-JSON string so tests can assert
        // exact round-trips regardless of dictionary iteration order.
        let argsJSON: String
        if let data = try? JSONSerialization.data(
            withJSONObject: args,
            options: [.sortedKeys]
        ), let s = String(data: data, encoding: .utf8) {
            argsJSON = s
        } else {
            argsJSON = "{}"
        }
        record(.init(tool: tool, sessionID: sessionID, argsJSON: argsJSON))
        if let err = errorToThrow { throw err }
        return resultJSON
    }

    private func record(_ call: Call) {
        lock.lock(); defer { lock.unlock() }
        _calls.append(call)
    }
}

// MARK: - Spy progress adapter

final class SpyProgressAdapter: ResumeProgressAdapter, @unchecked Sendable {
    enum Transition: Equatable {
        case resuming(UUID)
        case executing(UUID)
    }
    private let lock = NSLock()
    private var _transitions: [Transition] = []

    var transitions: [Transition] {
        lock.lock(); defer { lock.unlock() }
        return _transitions
    }

    func markResuming(sessionID: UUID) async {
        record(.resuming(sessionID))
    }

    func markExecuting(sessionID: UUID) async {
        record(.executing(sessionID))
    }

    private func record(_ transition: Transition) {
        lock.lock(); defer { lock.unlock() }
        _transitions.append(transition)
    }
}

// MARK: - ResumeAgentTaskTests

final class ResumeAgentTaskTests: XCTestCase {

    // MARK: Fixtures

    var storage: InMemoryAppGroupStorage!
    var grantStore: GrantStore!
    var keychain: KeychainBackendMock!
    var userDefaults: UserDefaultsBackendMock!
    var executor: MockToolExecutor!
    var progress: SpyProgressAdapter!
    var task: ResumeAgentTask!

    /// A permission reason constructed with known-good field lengths
    /// — shared across capture and grant creation so `grantSatisfies`
    /// passes.
    var reason: PermissionReason!
    var sessionID: UUID!

    override func setUp() {
        super.setUp()
        storage = InMemoryAppGroupStorage()
        keychain = KeychainBackendMock()
        userDefaults = UserDefaultsBackendMock()
        grantStore = GrantStore(userDefaults: userDefaults, keychain: keychain)
        executor = MockToolExecutor()
        progress = SpyProgressAdapter()
        task = ResumeAgentTask(
            storage: storage,
            grantStore: grantStore,
            progressStore: progress,
            toolExecutor: executor,
            clock: { Date(timeIntervalSince1970: 1_734_000_000) }
        )

        sessionID = UUID()
        reason = try! PermissionReason(
            tool: "search_files",
            action: "Search",
            resource: .folder("/Users/test/Documents"),
            purpose: "Find the user's resume inside Documents for the voice query.",
            consequence: "Without this I can't locate the file.",
            scope: .session,
            tier: .t2,
            sessionID: sessionID
        )
    }

    override func tearDown() {
        task = nil
        progress = nil
        executor = nil
        grantStore = nil
        userDefaults = nil
        keychain = nil
        storage = nil
        reason = nil
        sessionID = nil
        super.tearDown()
    }

    // MARK: Helpers

    func makeCaptured(
        argsJSON: String = #"{"folder":"/Users/test/Documents","query":"resume"}"#
    ) -> CapturedToolContext {
        CapturedToolContext(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgsJSON: argsJSON,
            historyAtBlock: [
                .init(role: "user",
                      content: "Find my resume",
                      timestamp: Date(timeIntervalSince1970: 1_734_000_000))
            ],
            toolsCalledSoFar: [
                .init(toolName: "list_folder",
                      argsJSON: #"{"path":"/"}"#,
                      resultJSON: #"{"entries":["Documents"]}"#,
                      completedAt: Date(timeIntervalSince1970: 1_734_000_001))
            ],
            grantsHeldIDs: [UUID()],
            partialResponseText: "Looking…",
            capturedAt: Date(timeIntervalSince1970: 1_734_000_002),
            reasonRequestedID: reason.id
        )
    }

    /// Create a grant whose reason matches the captured context's
    /// requested reason — satisfying grantSatisfies.
    func makeSatisfyingGrant() -> Grant {
        // Session scope → stored in UserDefaults backend so tests can
        // retrieve it from the same store.
        return grantStore.createGrant(reason: reason, source: .inlinePicker)
    }

    // MARK: - capture

    func test_capture_writesContextToAppGroup() async throws {
        let ctx = try await task.capture(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgs: ["folder": "/Users/test/Documents", "query": "resume"],
            history: [],
            toolsCalledSoFar: [],
            grantsHeldIDs: [],
            partialResponseText: "",
            reasonRequestedID: reason.id
        )

        XCTAssertTrue(task.contextExists(id: ctx.id))
        XCTAssertEqual(ctx.sessionID, sessionID)
        XCTAssertEqual(ctx.blockedToolName, "search_files")
        XCTAssertEqual(ctx.reasonRequestedID, reason.id)
    }

    func test_capture_includesAllState() async throws {
        let history: [ChatMessageSerialized] = [
            .init(role: "user", content: "Hi", timestamp: Date()),
            .init(role: "assistant", content: "Hello.", timestamp: Date())
        ]
        let tools: [ToolCallRecordSerialized] = [
            .init(toolName: "planner", argsJSON: "{}",
                  resultJSON: #"{"plan":"x"}"#,
                  completedAt: Date())
        ]
        let grantsHeld = [UUID(), UUID(), UUID()]
        let ctx = try await task.capture(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgs: ["q": "resume", "limit": 10],
            history: history,
            toolsCalledSoFar: tools,
            grantsHeldIDs: grantsHeld,
            partialResponseText: "Partial answer…",
            reasonRequestedID: reason.id
        )

        XCTAssertEqual(ctx.historyAtBlock.count, 2)
        XCTAssertEqual(ctx.toolsCalledSoFar.count, 1)
        XCTAssertEqual(ctx.grantsHeldIDs, grantsHeld)
        XCTAssertEqual(ctx.partialResponseText, "Partial answer…")
        XCTAssertEqual(ctx.reasonRequestedID, reason.id)

        // Args round-trip via JSON serialization — sorted so key order
        // is stable regardless of hash-table iteration order.
        let decoded = try JSONSerialization.jsonObject(
            with: Data(ctx.blockedToolArgsJSON.utf8)
        ) as? [String: Any]
        XCTAssertEqual(decoded?["q"] as? String, "resume")
        XCTAssertEqual(decoded?["limit"] as? Int, 10)
    }

    // MARK: - loadCapturedContext

    func test_loadCapturedContext_returnsPreviouslyWritten() async throws {
        let written = try await task.capture(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgs: ["q": "resume"],
            history: [],
            toolsCalledSoFar: [],
            grantsHeldIDs: [],
            partialResponseText: "",
            reasonRequestedID: reason.id
        )

        let loaded = try await task.loadCapturedContext(sessionID: sessionID)
        XCTAssertEqual(loaded.id, written.id)
        XCTAssertEqual(loaded.sessionID, sessionID)
        XCTAssertEqual(loaded.blockedToolName, "search_files")
    }

    func test_loadCapturedContext_missing_throws() async {
        do {
            _ = try await task.loadCapturedContext(sessionID: UUID())
            XCTFail("expected throw for missing context")
        } catch let err as AgentError {
            if case .handoffFailed(let stage) = err {
                XCTAssertEqual(stage, .engineReconstruction)
            } else {
                XCTFail("expected .handoffFailed(.engineReconstruction), got \(err)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
    }

    func test_loadCapturedContext_byID_returnsNilWhenMissing() async {
        let ctx = await task.loadCapturedContext(id: UUID())
        XCTAssertNil(ctx)
    }

    // MARK: - resume: failure paths

    func test_resume_grantDoesNotSatisfyReason_failsClean() async throws {
        // Make a grant for a *different* reason — same tool + same
        // resource, but a fresh UUID identity.  The strict match rule
        // in ResumeAgentTask.grantSatisfies requires the grant's
        // reason.id to equal the captured reasonRequestedID, so this
        // must fail clean with permissionDenied.
        let unrelatedReason = try PermissionReason(
            tool: "search_files",
            action: "Search",
            resource: .folder("/Users/test/Other"),
            purpose: "Different purpose — long enough to pass validation.",
            consequence: "Different consequence text.",
            scope: .session,
            tier: .t2,
            sessionID: sessionID
        )
        let unrelatedGrant = grantStore.createGrant(
            reason: unrelatedReason,
            source: .userConfirmed
        )

        let ctx = makeCaptured()
        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: unrelatedGrant.id
        )

        if case .failed(let err) = outcome {
            if case .permissionDenied = err {} else {
                XCTFail("expected .permissionDenied, got \(err)")
            }
        } else {
            XCTFail("expected .failed outcome, got \(outcome)")
        }
        XCTAssertTrue(executor.calls.isEmpty,
                      "executor must not run when the grant doesn't satisfy the reason")
    }

    func test_resume_grantNotFound_failsClean() async throws {
        let ctx = makeCaptured()
        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: UUID()   // non-existent
        )

        if case .failed(let err) = outcome {
            if case .permissionDenied = err {} else {
                XCTFail("expected .permissionDenied, got \(err)")
            }
        } else {
            XCTFail("expected .failed outcome")
        }
    }

    func test_resume_blockedToolFails_returnsFailed() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        executor.errorToThrow = AgentError.toolInternalError(
            tool: "search_files",
            underlying: "disk offline"
        )

        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .failed(let err) = outcome {
            if case .toolInternalError(let tool, _) = err {
                XCTAssertEqual(tool, "search_files")
            } else {
                XCTFail("expected .toolInternalError, got \(err)")
            }
        } else {
            XCTFail("expected .failed outcome, got \(outcome)")
        }
    }

    func test_resume_stillBlocked_returnsStillBlocked() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        executor.errorToThrow = ResumeBlockedError(
            reason: "File requires additional read permission."
        )

        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .stillBlocked(let reason) = outcome {
            XCTAssertEqual(reason, "File requires additional read permission.")
        } else {
            XCTFail("expected .stillBlocked, got \(outcome)")
        }
    }

    // MARK: - resume: success path

    func test_resume_blockedToolSucceeds_returnsResumed() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        executor.resultJSON = #"{"hits":3}"#

        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .resumed(let sid, let result) = outcome {
            XCTAssertEqual(sid, sessionID)
            XCTAssertEqual(result, #"{"hits":3}"#)
        } else {
            XCTFail("expected .resumed outcome, got \(outcome)")
        }

        XCTAssertEqual(executor.calls.count, 1)
        XCTAssertEqual(executor.calls.first?.tool, "search_files")
        XCTAssertEqual(executor.calls.first?.sessionID, sessionID)
    }

    func test_resume_marksSessionResumingThenExecuting() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        _ = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        XCTAssertEqual(progress.transitions, [
            .resuming(sessionID),
            .executing(sessionID)
        ])
    }

    func test_resume_onFailure_doesNotTransitionToExecuting() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        executor.errorToThrow = AgentError.toolInternalError(
            tool: "search_files",
            underlying: "boom"
        )

        _ = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        // .resuming fires unconditionally; .executing only on success.
        XCTAssertEqual(progress.transitions, [.resuming(sessionID)])
    }

    // MARK: - Args round-trip

    func test_resume_blockedArgs_preserved_exactly() async throws {
        let grant = makeSatisfyingGrant()
        let complexArgsJSON = #"{"flags":{"recursive":true,"maxDepth":3},"folder":"/Users/test/Documents","query":"résumé"}"#
        let ctx = makeCaptured(argsJSON: complexArgsJSON)

        _ = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        XCTAssertEqual(executor.calls.count, 1)
        let receivedJSON = executor.calls.first?.argsJSON ?? ""

        // The mock re-sorts keys on record so both strings are
        // comparable regardless of hashing iteration order.
        let expected = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(
                with: Data(complexArgsJSON.utf8)
            ),
            options: [.sortedKeys]
        )
        let expectedStr = String(data: expected, encoding: .utf8)
        XCTAssertEqual(receivedJSON, expectedStr)
    }

    func test_resume_emptyArgs_roundTripCleanly() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured(argsJSON: "{}")

        let outcome = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .resumed = outcome {} else {
            XCTFail("expected .resumed, got \(outcome)")
        }
        XCTAssertEqual(executor.calls.first?.argsJSON, "{}")
    }

    // MARK: - Context lifecycle after success

    func test_resume_successful_clearsContext() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = try await task.capture(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgs: ["q": "resume"],
            history: [],
            toolsCalledSoFar: [],
            grantsHeldIDs: [],
            partialResponseText: "",
            reasonRequestedID: reason.id
        )
        XCTAssertTrue(task.contextExists(id: ctx.id))

        _ = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        XCTAssertFalse(task.contextExists(id: ctx.id),
                       "Successful resume must clear the captured context")
    }

    func test_resume_failure_retainsContext() async throws {
        let grant = makeSatisfyingGrant()
        let ctx = try await task.capture(
            sessionID: sessionID,
            blockedToolName: "search_files",
            blockedToolArgs: ["q": "resume"],
            history: [],
            toolsCalledSoFar: [],
            grantsHeldIDs: [],
            partialResponseText: "",
            reasonRequestedID: reason.id
        )

        executor.errorToThrow = AgentError.toolInternalError(
            tool: "search_files",
            underlying: "network lost"
        )

        _ = try await task.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        XCTAssertTrue(task.contextExists(id: ctx.id),
                      "Failed resume must retain the context so the engine can retry")
    }

    // MARK: - No executor wired

    func test_resume_withoutExecutor_returnsFailed() async throws {
        let taskWithoutExec = ResumeAgentTask(
            storage: storage,
            grantStore: grantStore,
            progressStore: progress,
            toolExecutor: nil,
            clock: { Date(timeIntervalSince1970: 1_734_000_000) }
        )
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        let outcome = try await taskWithoutExec.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .failed(let err) = outcome {
            if case .toolInternalError = err {} else {
                XCTFail("expected .toolInternalError, got \(err)")
            }
        } else {
            XCTFail("expected .failed outcome")
        }
    }

    // MARK: - Progress adapter optional

    func test_resume_withoutProgressAdapter_stillSucceeds() async throws {
        let taskSolo = ResumeAgentTask(
            storage: storage,
            grantStore: grantStore,
            progressStore: nil,
            toolExecutor: executor,
            clock: { Date(timeIntervalSince1970: 1_734_000_000) }
        )
        let grant = makeSatisfyingGrant()
        let ctx = makeCaptured()

        let outcome = try await taskSolo.resume(
            capturedContext: ctx,
            newGrantID: grant.id
        )

        if case .resumed = outcome {} else {
            XCTFail("expected .resumed, got \(outcome)")
        }
    }
}
