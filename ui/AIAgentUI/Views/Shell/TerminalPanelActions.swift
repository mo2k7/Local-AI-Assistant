//
//  TerminalPanelActions.swift
//  AIAgentUI
//
//  Redesign T06: what the command block's buttons do. None of them runs anything.
//
//  - Copy puts `ShellCopyText` on the pasteboard (plain text: no escape sequence or
//    control character, invisible/bidi characters shown as ⟨U+XXXX⟩). Never raw bytes.
//  - Open in Terminal (C23) opens Terminal.app ITSELF, with no document, path, argument or
//    environment, so it starts where the owner's own Terminal starts. It never hands an
//    agent-derived path to Terminal or any other app: the run's folder is agent-chosen and
//    agent-writable, and an interactive login shell started there would auto-run files the
//    shell sandbox protects (`.envrc` via direnv, `.git/config` hooks / `core.fsmonitor` via
//    git-aware prompts).
//    - It copies `cd -- '<path>'` for the owner to paste. A path holding `'` or `\` is
//      refused, so the quoted text has no escapes and means the same in bash, zsh and fish;
//      `$(…)`, backticks, `;`, globs and `!` stay inert inside the quotes. Control, bidi,
//      format and separator characters (newline included) are refused too.
//    - Only on click, and only for a folder inside the owner's home (never `/Volumes`,
//      `/net`, `/Network`, `/automount`), it checks off the main actor, with a 500 ms limit,
//      whether the folder or a parent up to home holds files a shell may auto-run
//      (existence only, never contents), and the toast names them. Otherwise the toast
//      gives the generic warning.
//  - Re-run is not wired: there is no re-run IPC (C8). The button ships disabled.
//    STUB(T06): Re-run needs `shell.rerun` — BACKEND.md R8. It must never spawn a process,
//    prime `ShellApprovalLatch` or call `ShellSession`.
//

import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Pasteboard

/// Where copied text goes (the general pasteboard in the app, a fake in tests).
@MainActor
protocol TerminalPasteboardWriting: AnyObject {
    func write(_ text: String)
}

@MainActor
final class TerminalGeneralPasteboard: TerminalPasteboardWriting {
    func write(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

@MainActor
enum TerminalPanelActions {
    /// Copy: the command as plain text.
    static func copyCommand(_ command: String, pasteboard: TerminalPasteboardWriting = TerminalGeneralPasteboard()) {
        pasteboard.write(ShellCopyText.sanitized(command))
    }

    /// Copy Output: the run's captured output, sanitized off the main actor (a huge output
    /// must not stall the UI), then put on the pasteboard here.
    static func copyOutput(of run: ShellRun, pasteboard: TerminalPasteboardWriting = TerminalGeneralPasteboard()) {
        let output = run.output
        Task {
            let text = await ShellCopyText.sanitizedOffMain(output)
            pasteboard.write(text)
        }
    }
}

// MARK: - The cd line

enum TerminalCdLine {
    /// `cd -- '<cwd>'`, or nil when the folder must not be offered: not absolute, or holding
    /// `'` or `\` (so no escaping is ever needed and every shell reads the quotes alike), any
    /// C0 / DEL / C1 control (newline and tab included), bidi control, format or
    /// line/paragraph separator character.
    static func make(cwd: String) -> String? {
        guard cwd.hasPrefix("/"), !cwd.contains("'"), !cwd.contains("\\"), !cwd.contains("\n"),
              ApprovalDisplayText.visible(cwd) == cwd else { return nil }
        for scalar in cwd.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value) { return nil }
            if scalar.properties.isBidiControl { return nil }
            switch scalar.properties.generalCategory {
            case .format, .lineSeparator, .paragraphSeparator, .control, .surrogate, .unassigned, .privateUse:
                return nil
            default:
                break
            }
        }
        return "cd -- '" + cwd + "'"
    }
}

// MARK: - Auto-run files

/// Answers "does this entry exist" without reading it. Injected so tests can spy.
protocol TerminalFileProbing: Sendable {
    func entryExists(atPath path: String) -> Bool
    /// The entry itself is a symlink (not followed).
    func isSymlink(atPath path: String) -> Bool
}

extension TerminalFileProbing {
    func isSymlink(atPath path: String) -> Bool { false }
}

/// `fileExists`, or a symlink entry (even a dangling one). Never opens or reads a file.
struct TerminalLiveFileProbe: TerminalFileProbing {
    func entryExists(atPath path: String) -> Bool {
        let manager = FileManager.default
        return manager.fileExists(atPath: path) || (try? manager.destinationOfSymbolicLink(atPath: path)) != nil
    }

    func isSymlink(atPath path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }
}

/// Files a shell or its integrations may run or load on `cd` (direnv, dotenv loaders,
/// git-aware prompts, version managers).
struct TerminalAutoRunFiles: Equatable, Sendable {
    /// Names found, in `TerminalAutoRun.names` order.
    let names: [String]
    /// Some were found in a folder above the run's folder.
    let inParentFolder: Bool
}

/// What the click-time check found.
enum TerminalAutoRunCheck: Equatable, Sendable {
    /// Checked the folder and its parents up to home: nothing found.
    case clear
    case found(TerminalAutoRunFiles)
    /// Not checked (outside home, a network or external volume) or the check ran out of time.
    case notChecked
}

