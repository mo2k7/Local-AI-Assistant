//
//  BackgroundWindows.swift
//  AIAgentUI
//
//  Session 2 · The Inbox and Skills windows (menu Window › Inbox ⌘⇧I and Skills ⌘⇧L; the
//  menu bar extra), and starting a task in the background (the composer's Run in Background,
//  ⌘⌥Return): `run.start`, then `run.background` on the same connection.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The one run request the launcher needs (`IPCClient`'s `run.start`).
@MainActor
protocol BackgroundRunStarting: AnyObject {
    func startRun(_ spec: RunSpec) async throws -> RunSnapshot
}

#if os(macOS)
extension IPCClient: BackgroundRunStarting {}
#endif

@MainActor
enum BackgroundTaskLauncher {
    enum Failure: Error, Equatable, SkillsInboxOwnerMessage {
        case emptyTask
        case startUnconfirmed

        var ownerMessage: String {
            switch self {
            case .emptyTask: return "Type what the background task should do first."
            case .startUnconfirmed: return "Check the Run Board before trying again. The run may have started."
            }
        }
    }

    enum StartedRun: Equatable {
        case background(String)
        case backgroundUnconfirmed(String)
    }

    /// Starts `draft` with the composer's attached files as a run in the chat's skill mode, with
    /// the owner's cost cap for new background tasks (`nil`: no cap), and moves it to the
    /// background. Attachments alone are a task, worded as the chat's own send words them; the
    /// backend checks every path at prompt time like a chat's (blocked set, allowed roots).
    /// Once start succeeds, even a lost background reply refers to an existing run.
    static func start(draft: RunSpec, attachments: [String], mode: SkillMode, cap: Double?,
                      runs: BackgroundRunStarting,
                      transport: SkillsInboxTransport) async throws -> StartedRun {
        let trimmed = draft.task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text = trimmed.isEmpty
                ? ComposerText.outgoingPrompt(text: trimmed, attachmentCount: attachments.count)
                : trimmed
        else { throw Failure.emptyTask }
        var spec = draft
        spec.task = text
        spec.skillMode = mode.rawValue
        spec.budget = BackgroundCap.budget(spec.budget, cap: cap)
        spec.inputPaths = attachments
        let run: RunSnapshot
        do {
            run = try await runs.startRun(spec)
        } catch IPCRequestError.disconnected, IPCRequestError.timeout,
                IPCRequestError.invalidPayload, RunsClientError.malformedReply {
            throw Failure.startUnconfirmed
        }
        do {
            try await transport.setRunBackground(id: run.id, on: true)
            return .background(run.id)
        } catch {
            return .backgroundUnconfirmed(run.id)
        }
    }

    /// The composer's attachments after a start: those it sent leave; one dropped while the task
    /// was starting stays for the next message.
    static func remaining(current: [String], sent: [String]) -> [String] {
        current.filter { !sent.contains($0) }
    }
}

/// The copy and symbols every Inbox / Skills entry point shares (workspace toolbar, the
/// panel's menu, the menu bar extra, Window menu).
enum BackgroundEntryPoints {
    static func inboxTitle(openCount: Int) -> String {
        openCount > 0 ? "Inbox (\(openCount))" : "Inbox"
    }

    static func inboxSymbol(openCount: Int) -> String {
        openCount > 0 ? "bell.badge" : "bell"
    }

    static let skillsTitle = "Skills"
    static let skillsSymbol = "book"

    /// Window menu keys: Inbox ⌘⇧I, Skills ⌘⇧L (library). ⌘⇧K is the panel's show / hide key
    /// (`PanelHotkeyRouter`), whose Carbon hotkey would take it before the menu.
    static let inboxKey: KeyEquivalent = "i"
    static let skillsKey: KeyEquivalent = "l"
    static let menuModifiers: EventModifiers = [.command, .shift]
}

#if os(macOS)
@MainActor
final class BackgroundWindows: NSObject, NSWindowDelegate {
    static let shared = BackgroundWindows()

    private var inbox: NSWindow?
    private var skills: NSWindow?

    var isInboxKey: Bool { inbox?.isKeyWindow ?? false }

    func showInbox() {
        // Session 4: the workspace window's sidebar Inbox replaces this window once it's up.
        if AgentWindowController.shared.openWorkspaceDestination(.inbox) { return }
        if inbox == nil {
            let window = RedesignWindow.make(
                title: "Inbox", size: CGSize(width: 620, height: 680),
                minSize: CGSize(width: 440, height: 360), nativeChrome: true,
                content: InboxView(model: .shared))
            window.delegate = self
            inbox = window
        }
        if let inbox { RedesignWindow.bringForward(inbox) }
        Task { await InboxModel.shared.reload() }
    }

    func showSkills() {
        if AgentWindowController.shared.openWorkspaceDestination(.skills) { return }
        if skills == nil {
            let window = RedesignWindow.make(
                title: "Skills", size: CGSize(width: 640, height: 720),
                minSize: CGSize(width: 480, height: 420), nativeChrome: true,
                content: ScrollView {
                    SkillsPane(model: .shared).padding(Theme.Spacing.l)
                }
                .background(Theme.panelBackground))
            window.delegate = self
            skills = window
        }
        if let skills { RedesignWindow.bringForward(skills) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === inbox { inbox = nil }
        if window === skills { skills = nil }
    }
}
#endif
