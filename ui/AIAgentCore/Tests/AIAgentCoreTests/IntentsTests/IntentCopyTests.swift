// IntentCopyTests.swift
// Part of AIAgentCoreTests — verifies the §2.5, §7.7 and §10.2 copy tables
// in `IntentCopy`. Every string here is asserted verbatim against the design
// spec; if you need to change copy, update the spec first.

import XCTest
@testable import AIAgentCore

final class IntentCopyTests: XCTestCase {

    // MARK: header (§2.5)

    /// Every `EventHeaderKind` must either produce a non-empty header *or*
    /// be on the documented empty-string allowlist (`textDelta`,
    /// `toolProgress`, `complete`).
    func test_header_forEveryEventKind_returnsNonEmptyOrDocumentedEmpty() {
        let documentedEmpty: Set<EventHeaderKind> = [.textDelta, .toolProgress, .complete]
        for kind in EventHeaderKind.allCases {
            let text = IntentCopy.header(toolName: nil, eventKind: kind)
            if documentedEmpty.contains(kind) {
                XCTAssertEqual(text, "", "\(kind) should return empty header")
            } else {
                XCTAssertFalse(text.isEmpty, "\(kind) should return a non-empty header")
            }
        }
    }

    func test_header_routed_exactString() {
        XCTAssertEqual(IntentCopy.header(eventKind: .routed), "Understanding your request…")
    }

    func test_header_thinking_exactString() {
        XCTAssertEqual(IntentCopy.header(eventKind: .thinking), "Thinking…")
    }