enum TerminalAutoRun {
    static let names = [
        ".envrc", ".env", ".git", ".tool-versions", "mise.toml", ".mise.toml", ".nvmrc",
        ".node-version", ".python-version", ".ruby-version", ".direnv",
    ]
    /// Never probed: network and external mounts, where a lookup can hang or reach a server.
    static let neverProbedRoots = ["/net", "/Network", "/Volumes", "/automount"]
    static let defaultTimeout: Duration = .milliseconds(500)

    /// The folders to look in: `path` and each parent up to and including `home`. Empty when
    /// `path` is outside home, or either is under a never-probed root.
    static func foldersToProbe(path: String, home: String) -> [String] {
        let home = (home as NSString).standardizingPath
        var current = (path as NSString).standardizingPath
        guard home.hasPrefix("/"), home != "/", current.hasPrefix("/"),
              current == home || current.hasPrefix(home + "/") else { return [] }
        for root in neverProbedRoots where [home, current].contains(where: { $0 == root || $0.hasPrefix(root + "/") }) {
            return []
        }
        var folders: [String] = []
        while folders.count < 256 {
            folders.append(current)
            if current == home { break }
            let parent = (current as NSString).deletingLastPathComponent
            guard parent.count < current.count, parent == home || parent.hasPrefix(home + "/") else { break }
            current = parent
        }
        return folders
    }

    /// Existence checks in `foldersToProbe`, synchronously (call it off the main actor).
    static func scan(path: String, home: String, probe: TerminalFileProbing) -> TerminalAutoRunCheck {
        let folders = foldersToProbe(path: path, home: home)
        guard !folders.isEmpty else { return .notChecked }
        // A symlinked folder below home would make this look somewhere other than where `cd`
        // lands: don't claim anything (generic warning).
        if folders.dropLast().contains(where: probe.isSymlink(atPath:)) { return .notChecked }
        var found = Set<String>()
        var inParent = false
        for (index, folder) in folders.enumerated() {
            for name in names where probe.entryExists(atPath: (folder as NSString).appendingPathComponent(name)) {
                found.insert(name)
                if index > 0 { inParent = true }
            }
        }
        guard !found.isEmpty else { return .clear }
        return .found(TerminalAutoRunFiles(names: names.filter(found.contains), inParentFolder: inParent))
    }

    /// `scan` on a detached task, raced against `timeout`. A probe that hangs (or is slow)
    /// gives `.notChecked`; it is never awaited past the limit.
    static func check(
        path: String, home: String = NSHomeDirectory(),
        probe: TerminalFileProbing = TerminalLiveFileProbe(), timeout: Duration = defaultTimeout
    ) async -> TerminalAutoRunCheck {
        guard !foldersToProbe(path: path, home: home).isEmpty else { return .notChecked }
        return await withCheckedContinuation { (continuation: CheckedContinuation<TerminalAutoRunCheck, Never>) in
            let once = TerminalResumeOnce()
            Task.detached(priority: .userInitiated) {
                let result = scan(path: path, home: home, probe: probe)
                if once.claim() { continuation.resume(returning: result) }
            }
            Task.detached {
                try? await Task.sleep(for: timeout)
                if once.claim() { continuation.resume(returning: .notChecked) }
            }
        }
    }
}

/// Lets exactly one of two racing tasks resume a continuation.
private final class TerminalResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

// MARK: - Open in Terminal

#if os(macOS)
/// The one LaunchServices call the panel makes. It can open an application and nothing
/// else: there is no way to pass a document, folder or URL through it.
@MainActor
protocol TerminalWorkspaceOpening: AnyObject {
    func applicationURL(bundleIdentifier: String) -> URL?
    func openApplication(at applicationURL: URL, configuration: NSWorkspace.OpenConfiguration)
}

@MainActor
final class TerminalLiveWorkspace: TerminalWorkspaceOpening {
    func applicationURL(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    func openApplication(at applicationURL: URL, configuration: NSWorkspace.OpenConfiguration) {
        NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { _, _ in }
    }
}

@MainActor
enum TerminalOpenInTerminal {
    static let terminalBundleID = "com.apple.Terminal"

    enum Outcome: Equatable, Sendable {
        /// The `cd` line was copied and Terminal was asked to open.
        case copied(line: String, autoRun: TerminalAutoRunCheck)
        /// The folder can't be offered safely; nothing was checked, copied or opened.
        case refused
    }

    /// The owner clicked Open in Terminal: check for auto-run files (off the main actor, time
    /// limited, home only), copy `cd -- '<cwd>'`, then open Terminal.app with no path,
    /// argument or environment.
    static func perform(
        cwd: String,
        home: String = NSHomeDirectory(),
        probe: TerminalFileProbing = TerminalLiveFileProbe(),
        timeout: Duration = TerminalAutoRun.defaultTimeout,
        workspace: TerminalWorkspaceOpening = TerminalLiveWorkspace(),
        pasteboard: TerminalPasteboardWriting = TerminalGeneralPasteboard()
    ) async -> Outcome {
        guard let line = TerminalCdLine.make(cwd: cwd) else { return .refused }
        let autoRun = await TerminalAutoRun.check(path: cwd, home: home, probe: probe, timeout: timeout)
        pasteboard.write(line)
        if let terminal = workspace.applicationURL(bundleIdentifier: terminalBundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.promptsUserIfNeeded = false
            workspace.openApplication(at: terminal, configuration: configuration)
        }
        return .copied(line: line, autoRun: autoRun)
    }
}
#endif
