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
        + "with Resume and Run Again."

    /// The quit decision: ask only when tasks run; on Quit, first tell the backend (at most
    /// `bound`) so they never resume on their own after the restart. A backend that doesn't
    /// answer in time never holds the quit. Returns whether to quit.
    static func decideAndMark(running: Int, ask: (String) -> Bool,
                              mark: @escaping @MainActor () async -> Void,
                              bound: Duration = .milliseconds(1500)) async -> Bool {
        guard running > 0 else { return true }
        guard ask(message(running: running)) else { return false }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await mark() }
            group.addTask { try? await Task.sleep(for: bound) }
            await group.next()
            group.cancelAll()
        }
        return true
    }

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
