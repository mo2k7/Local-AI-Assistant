#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 10 fix round 1 (review findings + Ruling 55). Fakes only: nothing here
// posts a real event, moves the cursor, shows a window or runs an app. The two
// run_shell tests run real, short-lived shell commands in a temp folder.

/// US-ANSI layout for tests only; the executor never falls back to it.
struct USTestLayout: KeyboardLayoutProviding {
    static let table: [Character: KeyStroke] = {
        var t: [Character: KeyStroke] = [:]
        let plain: [Character: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "`": 50,
        ]
        for (c, k) in plain { t[c] = KeyStroke(keyCode: k, shift: false) }
        let shifted: [Character: CGKeyCode] = [
            "!": 18, "@": 19, "#": 20, "$": 21, "^": 22, "%": 23, "+": 24, "(": 25, "&": 26, "_": 27, "*": 28,
            ")": 29, "}": 30, "{": 33, "\"": 39, ":": 41, "|": 42, "<": 43, "?": 44, ">": 47, "~": 50,
        ]
        for (c, k) in shifted { t[c] = KeyStroke(keyCode: k, shift: true) }
        return t
    }()
    func keyStroke(for character: Character, modifiers: CGEventFlags) async -> KeyStroke? { Self.table[character] }
}

/// AZERTY: the "a" key sits where US has "q" (key code 12); no "`" key.
struct AZERTYTestLayout: KeyboardLayoutProviding {
    func keyStroke(for character: Character, modifiers: CGEventFlags) async -> KeyStroke? {
        switch character {
        case "a": KeyStroke(keyCode: 12, shift: false)
        case "q": KeyStroke(keyCode: 0, shift: false)
        case "z": KeyStroke(keyCode: 13, shift: false)
        default: nil
        }
    }
}

private func keyDowns(_ p: RecordingPoster) -> [CGEvent] { p.events.filter { $0.type == .keyDown } }

/// Tests may construct the overlay-only token.

// MARK: I1 — event typing verifies focus; select-all via AX

