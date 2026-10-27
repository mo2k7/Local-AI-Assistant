//
//  QuitGuard.swift
//  AIAgentUI
//
//  Session 2 · Background tasks run only while the app runs (owner decision): quitting with
//  some still working asks first. A task stopped by the quit shows in the Inbox as Stopped,
//  with Run Again.
//

import Foundation
#if os(macOS)
import AppKit
#endif

@MainActor
enum QuitGuard {
    static func message(running: Int) -> String {
        running == 1
            ? "1 background task is running — Quit anyway?"
            : "\(running) background tasks are running — Quit anyway?"
    }

    static let detail = "They stop when the app quits. Each one shows in the Inbox as Stopped, "
        + "with Run Again."

    #if os(macOS)
    /// `ask` returns whether the owner chose Quit.
    static func decide(running: Int, ask: (String) -> Bool) -> NSApplication.TerminateReply {
        guard running > 0 else { return .terminateNow }
        return ask(message(running: running)) ? .terminateNow : .terminateCancel
    }

    /// The production question: Quit and Cancel, Cancel on Esc (Return presses nothing).
    static func askWithAlert(_ message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        let quit = alert.addButton(withTitle: "Quit")
        quit.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
    #endif
}
