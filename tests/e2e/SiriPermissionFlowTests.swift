//
//  SiriPermissionFlowTests.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Flow 2: Fire intent → permission card → tap grant → auto-resume.
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  Spec §11.5.2.
//

import XCTest

@MainActor
final class SiriPermissionFlowTests: XCTestCase {

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// § Spec 11.5.2 — When the fixture declares a needs-grant state,
    /// the T2 permission card appears; tapping the action-verb button
    /// should dismiss the card and the snippet should resume.  The
    /// `fileImporter` sheet that appears after tapping "Choose Folder"
    /// is an OS-owned surface that XCUITest cannot script reliably —
    /// we leave a `TODO` and assert only the pre-picker behaviour plus
    /// the post-resume snippet state once the fixture re-enters the
    /// happy path.
    func testPermissionFlow_grantAndAutoResume() {
        let app = XCUIHelpers.launchAppWithFixture(
            "file_search_needs_grant",
            preGrantedFolders: [],
            permissionMode: "interactive",
            enableDebugSimulator: true,
            extraEnvironment: [
                "AIAGENT_SKIP_ONBOARDING": "1"
            ]
        )

        // 1. Navigate to the simulator.
        XCUIHelpers.openDebugSimulator(app)
        let simulator = app.otherElements[AID.simulatorRoot]
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Debug Siri Simulator did not appear"
        )

        // 2. Fire the fixture.
        let fireButton = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireButton, timeout: 5),
            "Fire button missing"
        )
        fireButton.tap()

        // 3. The permission card must appear with T2 styling.
        let permissionCard = app.otherElements[AID.siriAgentPermissionCard]
        XCTAssertTrue(
            XCUIHelpers.waitFor(permissionCard, timeout: 10),
            "Expected permission card to appear after fire"
        )
        let t2 = app.otherElements[AID.permissionCardT2]
        XCTAssertTrue(
            XCUIHelpers.waitFor(t2, timeout: 5),
            "Permission card did not render the T2 variant"
        )

        // 4. Tap the action-verb button.  Copy varies — `IntentCopy`
        //    selects a verb like "Choose Folder" for grant requests.
        //    We reach the button via its stable accessibility ID.
        let actionButton = app.buttons[AID.permissionActionButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(actionButton, timeout: 5),
            "Permission card action button missing"
        )
        actionButton.tap()

        // 5. TODO — the system `fileImporter` cannot be scripted from
        //    XCUITest reliably.  Wave 5 may stub the picker behind a
        //    `-UI_TEST 1` branch that auto-accepts the Documents URL;
        //    until then we cannot verify the grant-issuance leg
        //    end-to-end.  Skip the grant confirmation and jump to the
        //    resume assertion, which the simulator feeds via the
        //    fixture's post-grant events.
        //
        //    To run the full loop manually:
        //      1. When the system sheet opens, pick ~/Documents.
        //      2. Tap "Done".
        //      3. Verify the T2 card dismisses and the snippet
        //         updates with the "resumed" copy.
        //
        //    When Wave 5 adds the auto-picker stub, replace this
        //    block with the real dismiss + resume assertion.

        // 6. Assert the permission card eventually dismisses.
        let cardGone = XCUIHelpers.waitForDisappearance(
            permissionCard,
            timeout: 20
        )
        XCTAssertTrue(
            cardGone,
            "Permission card never dismissed after action tap"
        )

        // 7. Snippet should show a resumed state.  The fixture
        //    schedules a post-grant `textDelta` with copy like
        //    "resuming…" so we pin on the substring "resum" —
        //    matches "resumed", "resuming", "resumed search".
        let resumedText = XCUIHelpers.waitUntil(timeout: 15) {
            XCUIHelpers.firstStaticText(in: app, containing: "resum") != nil
        }
        XCTAssertTrue(
            resumedText,
            "Snippet never emitted a post-grant resume update"
        )
    }
}
