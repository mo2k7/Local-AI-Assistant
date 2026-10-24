//
//  AppNavigation.swift
//  AIAgentUI
//
//  Redesign T13 (integration). Where the surfaces send the owner next: the ⌘K palette,
//  Settings at a pane / tool / rule (the panel's inline overlay or the Settings window),
//  the full window's Timeline / Terminal tabs, the receipt window, the plan review window
//  and the log. Views ask for a destination here; the windows that answer are set up by
//  `AppDelegate` (Window/*), so this file has no AppKit window code of its own.
//
//  Navigation only: nothing here sends a prompt, answers an approval or changes a setting.
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class AppNavigation: ObservableObject {
    static let shared = AppNavigation()

    /// The command palette (Surface 03 · 1b). One model for the list and the preview card.
    let palette = PaletteModel()

    // MARK: Settings

    /// The panel's Settings overlay (`InlineSettingsView`).
    @Published var isInlineSettingsPresented = false
    /// Where the overlay opens; consumed (set back to nil) once Settings handled it.
    @Published var inlineSettingsDeepLink: SettingsDeepLink?
    /// Where the Settings window (`Settings {}` scene) opens; consumed once handled.
    @Published var settingsWindowDeepLink: SettingsDeepLink?

    // MARK: Log

    /// "Show Log" on a failed run: the app's backend log, read only.
    @Published var isLogPresented = false

    // MARK: Window hooks (set by AppDelegate)

    /// Opens the full window on a tab (Timeline | Terminal).
    var openFullWindowHandler: (@MainActor (TerminalWindowTab) -> Void)?
    /// Opens the receipt window: a receipt, or Task History when nil.
    var openReceiptWindowHandler: (@MainActor (TaskReceipt?) -> Void)?
    /// Opens Settings' own window (the `Settings {}` scene).
    var showSettingsWindow: @MainActor () -> Void = {
        #if os(macOS)
        NSApp.activate(ignoringOtherApps: true)
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
        #endif
    }

    init() {}

    // MARK: Settings

    /// Settings at `link`, in the panel's overlay (the panel is where the owner is).
    func openInlineSettings(_ link: SettingsDeepLink? = nil) {
        palette.close()
        inlineSettingsDeepLink = link
        isInlineSettingsPresented = true
    }

    /// Settings at `link`, in the Settings window (from a window other than the panel:
    /// setup, the full window, the plan review window).
    func openSettingsWindow(_ link: SettingsDeepLink? = nil) {
        settingsWindowDeepLink = link
        showSettingsWindow()
    }

    /// The approval card's "Edit in Settings" (T05). `ruleID` is the Without Asking rule id
    /// (`LivePermissionBackend.rule(forShellCommand:).id.uuidString`): Settings lands on
    /// Allowed Without Asking, scrolls to the rule and pulses it (T11).
    func editInSettings(ruleID: String, inWindow: Bool = false) {
        guard let link = Self.deepLink(forRuleID: ruleID) else { return }
        if inWindow { openSettingsWindow(link) } else { openInlineSettings(link) }
    }

    /// The deep link for a rule id the card hands over; nil when it isn't a rule id.
    nonisolated static func deepLink(forRuleID ruleID: String) -> SettingsDeepLink? {
        UUID(uuidString: ruleID).map { .rule($0) }
    }

    // MARK: Windows

    func openFullWindow(tab: TerminalWindowTab) {
        openFullWindowHandler?(tab)
    }

    func openReceiptWindow(_ receipt: TaskReceipt? = nil) {
        openReceiptWindowHandler?(receipt)
    }

    func showLog() {
        palette.close()
        isLogPresented = true
    }
}

// MARK: - Shared run recorder

extension TimelineRunRecorder {
    /// What this app session saw of each run. One recorder for the panel and the full window,
    /// so both show the same steps and timings (the panel's `TimelineRecorderDriver` feeds it).
    static let shared = TimelineRunRecorder()
}
