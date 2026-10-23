//
//  SudoTouchIDSetup.swift
//  AIAgentUI
//
//  One-time setup sheet for "Touch ID for sudo is not set up".
//
//  The app NEVER edits /etc and NEVER runs the command. The sheet explains
//  the exact `sudo_local` line, copies the command to the clipboard, and
//  opens Terminal so the owner can paste, review and run it themselves.
//

import Combine
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Content and trigger

enum SudoTouchIDSetup {
    /// The backend sends exactly this text in an approval's `reasons`
    /// (or in the `shell` result of a sudo refusal) when Touch ID for sudo is missing.
    static let triggerReason = "Touch ID for sudo is not set up"
    static let pamFile = "/etc/pam.d/sudo_local"
    static let pamLine = "auth       sufficient     pam_tid.so"
    /// Appends the line (never overwrites an existing `sudo_local`). Only ever
    /// copied for the owner to paste; the app does not execute it.
    static let command = "sudo sh -c 'echo \"\(pamLine)\" >> \(pamFile)'"

    /// Fires only on text the backend wrote: the exact reason inside a backend
    /// approval's `reasons`, or the result/error of the `shell` tool. Text from any
    /// other tool (a fetched web page, a document, a note) or a model-chosen
    /// `reasons` argument on an ordinary call can never raise the sheet.
    static func isTriggered(by toolCall: ToolCall) -> Bool {
        if toolCall.isApprovalRequest, toolCall.approvalReasons.contains(triggerReason) {
            return true
        }
        guard toolCall.name == "shell" else { return false }
        for text in [toolCall.result, toolCall.error] {
            if let text, text.contains(triggerReason) { return true }
        }
        return false
    }
}

// MARK: - Seams

@MainActor
protocol ClipboardWriting: AnyObject {
    func copy(_ text: String)
}

/// Opens Terminal.app. Takes no command: nothing can be pre-typed or run.
@MainActor
protocol TerminalOpening: AnyObject {
    /// Whether Terminal was opened.
    func openTerminal() -> Bool
}

#if os(macOS)
@MainActor
final class SystemClipboard: ClipboardWriting {
    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

@MainActor
final class SystemTerminalOpener: TerminalOpening {
    func openTerminal() -> Bool {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
#endif

// MARK: - Model

@MainActor
final class SudoTouchIDSetupModel: ObservableObject {
    enum Status: Equatable {
        case ready
        case copiedAndOpenedTerminal
        case copiedTerminalUnavailable
    }

    @Published private(set) var status: Status = .ready
    private let clipboard: ClipboardWriting
    private let terminal: TerminalOpening

    init(clipboard: ClipboardWriting, terminal: TerminalOpening) {
        self.clipboard = clipboard
        self.terminal = terminal
    }

    var statusText: String {
        switch status {
        case .ready:
            return "Nothing runs until you paste the command into Terminal and press Return."
        case .copiedAndOpenedTerminal:
            return "Copied. In Terminal, paste the command, review it, then press Return."
        case .copiedTerminalUnavailable:
            return "Copied, but Terminal could not be opened. Open it yourself, paste, review, then press Return."
        }
    }

    func copyCommandAndOpenTerminal() {
        clipboard.copy(SudoTouchIDSetup.command)
        status = terminal.openTerminal() ? .copiedAndOpenedTerminal : .copiedTerminalUnavailable
    }
}

// MARK: - One-time prompt policy

/// The sheet shows at most once per launch, and never again after "Don't show again".
@MainActor
final class SudoSetupPromptPolicy {
    static let dontShowAgainKey = "sudoTouchIDSetupDontShowAgain"

    private let defaults: UserDefaults
    private var shownThisLaunch = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// True once, for the first call that reports the missing setup.
    func shouldPresent(for toolCall: ToolCall) -> Bool {
        guard SudoTouchIDSetup.isTriggered(by: toolCall) else { return false }
        guard !shownThisLaunch, !defaults.bool(forKey: Self.dontShowAgainKey) else { return false }
        shownThisLaunch = true
        return true
    }

    func dontShowAgain() {
        defaults.set(true, forKey: Self.dontShowAgainKey)
    }
}

// MARK: - View

#if os(macOS)
struct SudoTouchIDSetupSheet: View {
    @StateObject private var model: SudoTouchIDSetupModel
    let onDismiss: () -> Void
    let onDontShowAgain: () -> Void

    init(onDismiss: @escaping () -> Void, onDontShowAgain: @escaping () -> Void) {
        _model = StateObject(
            wrappedValue: SudoTouchIDSetupModel(
                clipboard: SystemClipboard(), terminal: SystemTerminalOpener()))
        self.onDismiss = onDismiss
        self.onDontShowAgain = onDontShowAgain
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
            HStack(spacing: ThemeConstants.spacingS) {
                Image(systemName: "touchid")
                    .font(.title2)
                    .foregroundColor(.primaryBlue)
                Text("Set up Touch ID for sudo")
                    .font(.headline)
                    .foregroundColor(.textPrimary)
            }

            Text("The agent asked to run a command with sudo, but Touch ID for sudo is not set up on this Mac, so it was refused. You can set it up once.")
                .font(.callout)
                .foregroundColor(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Put this line in \(SudoTouchIDSetup.pamFile):")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.textSecondary)
                codeBox(SudoTouchIDSetup.pamLine)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("This command adds it (it never overwrites the file):")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.textSecondary)
                codeBox(SudoTouchIDSetup.command)
            }

            Text("AI Agent never edits /etc and never runs this for you. The button copies the command and opens Terminal. Paste it there, read it, and press Return yourself.")
                .font(.caption)
                .foregroundColor(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(model.statusText)
                .font(.caption)
                .foregroundColor(model.status == .ready ? .textTertiary : .textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("sudoSetup.status")

            HStack {
                Button("Don't show again") {
                    onDontShowAgain()
                    onDismiss()
                }
                .buttonStyle(.plain)
                .foregroundColor(.textTertiary)
                Spacer()
                Button("Not now") { onDismiss() }
                Button("Copy command and open Terminal") { model.copyCommandAndOpenTerminal() }
                    .accessibilityIdentifier("sudoSetup.copyAndOpen")
            }
        }
        .padding(ThemeConstants.spacingL)
        .frame(width: 420)
    }

    private func codeBox(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }
}
#endif
