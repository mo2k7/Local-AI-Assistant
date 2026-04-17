//
//  ErrorComposerTests.swift
//  AIAgentCoreTests — Errors module tests
//
//  Exhaustive per-variant dialog copy + partial-state augmentation
//  coverage.  The copy strings are part of the public contract so
//  every expected string is matched verbatim.
//

import XCTest
@testable import AIAgentCore

final class ErrorComposerTests: XCTestCase {

    // MARK: - Per-variant dialog (§10.1 exact strings)

    func test_networkUnreachable_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .networkUnreachable),
            "I can't reach the network right now. Want to try again?"
        )
    }

    func test_apiQuotaExceeded_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .apiQuotaExceeded),
            "The AI service hit its limit. Check your API settings."
        )
    }

    func test_apiKeyMissing_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .apiKeyMissing),
            "Open AI Agent and add your Gemini API key."
        )
    }

    func test_apiAuthFailed_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .apiAuthFailed),
            "AI service rejected the key. Check the app's settings."
        )
    }

    func test_llmRefused_doesNotIncludeReason() {
        let dialog = ErrorComposer.dialog(for: .llmRefused(reason: "violated content policy: PII"))
        XCTAssertEqual(dialog, "I can't help with that request.")
        XCTAssertFalse(dialog.contains("PII"), "reason must never leak into the dialog")
        XCTAssertFalse(dialog.contains("policy"))
    }

    func test_toolInternalError_usesToolVerb() {
        let dialog = ErrorComposer.dialog(
            for: .toolInternalError(tool: "search_files", underlying: "EIO")
        )
        XCTAssertEqual(
            dialog,
            "Something went wrong while searching your files. The app has the details."
        )
    }

    func test_toolInternalError_unknownTool_fallsBackToHumanised() {
        let dialog = ErrorComposer.dialog(
            for: .toolInternalError(tool: "frobnicate_widget", underlying: "x")
        )
        XCTAssertTrue(dialog.contains("frobnicate widget"), "unknown tools should humanise the identifier")
    }

    func test_toolTimeout_usesToolVerb() {
        let dialog = ErrorComposer.dialog(for: .toolTimeout(tool: "browse_web"))
        XCTAssertEqual(
            dialog,
            "That searching the web took too long. Want me to try a quicker version?"
        )
    }

    func test_permissionDenied_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .permissionDenied(tool: "read_file", resource: "folder:/tmp")),
            "Okay, skipping that. I'll try without."
        )
    }

    func test_permissionBypassAttempt_emptyDialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(
                for: .permissionBypassAttempt(tool: "read_file", callSite: "Executor.swift:42")
            ),
            "",
            "bypass attempts must never surface to the user"
        )
    }

    func test_siriCeilingReached_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .siriCeilingReached(partialState: .empty)),
            "I'm on it — watch the Dynamic Island. I'll let you know when done."
        )
    }

    func test_handoffFailed_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .handoffFailed(at: .mainAppWake)),
            "I got interrupted — ask me again and I'll pick up."
        )
    }

    func test_userCancelled_dialog() {
        XCTAssertEqual(
            ErrorComposer.dialog(for: .userCancelled(via: .inAppCancel)),
            "Stopped."
        )
    }

    // MARK: - Partial-state augmentation (§10.2 rule 2)

    func test_networkUnreachable_withPartial_prependsContent() {
        let partial = PartialState(responseText: "I found resume.pdf")
        let dialog = ErrorComposer.dialog(for: .networkUnreachable, partial: partial)
        XCTAssertTrue(dialog.hasPrefix("I found resume.pdf but "))
        XCTAssertTrue(dialog.contains("network"))
    }

    func test_toolInternalError_withPartial_prependsContent() {
        let partial = PartialState(lastCompletedAction: "Found 3 candidate files")
        let dialog = ErrorComposer.dialog(
            for: .toolInternalError(tool: "read_file", underlying: "ENOENT"),
            partial: partial
        )
        XCTAssertTrue(dialog.hasPrefix("Found 3 candidate files but "))
        XCTAssertTrue(dialog.contains("reading the file"))
    }

    func test_toolTimeout_withPartial_prependsContent() {
        let partial = PartialState(responseText: "I looked through your Documents folder")
        let dialog = ErrorComposer.dialog(for: .toolTimeout(tool: "search_files"), partial: partial)
        XCTAssertTrue(dialog.hasPrefix("I looked through your Documents folder but "))
        XCTAssertTrue(dialog.contains("searching your files"))
    }

    func test_handoffFailed_withPartial_prependsContent() {
        let partial = PartialState(responseText: "I started drafting a note")
        let dialog = ErrorComposer.dialog(for: .handoffFailed(at: .writingMarker), partial: partial)
        XCTAssertTrue(dialog.hasPrefix("I started drafting a note but "))
    }

    // MARK: - Non-transient errors do NOT augment

    func test_apiKeyMissing_withPartial_doesNotAugment() {
        let partial = PartialState(responseText: "I found something")
        let dialog = ErrorComposer.dialog(for: .apiKeyMissing, partial: partial)
        XCTAssertEqual(dialog, "Open AI Agent and add your Gemini API key.")
        XCTAssertFalse(dialog.hasPrefix("I found"))
    }

    func test_llmRefused_withPartial_doesNotAugment() {
        let partial = PartialState(responseText: "Drafted a response")
        let dialog = ErrorComposer.dialog(for: .llmRefused(reason: "safety"), partial: partial)
        XCTAssertEqual(dialog, "I can't help with that request.")
    }

    func test_userCancelled_withPartial_doesNotAugment() {
        let partial = PartialState(responseText: "some work")
        let dialog = ErrorComposer.dialog(
            for: .userCancelled(via: .siriStopCommand), partial: partial
        )
        XCTAssertEqual(dialog, "Stopped.")
    }

    func test_permissionDenied_withPartial_doesNotAugment() {
        let partial = PartialState(responseText: "Located the file")
        let dialog = ErrorComposer.dialog(
            for: .permissionDenied(tool: "read_file", resource: "folder:/private"),
            partial: partial
        )
        XCTAssertEqual(dialog, "Okay, skipping that. I'll try without.")
    }

    // MARK: - Empty / lacking-content partials

    func test_emptyPartial_doesNotAugment() {
        let dialog = ErrorComposer.dialog(for: .networkUnreachable, partial: .empty)
        XCTAssertEqual(dialog, "I can't reach the network right now. Want to try again?")
    }

    func test_partial_withOnlyActiveTool_doesNotAugment() {
        // activeToolName / activeToolSummary alone are NOT useful per
        // hasUsefulContent — only completed work matters.
        let partial = PartialState(
            responseText: "",
            activeToolName: "search_files",
            activeToolSummary: "searching…"
        )
        let dialog = ErrorComposer.dialog(for: .networkUnreachable, partial: partial)
        XCTAssertEqual(dialog, "I can't reach the network right now. Want to try again?")
    }

    // MARK: - hasUsefulContent

    func test_partial_hasUsefulContent_worksWithEitherField() {
        XCTAssertFalse(PartialState().hasUsefulContent)
        XCTAssertTrue(PartialState(responseText: "hi").hasUsefulContent)
        XCTAssertTrue(PartialState(lastCompletedAction: "did a thing").hasUsefulContent)
        XCTAssertTrue(PartialState(
            responseText: "",
            activeToolName: "t",
            lastCompletedAction: "did it"
        ).hasUsefulContent)
        XCTAssertFalse(PartialState(
            responseText: "",
            activeToolName: "t",
            activeToolSummary: "running",
            toolResultsCollected: 2,
            lastCompletedAction: nil
        ).hasUsefulContent, "active-tool metadata alone is not useful")
    }

    // MARK: - isTransient classification

    func test_isTransient_exactSet() {
        XCTAssertTrue(ErrorComposer.isTransient(.networkUnreachable))
        XCTAssertTrue(ErrorComposer.isTransient(.toolInternalError(tool: "t", underlying: "u")))
        XCTAssertTrue(ErrorComposer.isTransient(.toolTimeout(tool: "t")))
        XCTAssertTrue(ErrorComposer.isTransient(.handoffFailed(at: .mainAppWake)))

        XCTAssertFalse(ErrorComposer.isTransient(.apiQuotaExceeded))
        XCTAssertFalse(ErrorComposer.isTransient(.apiKeyMissing))
        XCTAssertFalse(ErrorComposer.isTransient(.apiAuthFailed))
        XCTAssertFalse(ErrorComposer.isTransient(.llmRefused(reason: "x")))
        XCTAssertFalse(ErrorComposer.isTransient(.permissionDenied(tool: "t", resource: "r")))
        XCTAssertFalse(ErrorComposer.isTransient(.permissionBypassAttempt(tool: "t", callSite: "f:1")))
        XCTAssertFalse(ErrorComposer.isTransient(.siriCeilingReached(partialState: .empty)))
        XCTAssertFalse(ErrorComposer.isTransient(.userCancelled(via: .siriStopCommand)))
    }

    // MARK: - Tool action-verb table

    func test_toolActionVerb_knownTools() {
        XCTAssertEqual(ErrorComposer.toolActionVerb(tool: "search_files"), "searching your files")
        XCTAssertEqual(ErrorComposer.toolActionVerb(tool: "browse_web"), "searching the web")
        XCTAssertEqual(ErrorComposer.toolActionVerb(tool: "create_note"), "creating the note")
    }

    func test_toolActionVerb_unknownTool_humanises() {
        XCTAssertEqual(ErrorComposer.toolActionVerb(tool: "run_custom_thing"), "running run custom thing")
    }
}
