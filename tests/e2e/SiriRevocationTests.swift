//
//  SiriRevocationTests.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Flow 5: Pre-granted Documents → fire intent (succeeds) → revoke
//  grant in Settings → fire same intent again → permission card now
//  appears (revocation invalidates the session).
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  Spec §11.5.5.
//

import XCTest

@MainActor
final class SiriRevocationTests: XCTestCase {

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// § Spec 11.5.5 — Start with a `.resource`-scoped grant on
    /// Documents, fire the pre-granted fixture (succeeds silently),
    /// walk Settings → Privacy → Granted Folders → Revoke, then fire
    /// the fixture again.  The second fire must surface a permission
    /// card because the grant no longer covers the target folder.
    func testRevocation_invalidatesActiveSession() {
        let documentsPath = NSHomeDirectory() + "/Documents"
        let app = XCUIHelpers.launchAppWithFixture(
            "direct_file_search_pre_granted",
            preGrantedFolders: [documentsPath],
            permissionMode: "interactive",
            enableDebugSimulator: true,
            extraEnvironment: [
                "AIAGENT_SKIP_ONBOARDING": "1"
            ]
        )

        // 1. Fire the first run — should succeed without a card.
        XCUIHelpers.openDebugSimulator(app)
        let simulator = app.otherElements[AID.simulatorRoot]
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Simulator root missing"
        )

        let fireButton = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireButton, timeout: 5),
            "Fire button missing"
        )
        fireButton.tap()

        let permissionCard = app.otherElements[AID.siriAgentPermissionCard]
        let noCardFirstRun = XCUIHelpers.waitUntil(timeout: 5) {
            permissionCard.exists
        } == false
        XCTAssertTrue(
            noCardFirstRun,
            "First run surfaced a permission card despite pre-grant"
        )

        // Confirm the fixture finished.
        let firstRunDone = XCUIHelpers.waitUntil(timeout: 15) {
            XCUIHelpers.firstStaticText(
                in: app,
                containing: "resume_2026.pdf"
            ) != nil
        }
        XCTAssertTrue(
            firstRunDone,
            "First run did not complete with the expected snippet"
        )

        // 2. Back out of simulator → Settings → Privacy.
        //
        //    The simulator is reached through Settings, so pop once to
        //    get back to Settings.  (Navigation stack — Back button
        //    has stable label "Settings" or similar.  Prefer the
        //    automation-friendly "Back" button when present.)
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        if backButton.exists {
            backButton.tap()
        }

        // Drill into Granted Folders.
        let grantedFoldersLink = app.buttons[AID.privacyGrantedFoldersLink]
            .firstMatch
            .exists
            ? app.buttons[AID.privacyGrantedFoldersLink].firstMatch
            : app.otherElements[AID.privacyGrantedFoldersLink].firstMatch
        XCTAssertTrue(
            XCUIHelpers.waitFor(grantedFoldersLink, timeout: 10),
            "Granted Folders link not visible in Settings"
        )
        grantedFoldersLink.tap()

        // 3. Tap Revoke on the Documents row.  Granted Folders rows
        //    expose a per-row Revoke button (see
        //    `GrantedFoldersSettingsView`).
        let revokeButton = app.buttons[AID.grantedFolderRevokeButton].firstMatch
        XCTAssertTrue(
            XCUIHelpers.waitFor(revokeButton, timeout: 10),
            "Revoke button not present for granted Documents row"
        )
        revokeButton.tap()

        // Confirmation dialog.  The row uses a `.confirmationDialog`
        // with a destructive "Revoke" action.
        let confirmRevoke = app.buttons["Revoke"]
            .matching(NSPredicate(format: "label == %@", "Revoke"))
            .element(boundBy: 0)
        if confirmRevoke.exists {
            confirmRevoke.tap()
        } else {
            // SwiftUI may route the confirm through an alert rather
            // than a dialog — try the alert path.
            let alertRevoke = app.alerts.buttons["Revoke"]
            if alertRevoke.exists { alertRevoke.tap() }
        }

        // 4. The row should disappear (or the list should fall to
        //    the empty state).
        let rowGone = XCUIHelpers.waitForDisappearance(
            app.buttons[AID.grantedFolderRevokeButton].firstMatch,
            timeout: 10
        )
        XCTAssertTrue(
            rowGone,
            "Documents row still visible after revocation"
        )

        // 5. Return to the simulator and fire again.  This time the
        //    broker must re-attest → permission card must appear.
        let backToSettings = app.navigationBars.buttons.element(boundBy: 0)
        if backToSettings.exists { backToSettings.tap() }
        XCUIHelpers.openDebugSimulator(app)
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Simulator did not reappear after revoke flow"
        )

        let fireAgain = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireAgain, timeout: 5),
            "Fire button missing on second run"
        )
        fireAgain.tap()

        let cardAppears = XCUIHelpers.waitFor(
            app.otherElements[AID.siriAgentPermissionCard],
            timeout: 15
        )
        XCTAssertTrue(
            cardAppears,
            "Permission card did not re-appear after grant revocation"
        )
    }
}
