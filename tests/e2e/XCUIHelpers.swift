//
//  XCUIHelpers.swift
//  AIAgent E2E — Wave 3c Agent M
//
//  Shared XCUITest utilities: app launch with deterministic fixture +
//  permission-mode injection, element waiting, and the canonical list
//  of accessibility identifiers the flow tests reference.
//
//  NOTE: Requires Wave 5 Xcode wiring to honor launch arguments —
//  tests authored to match expected behavior.  See final report for
//  the exact integration points.
//
//  Spec reference: `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §11.5 (XCUITest E2E — 5 flows) + §9.2 (Debug Siri Simulator).
//

import XCTest

// MARK: - XCUIHelpers

/// Static facade for XCUITest helpers.  Everything is @MainActor because
/// XCUITest element interactions must happen on the main thread.
@MainActor
enum XCUIHelpers {

    // MARK: Launch

    /// Launch the app in UI-test mode with a specific fixture scripted
    /// into the Debug Siri Simulator and the permission broker set to
    /// the requested mode.
    ///
    /// - Parameters:
    ///   - fixtureName: The canonical fixture (raw string of
    ///     `FixtureName`) to preselect in the simulator.  Passing an
    ///     empty string disables preselection.
    ///   - preGrantedFolders: Folder paths (comma-joined in env) that
    ///     should be pre-granted on launch.  Wave 5 honors this by
    ///     synthesising `GrantStore` entries before the first view
    ///     renders.
    ///   - permissionMode: One of `"autoApprove"`, `"denyAll"`,
    ///     `"interactive"` — matches
    ///     `SiriSimulatorController.PermissionMode.rawValue`.
    ///   - enableDebugSimulator: When `true` (the default), the Debug
    ///     Siri Simulator is unlocked at launch (bypassing the 7-tap
    ///     gesture).  Tests that exercise the 7-tap flow itself should
    ///     set this to `false`.
    ///   - extraEnvironment: Any additional launch environment keys.
    ///
    /// - Returns: A launched `XCUIApplication`.
    static func launchAppWithFixture(
        _ fixtureName: String,
        preGrantedFolders: [String] = [],
        permissionMode: String = "autoApprove",
        enableDebugSimulator: Bool = true,
        extraEnvironment: [String: String] = [:]
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-UI_TEST", "1",
            "-DEBUG_SIMULATOR", enableDebugSimulator ? "1" : "0",
            "-FIXTURE_NAME", fixtureName,
            "-PERMISSION_MODE", permissionMode,
        ]
        var env: [String: String] = [
            "AIAGENT_PRE_GRANTED_FOLDERS": preGrantedFolders.joined(separator: ","),
            "AIAGENT_UI_TEST_MODE": "1",
            "AIAGENT_FIXTURE_NAME": fixtureName,
            "AIAGENT_PERMISSION_MODE": permissionMode,
            "AIAGENT_DEBUG_SIMULATOR_UNLOCKED": enableDebugSimulator ? "1" : "0",
        ]
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        app.launchEnvironment = env
        app.launch()
        return app
    }

    // MARK: Waiting

    /// Wait for an element to exist on screen.
    @discardableResult
    static func waitFor(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        element.waitForExistence(timeout: timeout)
    }

    /// Wait for an element to *disappear*.  Returns `false` if it's
    /// still present after the timeout.
    @discardableResult
    static func waitForDisappearance(
        _ element: XCUIElement,
        timeout: TimeInterval = 10
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return !element.exists
    }

    /// Poll a condition until it evaluates `true` or the timeout lapses.
    @discardableResult
    static func waitUntil(
        timeout: TimeInterval = 10,
        poll: TimeInterval = 0.2,
        _ predicate: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: poll)
        }
        return predicate()
    }

    /// Find an element whose label contains `needle` (case-insensitive).
    /// Useful for asserting free-form snippet copy without pinning the
    /// exact string.
    static func firstStaticText(
        in app: XCUIApplication,
        containing needle: String
    ) -> XCUIElement? {
        let predicate = NSPredicate(
            format: "label CONTAINS[cd] %@",
            needle
        )
        let query = app.staticTexts.matching(predicate)
        return query.count > 0 ? query.element(boundBy: 0) : nil
    }

    // MARK: Debug simulator navigation

    /// Open the Debug Siri Simulator by performing the 7-tap unlock on
    /// the Settings version row.  Assumes Settings is already open.
    static func openDebugSimulatorViaVersionTaps(_ app: XCUIApplication) {
        let versionRow = app.otherElements[AID.debugVersionRow]
            .firstMatch
            .exists
            ? app.otherElements[AID.debugVersionRow].firstMatch
            : app.staticTexts[AID.debugVersionRow].firstMatch
        XCTAssertTrue(
            waitFor(versionRow, timeout: 5),
            "Version row (aid=\(AID.debugVersionRow)) did not appear in Settings"
        )
        for _ in 0..<7 {
            versionRow.tap()
        }
        let siriSimEntry = app.buttons[AID.debugMenuSiriSimulator].firstMatch
        XCTAssertTrue(
            waitFor(siriSimEntry, timeout: 5),
            "Debug menu did not unlock after 7 taps"
        )
        siriSimEntry.tap()
    }

    /// Shortcut path: the app was launched with
    /// `-DEBUG_SIMULATOR 1`, so the simulator view is directly
    /// presentable via a deep link wired in Wave 5.  Falls through to
    /// the 7-tap path when the deep link isn't available.
    static func openDebugSimulator(_ app: XCUIApplication) {
        // Preferred: direct root element for `SiriSimulatorView`.
        let root = app.otherElements[AID.simulatorRoot].firstMatch
        if waitFor(root, timeout: 2) { return }
        // Fallback: Settings → 7-tap.
        openSettingsInline(app)
        openDebugSimulatorViaVersionTaps(app)
    }

    /// Open the inline settings sheet from the main panel.
    static func openSettingsInline(_ app: XCUIApplication) {
        let settingsButton = app.buttons["settings"].firstMatch.exists
            ? app.buttons["settings"].firstMatch
            : app.buttons["Settings"].firstMatch
        if settingsButton.exists {
            settingsButton.tap()
        }
    }
}

