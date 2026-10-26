#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite("Desktop Settings entry points")
struct DesktopSettingsEntryPointTests {
    @Test func menuAndCommandCommaUseTheWorkspaceRoute() throws {
        let delegate = try IntegrationSource.read("App/AppDelegate.swift")
        let preferences = delegate.components(separatedBy: "@objc func showPreferences() {")[1]
            .components(separatedBy: "@objc func showPermissions()")[0]
        #expect(preferences.contains("AgentWindowController.shared.showSettings(appState: appState)"))
        #expect(!preferences.contains("openSettingsWindow"))
        let app = try IntegrationSource.read("App/AIAgentUIApp.swift")
        #expect(app.contains("CommandGroup(replacing: .appSettings)"))
        #expect(app.contains("AgentWindowController.shared.showSettings(appState: appState)"))
        #expect(app.contains(".keyboardShortcut(\",\", modifiers: .command)"))
    }

    @Test func noStandaloneSettingsSceneOrLegacyWindowCallersRemain() throws {
        let app = try IntegrationSource.read("App/AIAgentUIApp.swift")
        #expect(app.range(of: #"(?m)^\s*Settings\s*\{"#, options: .regularExpression) == nil)
        #expect(!app.contains("struct SettingsSceneView"))
        for path in IntegrationSource.allSwiftFiles() {
            let source = try IntegrationSource.read(path)
            for obsolete in [".openSettingsWindow(", ".showSettingsWindow",
                             "settingsWindowDeepLink", "showPreferencesWindow:",
                             "showSettingsWindow:"] {
                #expect(!source.contains(obsolete), "Legacy Settings window route in \(path): \(obsolete)")
            }
        }
    }

    @Test func workspaceIsRevealedBeforeGuardedInlineSettings() throws {
        let controllers = try IntegrationSource.read("Window/RedesignWindowControllers.swift")
        let route = controllers.components(separatedBy: "func showSettings(appState:")[1]
            .components(separatedBy: "func bringForward()")[0]
        let reveal = try #require(route.range(of: "show(tab: .timeline, appState: appState)"))
        let present = try #require(route.range(of:
            "DesktopWorkspacePolicy.openSettings(model: model, navigation: .shared)"))
        #expect(reveal.lowerBound < present.lowerBound)
        #expect(!route.contains("NSHosting"))
    }
}
#endif
