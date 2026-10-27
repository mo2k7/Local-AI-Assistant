//
//  FocusModeModel.swift
//  AIAgentUI
//
//  Focus mode (power features Session 3): one key (⌘⇧F) hides everything but the current
//  agent; the same key brings it all back. Focus needs a run to focus on. Session 4's
//  workspace binds `shortcut` and reads `isOn` / `focusedRunID`.
//

import Observation
import SwiftUI

@MainActor
@Observable
final class FocusModeModel {
    nonisolated static let shortcut = KeyboardShortcut("f", modifiers: [.command, .shift])

    private(set) var isOn = false
    private(set) var focusedRunID: RunID?

    /// ⌘⇧F: focus `current`, or leave focus mode if it is on.
    func toggle(current: RunID?) {
        if isOn {
            clear()
        } else if let current {
            isOn = true
            focusedRunID = current
        }
    }

    func clear() {
        isOn = false
        focusedRunID = nil
    }

    /// The focused run left the board: show everything again.
    func runRemoved(_ id: RunID) {
        if focusedRunID == id { clear() }
    }
}
