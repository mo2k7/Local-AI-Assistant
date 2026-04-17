//
//  SiriOnboardingFlowTests.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Flow 1: Onboarding pre-grant → fire intent via simulator → receive
//  result without re-prompting for permission.
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  Spec §11.5.1.
//

import XCTest

@MainActor
final class SiriOnboardingFlowTests: XCTestCase {

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// § Spec 11.5.1 — First-launch onboarding pre-grants Documents,
    /// then a `.files.search` intent fires without a T2 permission
    /// card appearing.  Success is asserted by (a) the absence of the
    /// permission card for the full run and (b) the snippet preview
    /// showing the complete match copy from the
    /// `direct_file_search_pre_granted` fixture.
    func testOnboardingPreGrant_firesIntentWithoutPermissionPrompt() {
        // Fresh launch — no pre-granted folders; onboarding will be
        // shown because the wizard has not been completed before.
        let app = XCUIHelpers.launchAppWithFixture(
            "direct_file_search_pre_granted",
            preGrantedFolders: [],
            permissionMode: "autoApprove",
            enableDebugSimulator: true,
            extraEnvironment: [
                "AIAGENT_FORCE_SHOW_ONBOARDING": "1"
            ]
        )

        // 1. Onboarding container is visible.
        let onboarding = app.otherElements[AID.onboardingContainer]
        XCTAssertTrue(
            XCUIHelpers.waitFor(onboarding, timeout: 10),
            "Expected onboarding container after fresh install"
        )

        // 2. Tap the Documents recommended row to select it.
        let documentsRow = app.buttons[AID.onboardingRecommendedDocuments]
        XCTAssertTrue(
            XCUIHelpers.waitFor(documentsRow, timeout: 5),
            "Expected Documents recommended row"
        )
        documentsRow.tap()

        // 3. Tap Continue — granting Documents.
        let continueButton = app.buttons[AID.onboardingContinueButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(continueButton, timeout: 5),
            "Expected Continue button"
        )
        continueButton.tap()

        // Onboarding should dismiss.
        XCTAssertTrue(
            XCUIHelpers.waitForDisappearance(onboarding, timeout: 10),
            "Onboarding did not dismiss after Continue"
        )

        // 4. Navigate to the Debug Siri Simulator.  In `-UI_TEST 1`
        //    mode the simulator is unlocked directly; fall back to the
        //    7-tap Settings path when the shortcut isn't wired.
        XCUIHelpers.openDebugSimulator(app)

        let simulator = app.otherElements[AID.simulatorRoot]
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Debug Siri Simulator did not appear"
        )

        // 5. Fire the intent with the pre-granted fixture.
        let fireButton = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireButton, timeout: 5),
            "Fire button missing from simulator"
        )
        fireButton.tap()

        // 6. Assert the permission card DOES NOT appear at any point
        //    during the fixture window.  The fixture runs ~3.2s; we
        //    poll for 4s to be safe.
        let permissionCard = app.otherElements[AID.siriAgentPermissionCard]
        let noCardShown = XCUIHelpers.waitUntil(timeout: 4.0) {
            permissionCard.exists
        } == false
        XCTAssertTrue(
            noCardShown,
            "Permission card appeared even though Documents was pre-granted"
        )

        // 7. Snippet preview should show the final match copy.  The
        //    fixture's final text is "I found your resume: resume_2026.pdf."
        //    — we look for the filename substring so minor copy
        //    wording changes don't break the assertion.
        let snippet = app.otherElements[AID.simulatorSnippetPreview]
        XCTAssertTrue(
            XCUIHelpers.waitFor(snippet, timeout: 10),
            "Snippet preview never rendered"
        )
        let matchText = XCUIHelpers.firstStaticText(
            in: app,
            containing: "resume_2026.pdf"
        )
        XCTAssertNotNil(
            matchText,
            "Final snippet did not include the expected file name"
        )
    }
}
