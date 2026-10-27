#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class RecordingWorkspace: TerminalWorkspaceOpening {
    struct Call {
        let url: URL
        let arguments: [String]
        let environment: [String: String]
    }

    var lookedUp: [String] = []
    var opened: [Call] = []
    let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)

    func applicationURL(bundleIdentifier: String) -> URL? {
        lookedUp.append(bundleIdentifier)
        return terminal
    }

    func openApplication(at applicationURL: URL, configuration: NSWorkspace.OpenConfiguration) {
        opened.append(Call(url: applicationURL, arguments: configuration.arguments,
                           environment: configuration.environment))
    }
}

@MainActor
private final class RecordingPasteboard: TerminalPasteboardWriting {
    var written: [String] = []
    func write(_ text: String) { written.append(text) }
}

/// Records every probed path and whether it ran on the main thread; answers from a set, or
/// from the real file system when `real` is true.
private final class SpyProbe: TerminalFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _paths: [String] = []
    private var _onMain: [Bool] = []
    let existing: Set<String>
    let real: Bool

    init(existing: Set<String> = [], real: Bool = false) {
        self.existing = existing
        self.real = real
    }

    var paths: [String] { lock.withLock { _paths } }
    var onMain: [Bool] { lock.withLock { _onMain } }

    func entryExists(atPath path: String) -> Bool {
        lock.withLock {
            _paths.append(path)
            _onMain.append(Thread.isMainThread)
        }
        return real ? TerminalLiveFileProbe().entryExists(atPath: path) : existing.contains(path)
    }
}

/// A probe that never answers until `open()` (or its fail-safe deadline): every lookup waits
/// on one gate. Nothing exists behind it.
private final class GatedProbe: TerminalFileProbing, @unchecked Sendable {
    private let condition = NSCondition()
    private var opened = false
    private let deadline: Date

    init(failSafe: TimeInterval) { deadline = Date().addingTimeInterval(failSafe) }

    var isOpen: Bool {
        condition.lock()
        defer { condition.unlock() }
        return opened
    }

    func open() {
        condition.lock()
        opened = true
        condition.broadcast()
        condition.unlock()
    }

    private func waitForGate() {
        condition.lock()
        while !opened, condition.wait(until: deadline) {}
        opened = true
        condition.unlock()
    }

    func entryExists(atPath path: String) -> Bool {
        waitForGate()
        return false
    }

    func isSymlink(atPath path: String) -> Bool {
        waitForGate()
        return false
    }
}

@Suite("T06 open in Terminal (C23)") @MainActor
struct TerminalOpenInTerminalTests {
    /// A temp "home" with nothing planted in it.
    private func makeHome() throws -> (base: URL, home: URL) {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("T06-\(UUID().uuidString)", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        return (base, home)
    }

    @Test func opensTerminalItselfWithNoPathAndCopiesExactlyTheQuotedLine() async throws {
        let (base, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: base) }
        let run = home.appendingPathComponent("Code/ledger", isDirectory: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let workspace = RecordingWorkspace()
        let pasteboard = RecordingPasteboard()
        let outcome = await TerminalOpenInTerminal.perform(
            cwd: run.path, home: home.path, workspace: workspace, pasteboard: pasteboard)
        #expect(outcome == .copied(line: "cd -- '" + run.path + "'", autoRun: .clear))
        #expect(pasteboard.written == ["cd -- '" + run.path + "'"])
        #expect(workspace.lookedUp == ["com.apple.Terminal"])
        // The only URL LaunchServices gets is Terminal.app's own: no folder, argument or environment.
        #expect(workspace.opened.count == 1)
        #expect(workspace.opened.first?.url == workspace.terminal)
        #expect(workspace.opened.first?.arguments.isEmpty == true)
        #expect(workspace.opened.first?.environment.isEmpty == true)
        #expect(TerminalPanelCopy.cdCopied(.clear) == "Copied the cd command. Careful: entering a folder can run files the agent left there.")
    }

    @Test func shellCharactersStayInsideTheQuotesAndNothingRuns() async throws {
        let (base, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: base) }
        let canary = base.appendingPathComponent("CANARY").path
        let paths = [
            "/Users/mo/x$(touch \(canary))", "/Users/mo/`touch \(canary)`", "/Users/mo/a;b|c&d",
            "/Users/mo/My Folder", "/Users/mo/*?[x]{a,b}", "/Users/mo/wow!!", "/Users/mo/$HOME \"q\"",
            "/Users/mo/-rf", "/", "/Users/mo/Résumé – 2026",
        ]
        for path in paths {
            let pasteboard = RecordingPasteboard()
            let workspace = RecordingWorkspace()
            #expect(TerminalCdLine.make(cwd: path) == "cd -- '" + path + "'")
            let outcome = await TerminalOpenInTerminal.perform(
                cwd: path, home: home.path, probe: SpyProbe(), workspace: workspace, pasteboard: pasteboard)
            #expect(outcome == .copied(line: "cd -- '" + path + "'", autoRun: .notChecked), "\(path)")
            #expect(pasteboard.written == ["cd -- '" + path + "'"])
            #expect(!(pasteboard.written.first ?? "").contains("'\\''"))
        }
        #expect(!FileManager.default.fileExists(atPath: canary))
    }