// MARK: - Accessibility identifier registry

/// Canonical accessibility identifiers used by the E2E flows.  Keeping
/// them in one place means tests reference a single source of truth and
/// view-side additions stay one-liner-additive.
enum AID {
    // Onboarding
    static let onboardingContainer = "onboarding.container"
    static let onboardingRecommendedDocuments = "onboarding.recommended.documents"
    static let onboardingRecommendedDownloads = "onboarding.recommended.downloads"
    static let onboardingRecommendediCloud = "onboarding.recommended.iCloudDrive"
    static let onboardingContinueButton = "onboarding.continueButton"
    static let onboardingSkipButton = "onboarding.skipButton"
    static let onboardingSkipToolbar = "onboarding.skipToolbarButton"

    // Debug menu + Simulator
    static let debugVersionRow = "debug.versionRow"
    static let debugMenuSiriSimulator = "debug.menu.siriSimulator"
    static let simulatorRoot = "simulator.root"
    static let simulatorFireButton = "simulator.fireButton"
    static let simulatorCancelButton = "simulator.cancelButton"
    static let simulatorReplayButton = "simulator.replayButton"
    static let simulatorFixturePicker = "simulator.fixturePicker"
    static let simulatorSimulatedClockToggle = "simulator.simulatedClockToggle"
    static let simulatorLLMDelaySlider = "simulator.llmDelaySlider"
    static let simulatorEscalationToggle = "simulator.escalationToggle"
    static let simulatorPermissionModePicker = "simulator.permissionModePicker"
    static let simulatorEventLog = "simulator.eventLog"
    static let simulatorSnippetPreview = "simulator.snippetPreview"

    // Siri agent view (live snippet)
    static let siriAgentRoot = "siriAgentView.root"
    static let siriAgentCurrentAction = "siriAgentView.currentAction"
    static let siriAgentResponseText = "siriAgentView.responseText"
    static let siriAgentPermissionCard = "siriAgentView.permissionCard"
    static let siriAgentErrorBanner = "siriAgentView.errorBanner"

    // Permission cards
    static let permissionCardT1 = "permissionCard.t1"
    static let permissionCardT2 = "permissionCard.t2"
    static let permissionCardT3 = "permissionCard.t3"
    static let permissionCardT4 = "permissionCard.t4"
    static let permissionActionButton = "permissionCard.actionButton"
    static let permissionDenyButton = "permissionCard.denyButton"

    // Granted folders settings
    static let privacyGrantedFoldersLink = "settings.privacy.grantedFolders"
    static let grantedFoldersList = "grantedFolders.list"
    static let grantedFolderRevokeButton = "grantedFolders.row.revokeButton"
    static let grantedFoldersRevokeAll = "grantedFolders.revokeAll"
}