    func test_header_search_files_toolStart() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "search_files", eventKind: .toolStart),
            "Searching your files…"
        )
    }

    func test_header_read_document_toolStart() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "read_document", eventKind: .toolStart),
            "Reading your document…"
        )
    }

    func test_header_browse_web_toolStart() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "browse_web", eventKind: .toolStart),
            "Looking up the web…"
        )
    }

    func test_header_manage_notes_create_vs_update_vs_delete() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "manage_notes", eventKind: .toolStart, subAction: "create"),
            "Writing a note…"
        )
        XCTAssertEqual(
            IntentCopy.header(toolName: "manage_notes", eventKind: .toolStart, subAction: "update"),
            "Updating your note…"
        )
        XCTAssertEqual(
            IntentCopy.header(toolName: "manage_notes", eventKind: .toolStart, subAction: "delete"),
            "Removing your note…"
        )
    }

    func test_header_manage_notes_unknownSubAction_fallsBackToGeneric() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "manage_notes", eventKind: .toolStart, subAction: "archive"),
            "Working with your notes…"
        )
        XCTAssertEqual(
            IntentCopy.header(toolName: "manage_notes", eventKind: .toolStart, subAction: nil),
            "Working with your notes…"
        )
    }

    func test_header_apply_ops_and_other_known_tools() {
        XCTAssertEqual(IntentCopy.header(toolName: "apply_ops",   eventKind: .toolStart), "Applying changes…")
        XCTAssertEqual(IntentCopy.header(toolName: "gen_image",   eventKind: .toolStart), "Generating an image…")
        XCTAssertEqual(IntentCopy.header(toolName: "create_dir",  eventKind: .toolStart), "Creating a folder…")
        XCTAssertEqual(IntentCopy.header(toolName: "open_item",   eventKind: .toolStart), "Opening…")
        XCTAssertEqual(IntentCopy.header(toolName: "read_screen", eventKind: .toolStart), "Reading the screen…")
        XCTAssertEqual(IntentCopy.header(toolName: "metadata",    eventKind: .toolStart), "Checking file details…")
        XCTAssertEqual(IntentCopy.header(toolName: "plan_ops",    eventKind: .toolStart), "Planning…")
        XCTAssertEqual(IntentCopy.header(toolName: "planner",     eventKind: .toolStart), "Planning…")
    }

    func test_header_unknownTool_fallsBackToWorking() {
        XCTAssertEqual(
            IntentCopy.header(toolName: "totally_new_tool", eventKind: .toolStart),
            "Working…"
        )
        XCTAssertEqual(
            IntentCopy.header(toolName: nil, eventKind: .toolStart),
            "Working…"
        )
    }

    func test_header_toolEnd_isDone() {
        XCTAssertEqual(IntentCopy.header(toolName: "anything", eventKind: .toolEnd), "Done.")
    }

    func test_header_permissionNeeded_error_cancelled_exactStrings() {
        XCTAssertEqual(IntentCopy.header(eventKind: .permissionNeeded), "Permission needed")
        XCTAssertEqual(IntentCopy.header(eventKind: .error),            "Something went wrong")
        XCTAssertEqual(IntentCopy.header(eventKind: .cancelled),        "Stopped")
    }

    func test_header_emptyVariants_returnEmptyString() {
        XCTAssertEqual(IntentCopy.header(eventKind: .textDelta),     "")
        XCTAssertEqual(IntentCopy.header(eventKind: .toolProgress),  "")
        XCTAssertEqual(IntentCopy.header(eventKind: .complete),      "")
    }

    // MARK: actionVerb (§10.2)

    func test_actionVerb_forAll12Tools_returnsMeaningfulVerb() {
        let tools = [
            "search_files", "read_document", "browse_web", "manage_notes",
            "apply_ops", "gen_image", "create_dir", "open_item",
            "read_screen", "metadata", "plan_ops", "planner"
        ]
        for tool in tools {
            let verb = IntentCopy.actionVerb(tool: tool)
            XCTAssertFalse(verb.isEmpty, "\(tool) should have a verb")
            XCTAssertNotEqual(verb, "working on that", "\(tool) should not fall back to generic")
        }
    }

    func test_actionVerb_specificMappings() {
        XCTAssertEqual(IntentCopy.actionVerb(tool: "search_files"),  "searching your files")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "read_document"), "reading your document")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "browse_web"),    "browsing the web")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "manage_notes"),  "working with your notes")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "apply_ops"),     "applying changes")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "gen_image"),     "generating the image")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "create_dir"),    "creating the folder")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "open_item"),     "opening")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "read_screen"),   "reading the screen")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "metadata"),      "checking file details")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "plan_ops"),      "planning")
        XCTAssertEqual(IntentCopy.actionVerb(tool: "planner"),       "planning")
    }

    func test_actionVerb_unknownTool_returnsFallback() {
        XCTAssertEqual(IntentCopy.actionVerb(tool: "brand_new_tool"), "working on that")
        XCTAssertEqual(IntentCopy.actionVerb(tool: ""),               "working on that")
    }

    // MARK: actionButton (§7.7)

    func test_actionButton_t0_returnsEmpty() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "Delete", tier: "t0"),
            ""
        )
    }

    func test_actionButton_t1_returnsEmpty() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "Move", tier: "t1"),
            ""
        )
    }

    func test_actionButton_gen_image_t1_returnsEmpty() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "gen_image", action: "Generate", tier: "t1"),
            ""
        )
    }

    func test_actionButton_apply_ops_t3_withCount() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "Delete", tier: "t3", itemCount: 3),
            "Delete 3 files"
        )
    }

    func test_actionButton_apply_ops_t3_withCountOne_usesActionOnly() {
        // count == 1 should not pluralise / interpolate; spec says ">1".
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "Delete", tier: "t3", itemCount: 1),
            "Delete"
        )
    }

    func test_actionButton_apply_ops_t3_noCount_usesAction() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "Move", tier: "t3"),
            "Move"
        )
    }

    func test_actionButton_apply_ops_t3_emptyAction_fallsBackToApply() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "", tier: "t3"),
            "Apply"
        )
    }

    func test_actionButton_apply_ops_t4_emptyAction_withCount() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "apply_ops", action: "", tier: "t4", itemCount: 47),
            "Apply 47 files"
        )
    }

    func test_actionButton_open_item_t2_alwaysOpen() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "open_item", action: "Open", tier: "t2"),
            "Open"
        )
        // Spec says "Open" regardless of what the LLM authored.
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "open_item", action: "Call", tier: "t3"),
            "Open"
        )
    }

    func test_actionButton_read_screen_t3_captureScreen() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "read_screen", action: "", tier: "t3"),
            "Capture screen"
        )
    }

    func test_actionButton_browse_web_t2_visitSite() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "browse_web", action: "Visit", tier: "t2"),
            "Visit site"
        )
    }

    func test_actionButton_manage_notes_t2_usesActionOrContinue() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "manage_notes", action: "Delete note", tier: "t3"),
            "Delete note"
        )
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "manage_notes", action: "", tier: "t2"),
            "Continue"
        )
    }

    func test_actionButton_unknownTool_t2_fallsBackToActionOrAllow() {
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "exotic_tool", action: "Proceed", tier: "t2"),
            "Proceed"
        )
        XCTAssertEqual(
            IntentCopy.actionButton(tool: "exotic_tool", action: "", tier: "t2"),
            "Allow"
        )
    }

    // MARK: errorDialog (§10.2)

    func test_errorDialog_networkUnreachable_exactString() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .networkUnreachable),
            "I can't reach the network right now. Want to try again?"
        )
    }

    func test_errorDialog_apiVariants_exactStrings() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .apiQuotaExceeded),
            "The AI service hit its limit. Check your API settings."
        )
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .apiKeyMissing),
            "Open AI Agent and add your Gemini API key."
        )
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .apiAuthFailed),
            "AI service rejected the key. Check the app's settings."
        )
    }

    func test_errorDialog_llmRefused_exactString() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .llmRefused),
            "I can't help with that request."
        )
    }

    func test_errorDialog_toolInternalError_interpolatesVerb() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .toolInternalError, toolName: "search_files"),
            "Something went wrong while searching your files. The app has the details."
        )
    }

    func test_errorDialog_toolTimeout_interpolatesVerb() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .toolTimeout, toolName: "browse_web"),
            "That browsing the web took too long. Want me to try a quicker version?"
        )
    }

    func test_errorDialog_toolInternalError_unknownTool_usesFallbackVerb() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .toolInternalError, toolName: nil),
            "Something went wrong while working on that. The app has the details."
        )
    }

    func test_errorDialog_permissionDenied_exactString() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .permissionDenied),
            "Okay, skipping that. I'll try without."
        )
    }

    func test_errorDialog_permissionBypassAttempt_isEmpty() {
        // Bypass attempts are *never* surfaced — only audit-logged.
        XCTAssertEqual(IntentCopy.errorDialog(variant: .permissionBypassAttempt), "")
    }

    func test_errorDialog_siriCeilingReached_exactString() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .siriCeilingReached),
            "I'm on it — watch the Dynamic Island. I'll let you know when done."
        )
    }

    func test_errorDialog_handoffFailed_exactString() {
        XCTAssertEqual(
            IntentCopy.errorDialog(variant: .handoffFailed),
            "I got interrupted — ask me again and I'll pick up."
        )
    }

    func test_errorDialog_userCancelled_exactString() {
        XCTAssertEqual(IntentCopy.errorDialog(variant: .userCancelled), "Stopped.")
    }

    /// Coverage guard: make sure every `ErrorVariantKey` case has a mapping
    /// (non-empty or intentionally empty for the two documented cases).
    func test_errorDialog_everyVariantHasAMapping() {
        let allowedEmpty: Set<ErrorVariantKey> = [.permissionBypassAttempt]
        for variant in ErrorVariantKey.allCases {
            let text = IntentCopy.errorDialog(variant: variant, toolName: "apply_ops")
            if allowedEmpty.contains(variant) {
                XCTAssertEqual(text, "", "\(variant) should be empty")
            } else {
                XCTAssertFalse(text.isEmpty, "\(variant) should have a dialog string")
            }
        }
    }
}