@Test @MainActor func eventTypingRefusesWhenFocusDidNotMove() async throws {
    let scene = FakeScene()
    scene.ax.settable = []                 // no AX text writes: events path
    scene.ax.focusFollowsSet = false       // the app ignores the focus request
    scene.ax.focused = scene.button
    let r = await scene.executor().perform(
        act(["type": "type_text", "element_id": scene.id("Name"), "text": "abc", "mode": "insert"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("could not focus the target field"))
    #expect(scene.poster.events.isEmpty)
}

@Test @MainActor func replaceAllUsesAXSelectionNotCmdA() async throws {
    let scene = FakeScene()
    scene.ax.settable = [kAXSelectedTextRangeAttribute]   // value not settable: type over a full AX selection
    scene.ax.copies[kAXValueAttribute] = "Hello world" as NSString
    let r = await scene.executor().perform(
        act(["type": "type_text", "element_id": scene.id("Name"), "text": "New", "mode": "replace_all"]), registry: scene.registry)
    #expect(ok(r), "\(r)")
    #expect(scene.ax.calls.contains("set:\(kAXSelectedTextRangeAttribute)"))
    // No cmd+A (key code 0 with command) was ever posted.
    #expect(!keyDowns(scene.poster).contains { $0.getIntegerValueField(.keyboardEventKeycode) == 0 && $0.flags.contains(.maskCommand) })
    #expect(!scene.poster.events.isEmpty)

    // A secure field can't be measured without reading it: refused, nothing typed.
    let s2 = FakeScene()
    s2.ax.settable = [kAXSelectedTextRangeAttribute]
    let r2 = await s2.executor().perform(
        act(["type": "type_text", "element_id": s2.id("Password"), "text": "pw", "mode": "replace_all"]), registry: s2.registry)
    #expect(!ok(r2))
    #expect(s2.poster.events.isEmpty)
    #expect(!s2.ax.calls.contains { $0.hasPrefix("copy:") })
}

// MARK: I3 — keys never reach our own app

@Test @MainActor func keyRefusedWhileOurWindowIsKey() async throws {
    for action: [String: Any] in [
        ["type": "key", "combo": "return"],
        ["type": "type_text", "text": "x"],
    ] {
        let scene = FakeScene()
        scene.ax.settable = []
        var ex = scene.executor()
        ex.ourWindowIsKey = { true }
        let r = await ex.perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(scene.poster.events.isEmpty, "\(action)")
    }
    // The system-wide focus is in our app: refused too.
    let scene = FakeScene()
    var ex = scene.executor()
    scene.ax.pidFor = { el in CFEqual(el, scene.ax.focused) ? 1 : 4242 }   // ownPid = 1
    let r = await ex.perform(act(["type": "key", "combo": "cmd+a"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)
    _ = ex
}

// MARK: I4 — focused typing anchored to the perceived focus

@Test @MainActor func typingRefusedWhenFocusMovedSincePerceive() async throws {
    // At perceive time "Name" had focus; now the focus is on the button.
    var scene = FakeScene()
    scene.ax.focused = scene.button
    var r = await scene.executor().perform(act(["type": "type_text", "text": "hi"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(scene.nothingExecuted)

    // Same element still focused but it changed (label differs now).
    scene = FakeScene()
    scene.tree.update(scene.field) { $0.attrs[kAXTitleAttribute] = "Search" as NSString }
    r = await scene.executor().perform(act(["type": "type_text", "text": "hi"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))

    // The perceived focus is a password field: no anchor-less typing into it.
    scene = FakeScene()
    let window = scene.tree.add(role: "AXWindow", title: "W", frame: (100, 100, 600, 400), children: [scene.secure])
    scene.tree.update(scene.secure) { $0.attrs[kAXFocusedAttribute] = kCFBooleanTrue }
    _ = AXElementMapBuilder.build(window: window, menuBar: nil, registry: scene.registry, reader: scene.tree)
    scene.registry.perceivedPid = 4242
    scene.ax.focused = scene.secure
    r = await scene.executor().perform(act(["type": "type_text", "text": "hi"], perceiveId: scene.registry.epoch),
                                       registry: scene.registry)
    #expect(!ok(r))

    // Unchanged focus: typing goes ahead.
    scene = FakeScene()
    r = await scene.executor().perform(act(["type": "type_text", "text": "hi"]), registry: scene.registry)
    #expect(ok(r), "\(r)")
}

// MARK: I5 — the perceived app must still be the target

@Test @MainActor func inputRefusedWhenAnotherAppCameForward() async throws {
    for action: [String: Any] in [
        ["type": "key", "combo": "return"],
        ["type": "click", "x": 600, "y": 600],
        ["type": "scroll", "x": 600, "y": 600, "direction": "down"],
        ["type": "type_text", "text": "hi"],
        ["type": "type_text", "element_id": 3, "text": "hi"],
    ] {
        let scene = FakeScene()
        var ex = scene.executor()
        ex.targetPid = { 5555 }             // a different app is now in front
        let r = await ex.perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(!flag(r, "found", absent: true), "\(action)")
        #expect(scene.nothingExecuted, "\(action)")
    }
}

// MARK: I6 — layout-aware keys, R39 vocabulary

@Test @MainActor func azertyCmdAMapsToLayoutA() async throws {
    let scene = FakeScene()
    var ex = scene.executor()
    ex.keyboard = AZERTYTestLayout()
    var r = await ex.perform(act(["type": "key", "combo": "cmd+a"]), registry: scene.registry)
    #expect(ok(r), "\(r)")
    let down = try #require(keyDowns(scene.poster).first)
    #expect(down.getIntegerValueField(.keyboardEventKeycode) == 12)
    #expect(down.flags.contains(.maskCommand))

    // A printable key the layout can't produce: refused, never a US code.
    let s2 = FakeScene()
    ex = s2.executor()
    ex.keyboard = AZERTYTestLayout()
    r = await ex.perform(act(["type": "key", "combo": "cmd+`"]), registry: s2.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("key not available on this keyboard layout"))
    #expect(s2.poster.events.isEmpty)

    // Named keys keep their fixed codes on any layout.
    let s3 = FakeScene()
    ex = s3.executor()
    ex.keyboard = AZERTYTestLayout()
    r = await ex.perform(act(["type": "key", "combo": "return"]), registry: s3.registry)
    #expect(ok(r))
    #expect(keyDowns(s3.poster).first?.getIntegerValueField(.keyboardEventKeycode) == 36)
}

@Test func keyVocabularyMatchesR39() throws {
    // tests/fixtures/computer_use/key_vocabulary.json is R39's list (task-3-report.md),
    // shared with the Python side.
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/computer_use/key_vocabulary.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let modifiers = try #require(doc["modifiers"] as? [String])
    let named = try #require(doc["named_keys"] as? [String])
    let characters = try #require(doc["character_keys"] as? [String])
    #expect(KeyVocabulary.modifiers == modifiers)
    #expect(KeyVocabulary.keyNames == named + characters)
    for name in named + characters { #expect(KeyVocabulary.parse("cmd+\(name)") != nil, "\(name)") }
    for bad in ["numpad_enter", "keypadenter", "ret", "linefeed", "f21", "é", "enter", "esc", "backspace"] {
        #expect(KeyVocabulary.parse(bad) == nil, "\(bad)")
    }
}

// MARK: I7 — run_shell approval latch, process group

@Test @MainActor func runShellRefusedWithoutLatch() async throws {
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "run_shell", "command": "ls"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.system.all.isEmpty)
    // An approval for a different command doesn't count.
    approveThroughOverlay(scene.latch, "ls -la", scope: .task)
    let r2 = await scene.executor().perform(act(["type": "run_shell", "command": "ls"]), registry: scene.registry)
    #expect(!ok(r2))
    #expect(scene.system.all.isEmpty)
}

@Test @MainActor func runShellOnceLatchIsConsumed() async throws {
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, "echo hi", scope: .once)
    let first = await scene.executor().perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
    #expect(ok(first))
    let second = await scene.executor().perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
    #expect(!ok(second))
    #expect(scene.system.all == ["shell:echo hi"])
}

@Test @MainActor func runShellTaskLatchClearedOnStop() async throws {
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, "echo hi", scope: .task)
    for _ in 0..<2 {
        let r = await scene.executor().perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
        #expect(ok(r))
    }
    scene.latch.clearAll()      // T13: session end, Stop, kill switch
    let r = await scene.executor().perform(act(["type": "run_shell", "command": "echo hi"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.system.all.count == 2)
}

@Test func runShellTimeoutKillsProcessGroup() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellGroup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let pidFile = dir.appendingPathComponent("child.pid").path
    // A grandchild sleep that would outlive a plain kill of the shell.
    let result = await ShellRunner.run("sleep 30 & echo $! > '\(pidFile)'; wait", timeout: 0.5, graceSeconds: 0.5)
    #expect(result != nil)                                     // timed out: reported as a failure
    let text = try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    let child = try #require(pid_t(text))
    var gone = false
    for _ in 0..<40 {
        if kill(child, 0) != 0 && errno == ESRCH { gone = true; break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    #expect(gone, "child \(child) survived the process-group kill")
}

@Test func runShellCancellationKillsProcessGroup() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellCancel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let pidFile = dir.appendingPathComponent("child.pid").path
    let task = Task { await ShellRunner.run("sleep 30 & echo $! > '\(pidFile)'; wait", timeout: 60, graceSeconds: 0.5) }
    var text = ""
    for _ in 0..<40 where text.isEmpty {
        try await Task.sleep(nanoseconds: 50_000_000)
        text = ((try? String(contentsOfFile: pidFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    task.cancel()
    let result = await task.value
    #expect(result != nil)
    let child = try #require(pid_t(text))
    var gone = false
    for _ in 0..<40 {
        if kill(child, 0) != 0 && errno == ESRCH { gone = true; break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    #expect(gone)
}

// MARK: I8 — off main, cancellable, capped

@Test @MainActor func performDoesNotRunOnMainActor() async throws {
    let scene = FakeScene()
    _ = await scene.executor().perform(act(["type": "click", "element_id": scene.id("Save")]), registry: scene.registry)
    #expect(!scene.ax.onMainThread.isEmpty)
    #expect(!scene.ax.onMainThread.contains(true))
}

final class CancellingPoster: EventPosting, @unchecked Sendable {
    private(set) var count = 0
    func post(_ event: CGEvent) {
        count += 1
        if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
    }
}

@Test @MainActor func typingStopsOnCancellation() async throws {
    let scene = FakeScene()
    scene.ax.settable = []
    var ex = scene.executor()
    let poster = CancellingPoster()
    ex.events = poster
    let text = String(repeating: "abcdefghij", count: 50)    // 25 chunks of 20 units
    let registry = scene.registry
    let id = scene.id("Name")
    let succeeded = await Task.detached {
        ok(await ex.perform(act(["type": "type_text", "element_id": id, "text": text]), registry: registry))
    }.value
    #expect(!succeeded)
    #expect(poster.count < 10, "typed \(poster.count) events after cancellation")
}

@Test @MainActor func overlongTextRejected() async throws {
    let scene = FakeScene()
    let tooLong = String(repeating: "x", count: ActRequest.maxTextUTF16 + 1)
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": tooLong]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.nothingExecuted)
    #expect(ActRequest.maxTextUTF16 == 10_000)
}

// MARK: I9 — our title bar counts as ours

@Test @MainActor func pointOnOurTitleBarIsRefused() throws {
    // Never ordered in (so never visible or clickable for the owner); its
    // view hierarchy is enough for the hit test.
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)   // title bar outside the content view
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.hasShadow = false
    window.collectionBehavior = [.transient, .ignoresCycle]
    defer { window.orderOut(nil); window.close() }
    let primaryHeight = try #require(NSScreen.screens.first).frame.height
    // Global top-left point a few points below the top edge: the title bar.
    let title = CGPoint(x: 400, y: primaryHeight - window.frame.maxY + 5)
    #expect(OwnWindows.interactive(at: title, windows: [window], requireVisible: false))
    let outside = CGPoint(x: 100, y: primaryHeight - window.frame.maxY + 5)
    #expect(!OwnWindows.interactive(at: outside, windows: [window], requireVisible: false))

    // A borderless click-through panel (like the overlay) is NOT interactive
    // outside its controls, even though it covers the point.
    let panel = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.alphaValue = 0
    panel.contentView = PassThroughView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    defer { panel.orderOut(nil); panel.close() }
    let middle = CGPoint(x: 400, y: primaryHeight - panel.frame.midY)
    #expect(!OwnWindows.interactive(at: middle, windows: [panel], requireVisible: false))
}

final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: Minor

@Test @MainActor func setValueRefusesSecureTargets() async throws {
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "set_value", "element_id": scene.id("Password"), "text": "x"]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.nothingExecuted)
}

@Test @MainActor func focusWindowFailsWhenRaiseAndMainBothFail() async throws {
    let scene = FakeScene()
    let win = scene.tree.add(role: "AXWindow", title: "Inbox", frame: (0, 0, 100, 100))
    scene.ax.windowsList = [win]
    scene.ax.result = .failure
    var ex = scene.executor()
    ex.findApp = { _ in 4242 }
    let r = await ex.perform(act(["type": "focus_window", "name": "Mail", "title": "Inbox"]), registry: scene.registry)
    #expect(!ok(r))
}

@Test @MainActor func openAppRefusesOurOwnBundle() async throws {
    #expect(!LiveActionExecutor.isAllowedAppURL(Bundle.main.bundleURL, ownBundleURL: Bundle.main.bundleURL,
                                                ownBundleID: "x", bundleID: "y"))
    #expect(!LiveActionExecutor.isAllowedAppURL(URL(fileURLWithPath: "/Applications/Other.app"),
                                                ownBundleURL: Bundle.main.bundleURL,
                                                ownBundleID: "com.aiagent.app", bundleID: "com.aiagent.app"))
    #expect(LiveActionExecutor.isAllowedAppURL(URL(fileURLWithPath: "/Applications/Notes.app"),
                                               ownBundleURL: Bundle.main.bundleURL,
                                               ownBundleID: "com.aiagent.app", bundleID: "com.apple.Notes"))
}

@Test func openAppResolvesOneSubfolderLevel() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("OpenAppNested-\(UUID().uuidString)")
    let apps = root.appendingPathComponent("Applications")
    defer { try? fm.removeItem(at: root) }
    func makeApp(_ dir: URL, file: String, name: String) throws -> URL {
        let app = dir.appendingPathComponent("\(file).app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try (["CFBundleName": name, "CFBundleIdentifier": "test.\(file)"] as NSDictionary)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
    let suite = apps.appendingPathComponent("Adobe Photoshop 2026")
    _ = try makeApp(suite, file: "Adobe Photoshop 2026", name: "Adobe Photoshop 2026")
    let deep = suite.appendingPathComponent("Extras")
    _ = try makeApp(deep, file: "Deep", name: "Deep")
    let outside = root.appendingPathComponent("Elsewhere")
    let evil = try makeApp(outside, file: "Evil", name: "Evil")
    let sneakyDir = apps.appendingPathComponent("Sneaky")
    try fm.createDirectory(at: sneakyDir, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: sneakyDir.appendingPathComponent("Evil.app"), withDestinationURL: evil)
    let linkedFolder = apps.appendingPathComponent("Linked")
    try fm.createSymbolicLink(at: linkedFolder, withDestinationURL: outside)

    func resolve(_ name: String) -> URL? {
        LiveActionExecutor.resolveApp(named: name, in: [apps], nestedIn: [apps], bundleLookup: { _ in nil })
    }
    #expect(resolve("Adobe Photoshop 2026")?.lastPathComponent == "Adobe Photoshop 2026.app")
    #expect(resolve("Deep") == nil)           // two levels down
    #expect(resolve("Evil") == nil)           // symlinked app / symlinked folder escape the root
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Cryptexes/App/System/Applications/Safari.app")))
func openAppResolvesSystemSafariWithoutLaunching() throws {
    // Filesystem lookup only: no LaunchServices request and no app is opened.
    // Modern macOS exposes /Applications/Safari.app as a symlink to this bundle.
    let expected = URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications/Safari.app")
        .resolvingSymlinksInPath()
    let resolved = LiveActionExecutor.resolveApp(
        named: "Safari", in: LiveActionExecutor.appDirectories,
        nestedIn: LiveActionExecutor.nestedAppRoots, bundleLookup: { _ in nil })
    #expect(resolved == expected)
    #expect(resolved.flatMap { Bundle(url: $0)?.bundleIdentifier } == "com.apple.Safari")
}
#endif
