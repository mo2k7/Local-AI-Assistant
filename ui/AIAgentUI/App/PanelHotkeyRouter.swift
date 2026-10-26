#if os(macOS)
//
//  PanelHotkeyRouter.swift
//  AIAgentUI
//
//  Redesign T13 (integration). What the panel shortcut does.
//
//  ⌘K is the app's global panel shortcut (Carbon hotkey + local monitor) and the design's
//  command-palette key. The Carbon hotkey consumes ⌘K before any window sees it, so a
//  SwiftUI `.keyboardShortcut("k")` in the panel would never fire (and with the local
//  monitor alone it would fire twice). The palette is therefore routed here:
//
//  - ⌘K while the floating panel is the key window → open / close the palette.
//  - ⌘K otherwise → show / hide the panel, as before.
//  - ⌘⇧K and ⌘⌥K → always show / hide the panel (so a shortcut can still hide it while the
//    owner works in it). The menu bar's "Show / Hide Panel" item now names ⌘⇧K.
//  - While first-run setup is open, the shortcut only tells setup it works
//    (`.panelHotkeyPressed`, T12 Q2); the panel doesn't jump over the setup window.
//
//  Every press posts `.panelHotkeyPressed` (only hotkey paths reach here, so a dock or
//  menu click never counts as "That works").
//

import Foundation

@MainActor
struct PanelHotkeyRouter {
    enum Action: Equatable {
        case togglePalette
        case togglePanel
        case none
    }

    var isPanelKey: @MainActor () -> Bool
    var isSetupOpen: @MainActor () -> Bool
    var togglePanel: @MainActor () -> Void
    var togglePalette: @MainActor () -> Void
    var notificationCenter: NotificationCenter = .default

    /// Pure routing (tested).
    static func action(for key: PanelHotkey, panelIsKey: Bool, setupIsOpen: Bool) -> Action {
        if setupIsOpen { return .none }
        switch key {
        case .primary: return panelIsKey ? .togglePalette : .togglePanel
        case .fallback: return .togglePanel
        }
    }

    /// One (debounced) hotkey press.
    @discardableResult
    func handle(_ key: PanelHotkey) -> Action {
        notificationCenter.post(name: .panelHotkeyPressed, object: nil)
        let action = Self.action(for: key, panelIsKey: isPanelKey(), setupIsOpen: isSetupOpen())
        // A palette would cover the decision. Other shortcuts can still bring the
        // current surface forward; the window controllers refuse pending-card hides.
        if action == .togglePalette && DesktopTaskPresentation.hasPendingApproval { return .none }
        switch action {
        case .togglePalette: togglePalette()
        case .togglePanel: togglePanel()
        case .none: break
        }
        return action
    }
}
#endif
