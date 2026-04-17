// FallbackDialogTests.swift
// Part of AIAgentCoreTests — verifies §4.9 timeout composition and §10.4
// last-resort copy. Exact-string assertions; update the spec before the code.

import XCTest
@testable import AIAgentCore

final class FallbackDialogTests: XCTestCase {

    // MARK: compose (§4.9)

    func test_compose_timeoutWithEscalationSucceeded_exactString() {
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithEscalationSucceeded),
            "I'm on it — watch the Dynamic Island. I'll let you know when it's done."
        )
    }

    func test_compose_timeoutWithEscalationFailed_exactString() {
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithEscalationFailed),
            "Still working on this. I'll notify you when I'm done."
        )
    }

    func test_compose_timeoutWithPartialResponse_shortText_notTruncated() {
        let partial = "I found resume.pdf in Documents."
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithPartialResponse(partial)),
            "I found resume.pdf in Documents. — I'll keep going when you ask again."
        )
    }

    func test_compose_timeoutWithPartialResponse_truncatesAt300() {
        // 350 characters of "a": expect exactly 300 + "…" before the suffix.
        let partial = String(repeating: "a", count: 350)
        let dialog = FallbackDialog.compose(style: .timeoutWithPartialResponse(partial))
        let expectedPrefix = String(repeating: "a", count: 300) + "…"
        XCTAssertEqual(dialog, "\(expectedPrefix) — I'll keep going when you ask again.")
    }

    func test_compose_timeoutWithPartialResponse_exactly300_notTruncated() {
        let partial = String(repeating: "x", count: 300)
        let dialog = FallbackDialog.compose(style: .timeoutWithPartialResponse(partial))
        XCTAssertEqual(dialog, "\(partial) — I'll keep going when you ask again.")
        XCTAssertFalse(dialog.contains("…"), "300-char input should not trigger ellipsis")
    }

    func test_compose_timeoutWithToolArtifact_interpolatesSummary() {
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithToolArtifact(summary: "resume.pdf in Documents")),
            "I found resume.pdf in Documents. Ask me again and I'll keep working on it."
        )
    }

    func test_compose_timeoutWithOnlyAction_interpolatesAction() {
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithOnlyAction(actionPhrase: "searching your files")),
            "I was searching your files. Ask me again in a moment to continue."
        )
    }

    func test_compose_timeoutWithNothing_exactString() {
        XCTAssertEqual(
            FallbackDialog.compose(style: .timeoutWithNothing),
            "Still thinking on that — ask me again and I'll pick up."
        )
    }

    // MARK: lastResortGeneric (§10.4)

    func test_lastResortGeneric_exactString() {
        XCTAssertEqual(
            FallbackDialog.lastResortGeneric,
            "Something went wrong. Open AI Agent to continue."
        )
    }

    // MARK: truncate helper

    func test_truncate_underLimit_returnsAsIs() {
        XCTAssertEqual(FallbackDialog.truncate("hello", to: 10), "hello")
    }

    func test_truncate_exactlyAtLimit_returnsAsIs() {
        XCTAssertEqual(FallbackDialog.truncate("hello", to: 5), "hello")
    }

    func test_truncate_overLimit_appendsEllipsis() {
        XCTAssertEqual(FallbackDialog.truncate("hello world", to: 5), "hello…")
    }

    func test_truncate_zeroLimit_returnsEmpty() {
        XCTAssertEqual(FallbackDialog.truncate("anything", to: 0), "")
    }

    func test_partialResponseCap_is300() {
        XCTAssertEqual(FallbackDialog.partialResponseCap, 300)
    }

    // MARK: Style equality (Sendable + Equatable guard)

    func test_style_equality() {
        XCTAssertEqual(
            FallbackDialog.Style.timeoutWithPartialResponse("abc"),
            FallbackDialog.Style.timeoutWithPartialResponse("abc")
        )
        XCTAssertNotEqual(
            FallbackDialog.Style.timeoutWithToolArtifact(summary: "a"),
            FallbackDialog.Style.timeoutWithToolArtifact(summary: "b")
        )
    }
}
