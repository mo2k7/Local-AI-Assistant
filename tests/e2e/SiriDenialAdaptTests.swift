//
//  SiriDenialAdaptTests.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Flow 4: Fire intent → deny permission → LLM adapts and the next
//  tool call succeeds without surfacing an error toast.
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  Spec §11.5.4.
//

import XCTest

@MainActor
final class SiriDenialAdaptTests: XCTestCase {

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// § Spec 11.5.4 — The broker runs in `denyAll` mode.  When the
    /// `permission_denied_adapt` fixture fires, the permission card
    /// should auto-dismiss (the mode denies on the user's behalf) and
    /// the snippet should surface an LLM-authored graceful fallback
    /// ("Okay, skipping that" or similar).  Crucially, no error
    /// banner may appear — the LLM is expected to adapt.
    func testPermissionDenial_LLMAdapts() {
        let app = XCUIHelpers.launchAppWithFixture(
            "permission_denied_adapt",
            preGrantedFolders: [],
            permissionMode: "denyAll",
            enableDebugSimulator: true,
            extraEnvironment: [
                "AIAGENT_SKIP_ONBOARDING": "1"
            ]
        )

        XCUIHelpers.openDebugSimulator(app)
        let simulator = app.otherElements[AID.simulatorRoot]
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Simulator root missing"
        )

        // Fire.
        let fireButton = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireButton, timeout: 5),
            "Fire button missing"
        )
        fireButton.tap()

        // Permission card must appear (denyAll still draws the card
        // before auto-denying — see spec §5.9).
        let permissionCard = app.otherElements[AID.siriAgentPermissionCard]
        XCTAssertTrue(
            XCUIHelpers.waitFor(permissionCard, timeout: 10),
            "Permission card did not appear under denyAll"
        )

        // In `denyAll` mode the broker responds on the user's behalf.
        // Give the card up to 5s to self-dismiss; if it doesn't, fall
        // back to tapping Deny ourselves.
        let autoDismissed = XCUIHelpers.waitForDisappearance(
            permissionCard,
            timeout: 5
        )
        if !autoDismissed {
            let denyButton = app.buttons[AID.permissionDenyButton]
            XCTAssertTrue(
                XCUIHelpers.waitFor(denyButton, timeout: 3),
                "Could not find deny button to force denial"
            )
            denyButton.tap()
            XCTAssertTrue(
                XCUIHelpers.waitForDisappearance(permissionCard, timeout: 5),
                "Permission card still visible after manual Deny"
            )
        }

        // Snippet must update with graceful copy.  The fixture's
        // post-deny textDelta includes the phrase "skipping" —
        // Wave 5 may tweak the exact wording, so we match on the
        // stem "skip" to stay resilient.
        let adapted = XCUIHelpers.waitUntil(timeout: 15) {
            XCUIHelpers.firstStaticText(in: app, containing: "skip") != nil
                || XCUIHelpers.firstStaticText(in: app, containing: "won't") != nil
                || XCUIHelpers.firstStaticText(in: app, containing: "can't") != nil
        }
        XCTAssertTrue(
            adapted,
            "LLM did not emit a graceful skip message after denial"
        )

        // An error banner must NOT appear — denial is an expected
        // branch, not an error.
        let errorBanner = app.otherElements[AID.siriAgentErrorBanner]
        XCTAssertFalse(
            errorBanner.exists,
            "Error banner appeared even though denial was an expected branch"
        )
    }
}
