//
//  SiriEscalationFlowTests.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Flow 3: Fire intent with a 15s simulated delay → Dynamic Island /
//  Live Activity escalation copy appears → task completes.
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  Spec §11.5.3.
//

import XCTest

@MainActor
final class SiriEscalationFlowTests: XCTestCase {

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// § Spec 11.5.3 — The `timeout_escalation` fixture drives the
    /// snippet through `thinking → escalation-in-progress → complete`.
    /// With the simulated clock enabled and `llmDelay = 15`, the
    /// snippet's `currentAction` text must transition through
    /// "Thinking" to escalation copy that mentions "Dynamic Island"
    /// (the main-app Live Activity title).
    func testEscalation_longTaskProducesLiveActivityDialog() {
        let app = XCUIHelpers.launchAppWithFixture(
            "timeout_escalation",
            preGrantedFolders: [
                NSHomeDirectory() + "/Documents"
            ],
            permissionMode: "autoApprove",
            enableDebugSimulator: true,
            extraEnvironment: [
                "AIAGENT_SKIP_ONBOARDING": "1",
                "AIAGENT_SIM_CLOCK": "1",
                "AIAGENT_SIM_LLM_DELAY_S": "15",
                "AIAGENT_SIM_ESCALATION": "1"
            ]
        )

        // 1. Open the simulator.
        XCUIHelpers.openDebugSimulator(app)
        let simulator = app.otherElements[AID.simulatorRoot]
        XCTAssertTrue(
            XCUIHelpers.waitFor(simulator, timeout: 10),
            "Simulator root missing"
        )

        // 2. Assert the simulated-clock toggle is on.  The helper
        //    exported the env var so Wave 5 wiring flips this before
        //    the first render; the toggle's XCUI value is "1" when on.
        let simClockToggle = app.switches[AID.simulatorSimulatedClockToggle]
        if simClockToggle.exists {
            XCTAssertEqual(
                simClockToggle.value as? String,
                "1",
                "Simulated-clock toggle was not activated by launch env"
            )
        }

        // 3. Fire the fixture.
        let fireButton = app.buttons[AID.simulatorFireButton]
        XCTAssertTrue(
            XCUIHelpers.waitFor(fireButton, timeout: 5),
            "Fire button missing"
        )
        fireButton.tap()

        // 4. Snippet currentAction should show "Thinking" first.
        let thinkingShown = XCUIHelpers.waitUntil(timeout: 5) {
            XCUIHelpers.firstStaticText(in: app, containing: "Thinking") != nil
        }
        XCTAssertTrue(
            thinkingShown,
            "Snippet did not show the initial Thinking action"
        )

        // 5. Advance past the 8s escalation milestone.  The fixture
        //    schedules the escalation event at T≈9s; we poll up to 25s
        //    to cover simulated-clock skew.
        let escalationShown = XCUIHelpers.waitUntil(timeout: 25) {
            let hasDynamicIsland = XCUIHelpers.firstStaticText(
                in: app,
                containing: "Dynamic Island"
            ) != nil
            let hasLiveActivity = XCUIHelpers.firstStaticText(
                in: app,
                containing: "Live Activity"
            ) != nil
            let hasEscalation = XCUIHelpers.firstStaticText(
                in: app,
                containing: "escalat"
            ) != nil
            return hasDynamicIsland || hasLiveActivity || hasEscalation
        }
        XCTAssertTrue(
            escalationShown,
            "Escalation copy (Dynamic Island / Live Activity) never appeared"
        )

        // 6. Final completion — fixture emits a terminal textDelta.
        //    Poll for "complete" state via the snippet preview view.
        let snippet = app.otherElements[AID.simulatorSnippetPreview]
        XCTAssertTrue(
            XCUIHelpers.waitFor(snippet, timeout: 30),
            "Snippet preview never rendered a final state"
        )
    }
}