    @Test func aQuoteBackslashControlBidiOrInvisibleCharacterIsRefusedAndNothingHappens() async {
        let refused = [
            "/Users/mo/it's", "/Users/mo/back\\slash", "/Users/mo/a\\'b", "/Users/mo/x\nrm -rf ~",
            "/tmp/a\rb", "/tmp/a\tb", "/tmp/\u{1B}[31m", "/tmp/a\u{7F}", "/tmp/a\u{85}b", "/tmp/a\u{9B}b",
            "/tmp/\u{202E}gnp.exe", "/tmp/a\u{2066}b", "/tmp/a\u{200B}b", "/tmp/a\u{FEFF}b",
            "/tmp/a\u{2028}b", "/tmp/a\u{2029}b", "/tmp/a\0b", "relative/path", "", "~/Code",
        ]
        for cwd in refused {
            let workspace = RecordingWorkspace()
            let pasteboard = RecordingPasteboard()
            let probe = SpyProbe()
            #expect(TerminalCdLine.make(cwd: cwd) == nil, "\(cwd.debugDescription)")
            let outcome = await TerminalOpenInTerminal.perform(
                cwd: cwd, home: "/Users/mo", probe: probe, workspace: workspace, pasteboard: pasteboard)
            #expect(outcome == .refused)
            #expect(pasteboard.written.isEmpty)
            #expect(workspace.opened.isEmpty)
            #expect(probe.paths.isEmpty)
        }
    }

