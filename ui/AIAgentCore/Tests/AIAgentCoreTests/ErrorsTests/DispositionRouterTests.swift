//
//  DispositionRouterTests.swift
//  AIAgentCoreTests — Errors module tests
//
//  Exhaustive table-driven verification that every one of the 12
//  canonical AgentError variants routes to the correct
//  SessionDisposition (§10.3).
//

import XCTest
@testable import AIAgentCore

final class DispositionRouterTests: XCTestCase {

    // MARK: - Table-driven exhaustive mapping

    func test_route_allVariants_mapToSpec() {
        let cases: [(AgentError, SessionDisposition)] = [
            (.networkUnreachable, .suspend(reason: .networkUnreachable)),
            (.toolInternalError(tool: "t", underlying: "u"), .suspend(reason: .timeout)),
            (.toolTimeout(tool: "t"), .suspend(reason: .timeout)),
            (.handoffFailed(at: .mainAppWake), .suspend(reason: .handoffFailed)),

            (.permissionDenied(tool: "t", resource: "r"), .continueExecuting),

            (.apiKeyMissing, .archive(reason: .needsUserConfiguration)),
            (.apiAuthFailed, .archive(reason: .needsUserConfiguration)),
            (.apiQuotaExceeded, .archive(reason: .needsUserConfiguration)),

            (.llmRefused(reason: "x"), .archive(reason: .llmRefused)),
            (.userCancelled(via: .siriStopCommand), .archive(reason: .cancelled)),

            (.siriCeilingReached(partialState: .empty), .remainExecuting),

            (.permissionBypassAttempt(tool: "t", callSite: "f:1"),
             .abort(reason: .policyViolation)),
        ]

        for (error, expected) in cases {
            let actual = DispositionRouter.route(error)
            XCTAssertEqual(actual, expected, "wrong disposition for \(error.code)")
        }
        XCTAssertEqual(cases.count, 12, "table must cover all 12 canonical variants")
    }

    // MARK: - Individual spec cross-checks

    func test_networkUnreachable_suspends() {
        XCTAssertEqual(
            DispositionRouter.route(.networkUnreachable),
            .suspend(reason: .networkUnreachable)
        )
    }

    func test_permissionDenied_continues() {
        XCTAssertEqual(
            DispositionRouter.route(.permissionDenied(tool: "t", resource: "r")),
            .continueExecuting
        )
    }

    func test_apiErrors_archive_forUserConfiguration() {
        for err in [
            AgentError.apiKeyMissing,
            AgentError.apiAuthFailed,
            AgentError.apiQuotaExceeded,
        ] {
            XCTAssertEqual(
                DispositionRouter.route(err),
                .archive(reason: .needsUserConfiguration)
            )
        }
    }

    func test_llmRefused_archive_withReason() {
        XCTAssertEqual(
            DispositionRouter.route(.llmRefused(reason: "unsafe")),
            .archive(reason: .llmRefused)
        )
    }

    func test_userCancelled_archive() {
        XCTAssertEqual(
            DispositionRouter.route(.userCancelled(via: .liveActivityButton)),
            .archive(reason: .cancelled)
        )
    }

    func test_siriCeilingReached_remainExecuting() {
        XCTAssertEqual(
            DispositionRouter.route(.siriCeilingReached(partialState: .empty)),
            .remainExecuting
        )
    }

    func test_permissionBypass_aborts() {
        XCTAssertEqual(
            DispositionRouter.route(
                .permissionBypassAttempt(tool: "read_file", callSite: "X.swift:10")
            ),
            .abort(reason: .policyViolation)
        )
    }

    // MARK: - SuspendReason.from(_:) bridge

    func test_suspendReason_from_transientErrors() {
        XCTAssertEqual(SuspendReason.from(.networkUnreachable), .networkUnreachable)
        XCTAssertEqual(SuspendReason.from(.toolInternalError(tool: "t", underlying: "u")), .timeout)
        XCTAssertEqual(SuspendReason.from(.toolTimeout(tool: "t")), .timeout)
        XCTAssertEqual(SuspendReason.from(.handoffFailed(at: .writingMarker)), .handoffFailed)
    }
}