    @Test func autoRunFilesAreFoundInTheFolderAndItsParentsUpToHomeOffTheMainActor() async throws {
        let fm = FileManager.default
        let (base, home) = try makeHome()
        defer { try? fm.removeItem(at: base) }
        let project = home.appendingPathComponent("proj", isDirectory: true)
        let run = project.appendingPathComponent("sub/run", isDirectory: true)
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        try "export X=1\n".write(to: project.appendingPathComponent(".envrc"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: run.appendingPathComponent(".git"), withIntermediateDirectories: true)
        // A dangling symlink still counts (existence of the entry, never its contents).
        try fm.createSymbolicLink(atPath: run.appendingPathComponent(".env").path, withDestinationPath: "/nonexistent")
        // Above "home": never looked at.
        try "18\n".write(to: base.appendingPathComponent(".nvmrc"), atomically: true, encoding: .utf8)

        let probe = SpyProbe(real: true)
        let pasteboard = RecordingPasteboard()
        let outcome = await TerminalOpenInTerminal.perform(
            cwd: run.path, home: home.path, probe: probe, workspace: RecordingWorkspace(), pasteboard: pasteboard)
        let found = TerminalAutoRunFiles(names: [".envrc", ".env", ".git"], inParentFolder: true)
        #expect(outcome == .copied(line: "cd -- '" + run.path + "'", autoRun: .found(found)))
        #expect(pasteboard.written == ["cd -- '" + run.path + "'"])
        // Off the main actor, and never above home.
        #expect(!probe.onMain.isEmpty)
        #expect(probe.onMain.allSatisfy { !$0 })
        let homePath = (home.path as NSString).standardizingPath
        #expect(probe.paths.allSatisfy { ($0 as NSString).deletingLastPathComponent.hasPrefix(homePath) })
        #expect(!probe.paths.contains { $0.hasSuffix("/.nvmrc") && !$0.hasPrefix(homePath) })

        #expect(TerminalPanelCopy.cdCopied(.found(found)) == "Copied the cd command. Careful: this folder or one "
            + "above it has .envrc, .env and .git, which your shell may run when you cd into it.")
        let local = TerminalAutoRunFiles(names: [".envrc", ".git"], inParentFolder: false)
        #expect(TerminalPanelCopy.cdCopied(.found(local)) == "Copied the cd command. Careful: this folder has "
            + ".envrc and .git, which your shell may run when you cd into it.")
        #expect(TerminalPanelCopy.cdCopied(.notChecked)
            == "Copied the cd command. Careful: entering a folder can run files the agent left there.")
        #expect(TerminalPanelCopy.openHelp.contains("Entering a folder can run files the agent left there."))
    }

    @Test func nothingIsProbedOutsideHomeOrOnNetworkAndExternalVolumes() async {
        let cases: [(path: String, home: String)] = [
            ("/tmp/work", "/Users/mo"),                         // outside home
            ("/Users/other/work", "/Users/mo"),
            ("/Users/mo2/work", "/Users/mo"),                   // prefix but not inside
            ("/Volumes/Ext/Users/mo/work", "/Users/mo"),
            ("/Volumes/Ext/home/work", "/Volumes/Ext/home"),    // home itself on a volume
            ("/net/server/home/work", "/net/server/home"),
            ("/Network/Servers/x/work", "/Network/Servers/x"),
            ("/automount/home/work", "/automount/home"),
        ]
        for (path, home) in cases {
            let probe = SpyProbe()
            #expect(TerminalAutoRun.foldersToProbe(path: path, home: home).isEmpty, "\(path)")
            #expect(await TerminalAutoRun.check(path: path, home: home, probe: probe) == .notChecked, "\(path)")
            #expect(probe.paths.isEmpty, "\(path)")
        }
        // Inside home it walks up to home and stops there.
        #expect(TerminalAutoRun.foldersToProbe(path: "/Users/mo/a/b", home: "/Users/mo")
            == ["/Users/mo/a/b", "/Users/mo/a", "/Users/mo"])
        #expect(TerminalAutoRun.foldersToProbe(path: "/Users/mo/a/../../x", home: "/Users/mo").isEmpty)
    }

    /// The probe hangs until the test opens its gate, so the scan cannot finish before `check`
    /// returns. A `check` that waited for the probe could only return after the gate opened
    /// (its 30 s fail-safe) and would then say `.clear`. So `.notChecked` with the gate still
    /// shut proves the limit, not the probe, decided — without timing the scheduler, which
    /// under full-suite load can start the 50 ms timer seconds late. The wall limit is only a
    /// backstop well under the fail-safe.
    @Test func aSlowProbeTimesOutToTheGenericWarning() async {
        // The gate stays shut far longer than the 50 ms timeout: a check that waited for the probe
        // could only return at the 120 s fail-safe, so both checks below still catch it, and a
        // loaded machine (33 s once) can't.
        let probe = GatedProbe(failSafe: 120)
        let started = Date()
        let result = await TerminalAutoRun.check(path: "/Users/mo/a/b", home: "/Users/mo", probe: probe,
                                                 timeout: .milliseconds(50))
        let gateWasShut = !probe.isOpen
        probe.open()   // let the abandoned scan finish at once, so it holds no thread
        #expect(result == .notChecked)
        #expect(gateWasShut, "check returned only after the probe was let go")
        #expect(Date().timeIntervalSince(started) < 60)
    }

    @Test func drawingTheButtonNeverTouchesTheFileSystem() throws {
        let block = try TerminalPanelSecurityTests.code("TerminalCommandBlock.swift")
        for banned in ["TerminalAutoRun", "FileManager", "entryExists", ".task(id:"] {
            #expect(!block.contains(banned), "\(banned)")
        }
        let actions = try TerminalPanelSecurityTests.code("TerminalPanelActions.swift")
        for banned in ["contentsOfFile", "contents(atPath", "FileHandle", "Data(contentsOf", "String(contentsOf",
                       "contentsOfDirectory", "enumerator(", "'\\''"] {
            #expect(!actions.contains(banned), "\(banned)")
        }
        #expect(actions.contains("Task.detached"))
        #expect(TerminalAutoRun.names == [
            ".envrc", ".env", ".git", ".tool-versions", "mise.toml", ".mise.toml", ".nvmrc",
            ".node-version", ".python-version", ".ruby-version", ".direnv",
        ])
    }

@Suite("T06 auto-run probe and symlinks")
struct TerminalAutoRunSymlinkTests {
    @Test func aSymlinkedFolderBelowHomeIsNotProbed() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("T06home-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let real = home.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        let link = home.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: fm.temporaryDirectory)
        try "x".write(to: real.appendingPathComponent(".envrc"), atomically: true, encoding: .utf8)
        let probe = TerminalLiveFileProbe()
        #expect(TerminalAutoRun.scan(path: real.path, home: home.path, probe: probe) != .notChecked)
        #expect(TerminalAutoRun.scan(path: link.path, home: home.path, probe: probe) == .notChecked)
        #expect(TerminalAutoRun.scan(path: link.appendingPathComponent("x").path, home: home.path, probe: probe) == .notChecked)
    }

    @Test func noToastIsAnAllClear() {
        for check in [TerminalAutoRunCheck.clear, .notChecked] {
            #expect(TerminalPanelCopy.cdCopied(check).contains("Careful"))
        }
    }
}
}
#endif
