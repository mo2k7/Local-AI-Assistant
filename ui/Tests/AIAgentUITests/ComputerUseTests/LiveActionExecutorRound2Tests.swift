#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 10 fix round 2 (X1–X8, Ruling 68, minors). Fakes only, except the two
// shell tests, which run short real commands writing into a temp folder.

private func keyDowns(_ events: [CGEvent]) -> [CGEvent] { events.filter { $0.type == .keyDown } }

// MARK: X1 — type-at-x/y is anchored

@Test @MainActor func typeAtPointRefusesWhenFocusLandsOnSecureOrUnmappedField() async throws {
    let point = CGPoint(x: 300, y: 312)            // inside "Name" (200, 300, 200, 24)

    // The click moves the focus to the password field: refused, nothing typed.
    var scene = FakeScene()
    scene.ax.settable = []
    let secure = scene.secure!
    scene.poster.onPost = { [ax = scene.ax] e in if e.type == .leftMouseUp { ax.focused = secure } }
    scene.ax.elementAtPoint = secure
    var r = await scene.executor().perform(act(["type": "type_text", "x": point.x, "y": point.y, "text": "pw"]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(errorText(r).contains("clicked, but nothing was typed"))
    #expect(keyDowns(scene.poster.events).isEmpty)

    // Race: the focus stays on the old element (the button) after the click.
    scene = FakeScene()
    scene.ax.settable = []
    scene.ax.focused = scene.button
    scene.ax.elementAtPoint = scene.field
    r = await scene.executor().perform(act(["type": "type_text", "x": point.x, "y": point.y, "text": "hi"]),
                                       registry: scene.registry)
    #expect(!ok(r))
    #expect(keyDowns(scene.poster.events).isEmpty)

    // The element now at the point no longer matches what the map listed there:
    // refused BEFORE clicking.
    scene = FakeScene()
    scene.tree.update(scene.field) { $0.attrs[kAXTitleAttribute] = "Card number" as NSString }
    r = await scene.executor().perform(act(["type": "type_text", "x": point.x, "y": point.y, "text": "hi"]),
                                       registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)        // not even the click

    // Focus lands on the mapped field under the point: typing goes ahead.
    scene = FakeScene()
    scene.ax.settable = []
    scene.ax.focused = scene.button
    let field = scene.field!
    scene.poster.onPost = { [ax = scene.ax] e in if e.type == .leftMouseUp { ax.focused = field } }
    scene.ax.elementAtPoint = field
    r = await scene.executor().perform(act(["type": "type_text", "x": point.x, "y": point.y, "text": "hi"]),
                                       registry: scene.registry)
    #expect(ok(r), "\(r)")
    #expect(!keyDowns(scene.poster.events).isEmpty)
}

// MARK: X2 — shell latch: bytes, capability token

@Test func shellLatchComparesBytesNotCanonicalForms() {
    let latch = ShellApprovalLatch()
    let nfc = "echo caf\u{E9}"            // é precomposed
    let nfd = "echo cafe\u{301}"          // e + combining acute: == nfc as Swift Strings
    #expect(nfc == nfd)
    #expect(latch.approve(nfc, scope: .task, token: testToken))
    #expect(!latch.consume(nfd))
    #expect(latch.consume(nfc))
}

@Test func shellLatchApproveOnlyCalledFromOverlay() throws {
    // Only the overlay model (13b-2) may construct the token; tests may too.
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()      // …/ui
        .appendingPathComponent("AIAgentUI")
    let allowed = "Views/ComputerUse/Live/LiveOverlayModel.swift"
    let needle = "OverlayApprovalToken(onlyTheLiveOverlayModelMayCreateThis:"
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var offenders: [String] = []
    var scanned = 0
    for case let url as URL in files where url.pathExtension == "swift" {
        scanned += 1
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
        if text.contains(needle), rel != allowed { offenders.append(rel) }
    }
    #expect(scanned > 50, "scanned only \(scanned) files under \(root.path)")
    #expect(offenders.isEmpty, "token constructed outside the overlay model: \(offenders)")
}

// MARK: Ruling 68 — no NUL / C0 / DEL in shell commands

@Test @MainActor func runShellRejectsNulAndControls() async throws {
    for bad in ["ls\u{0}rm -rf ~", "echo \u{1B}[2J", "ls\u{7F}", "ls\u{8}", "a\rb"] {
        #expect(!ShellApprovalLatch.isAcceptableCommand(bad), "\(bad.debugDescription)")
        let latch = ShellApprovalLatch()
        #expect(!latch.approve(bad, scope: .task, token: testToken))
        #expect(!latch.consume(bad))
        let scene = FakeScene()
        let r = await scene.executor().perform(act(["type": "run_shell", "command": bad]), registry: scene.registry)
        #expect(!ok(r))
        #expect(scene.system.all.isEmpty)
        let err = await ShellRunner.run(bad, timeout: 5)
        #expect(err != nil)
    }
    for good in ["ls -la", "printf 'a\\tb'\necho done", "echo\tx"] {
        #expect(ShellApprovalLatch.isAcceptableCommand(good), "\(good.debugDescription)")
    }
}

// MARK: Ruling 77 — no C1 / line-separator / format / bidi / invisible characters

@Test(arguments: [
    0x80, 0x85, 0x9F,                                   // C1 controls
    0x2028, 0x2029,                                     // line / paragraph separator
    0x202A, 0x202B, 0x202C, 0x202D, 0x202E,             // bidi embeddings / overrides
    0x2066, 0x2067, 0x2068, 0x2069,                     // bidi isolates
    0x200B, 0x200C, 0x200D, 0x200E, 0x200F,             // zero-width, LRM/RLM
    0x2060, 0x2061, 0x2062, 0x2063, 0x2064,             // word joiner, invisible operators
    0xFEFF, 0x00AD,                                     // BOM / ZWNBSP, soft hyphen
    0xE0001, 0xE0041, 0xE007F,                          // tag characters
    0x034F,                                             // combining grapheme joiner
    0xFE00, 0xFE0F, 0xE0100, 0xE01EF,                   // variation selectors
] as [UInt32])
@MainActor func runShellRejectsFormatAndBidiCharacters(_ value: UInt32) async throws {
    let scalar = try #require(Unicode.Scalar(value))
    let command = "ls" + String(Character(scalar)) + " -la"
    #expect(!ShellApprovalLatch.isAcceptableCommand(command), "U+\(String(value, radix: 16))")
    let latch = ShellApprovalLatch()
    #expect(!latch.approve(command, scope: .task, token: testToken))
    #expect(!latch.consume(command))
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "run_shell", "command": command]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.system.all.isEmpty)
    let err = await ShellRunner.run(command, timeout: 5)
    #expect(err != nil)
}

// MARK: Ruling 78 — default-ignorable, unassigned, private-use, Mongolian FVS

@Test(arguments: [
    0x180B, 0x180C, 0x180D, 0x180E, 0x180F,     // Mongolian free variation selectors / vowel separator
    0x115F, 0x1160, 0x3164, 0xFFA0,             // Hangul fillers (default-ignorable, not Cf)
    0x17B4, 0x17B5,                             // Khmer inherent vowels (default-ignorable)
    0xE000, 0xF8FF, 0xF0000, 0x10FFFD,          // private use
    0x0378, 0x0FFFF, 0x2FFFE, 0xE0080,          // unassigned
] as [UInt32])
@MainActor func runShellRejectsDefaultIgnorableAndUnassigned(_ value: UInt32) async throws {
    let scalar = try #require(Unicode.Scalar(value))
    let command = "ls" + String(Character(scalar)) + " -la"
    #expect(!ShellApprovalLatch.isAcceptableCommand(command), "U+\(String(value, radix: 16))")
    let latch = ShellApprovalLatch()
    #expect(!latch.approve(command, scope: .task, token: testToken))
    #expect(!latch.consume(command))
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "run_shell", "command": command]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.system.all.isEmpty)
    #expect(await ShellRunner.run(command, timeout: 5) != nil)
}

@Test func runShellAllowsNonEnglishFilenames() {
    for good in ["ls ~/تقارير", "cat ملف.txt", "open résumé.pdf", "ls ~/Documents/日本語", "cp Ünïcödé.txt ~/",
                 "ls ~/Документы", "echo 한국어", "ls ~/שלום", "touch ñandú.md"] {
        #expect(ShellApprovalLatch.isAcceptableCommand(good), "\(good)")
    }
}

@Test func ordinaryUnicodeCommandsStillAllowed() {
    for good in ["echo café", "ls ~/Документы", "echo 日本語", "printf '%s\\n' ✓"] {
        #expect(ShellApprovalLatch.isAcceptableCommand(good), "\(good)")
    }
}

// MARK: X3 — no inherited file descriptors

@Test func runShellDoesNotInheritAppFileDescriptors() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellFD-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appendingPathComponent("fds.txt").path
    // No O_CLOEXEC on purpose, and moved to a high number so it can't collide
    // with the descriptor `ls` opens for /dev/fd itself.
    let opened = open("/dev/null", O_RDONLY)
    let leaked = fcntl(opened, F_DUPFD, 200)
    close(opened)
    #expect(leaked >= 200)
    defer { close(leaked) }
    let err = await ShellRunner.run("ls /dev/fd > '\(out)'", timeout: 10)
    #expect(err == nil, "\(err ?? "")")
    let listed = try String(contentsOfFile: out, encoding: .utf8)
        .split(whereSeparator: \.isNewline).compactMap { Int32($0) }
    #expect(!listed.isEmpty)
    #expect(!listed.contains(leaked), "child inherited fd \(leaked): \(listed)")
}

// MARK: X4/X5 — layout after activation, with the combo's modifiers

final class ActivationLog: @unchecked Sendable {
    private let lock = NSLock()
    private var activated = false
    private var layoutCalls: [(afterActivation: Bool, modifiers: CGEventFlags)] = []
    func activate() { lock.lock(); activated = true; lock.unlock() }
    var isActivated: Bool { lock.lock(); defer { lock.unlock() }; return activated }
    func layoutCalled(_ m: CGEventFlags) { lock.lock(); layoutCalls.append((activated, m)); lock.unlock() }
    var calls: [(afterActivation: Bool, modifiers: CGEventFlags)] { lock.lock(); defer { lock.unlock() }; return layoutCalls }
}

struct LoggingLayout: KeyboardLayoutProviding {
    let log: ActivationLog
    func keyStroke(for character: Character, modifiers: CGEventFlags) async -> KeyStroke? {
        log.layoutCalled(modifiers)
        return USTestLayout.table[character]
    }
}

@Test @MainActor func keyLayoutResolvedAfterTargetActivation() async throws {
    let scene = FakeScene()
    let log = ActivationLog()
    var ex = scene.executor()
    ex.frontmostPid = { log.isActivated ? 4242 : 1111 }     // another app is in front at first
    ex.activate = { _ in log.activate(); return true }
    ex.keyboard = LoggingLayout(log: log)
    let r = await ex.perform(act(["type": "key", "combo": "cmd+a"]), registry: scene.registry)
    #expect(ok(r), "\(r)")
    #expect(!log.calls.isEmpty)
    let allAfterActivation = log.calls.allSatisfy { $0.afterActivation }
    #expect(allAfterActivation)
}

/// "Dvorak – QWERTY ⌘": without ⌘ the "c" character is on key 34, with ⌘ on key 8.
struct CommandLayerLayout: KeyboardLayoutProviding {
    func keyStroke(for character: Character, modifiers: CGEventFlags) async -> KeyStroke? {
        guard character == "c" else { return nil }
        return KeyStroke(keyCode: modifiers.contains(.maskCommand) ? 8 : 34, shift: false)
    }
}

@Test @MainActor func commandLayerLayoutMapsShortcutCorrectly() async throws {
    #expect(await SyntheticEvents.resolve("cmd+c", layout: CommandLayerLayout())?.keyCode == 8)
    #expect(await SyntheticEvents.resolve("c", layout: CommandLayerLayout())?.keyCode == 34)
    #expect(await SyntheticEvents.resolve("cmd+x", layout: CommandLayerLayout()) == nil)   // unmappable ⇒ refuse
}

@Test func keypadCodesAreNotPreferredForCharacters() {
    // "1" is on the main row (18) and the keypad (83): the main row wins.
    #expect(SystemKeyboardLayout.preferred([83, 18]) == 18)
    #expect(SystemKeyboardLayout.preferred([65]) == nil)           // keypad only: not a character key
    #expect(SystemKeyboardLayout.isKeypad(67))
    #expect(!SystemKeyboardLayout.isKeypad(47))
}

// MARK: X6 — per-chunk keyboard gate

@MainActor final class KeyAfterCalls {
    var calls = 0
    let limit: Int
    init(_ limit: Int) { self.limit = limit }
    func check() -> Bool { calls += 1; return calls > limit }
}

@Test @MainActor func typingStopsWhenOurWindowBecomesKeyMidway() async throws {
    let scene = FakeScene()
    scene.ax.settable = []
    var ex = scene.executor()
    let counter = KeyAfterCalls(3)             // our window becomes key after 3 chunks
    ex.ourWindowIsKeyNow = { counter.check() }
    let text = String(repeating: "abcdefghij", count: 20)          // 10 chunks of 20 units
    let r = await ex.perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": text]),
                             registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("focus left the target app"))
    let chunksPosted = scene.poster.events.filter { $0.type == .keyDown }.count
    #expect(chunksPosted < 10)
}

// MARK: X7 — cancelled drag never drops at the destination

final class CancelAfterPoster: EventPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CGEvent] = []
    let cancelAt: Int
    init(cancelAt: Int) { self.cancelAt = cancelAt }
    var events: [CGEvent] { lock.lock(); defer { lock.unlock() }; return recorded }
    func post(_ event: CGEvent) {
        lock.lock(); recorded.append(event.copy() ?? event); let n = recorded.count; lock.unlock()
        if n == cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
    }
}

@Test @MainActor func dragCancelledMidwayDoesNotDropAtDestination() async throws {
    let scene = FakeScene()
    var ex = scene.executor()
    let poster = CancelAfterPoster(cancelAt: 3)       // down, dragged, dragged → cancel
    ex.events = poster
    let registry = scene.registry
    let message = await Task.detached {
        errorText(await ex.perform(act(["type": "drag", "x": 100, "y": 200, "to_x": 600, "to_y": 200]), registry: registry))
    }.value
    #expect(message.contains("Stopped during drag"))
    let up = try #require(poster.events.last { $0.type == .leftMouseUp })
    #expect(up.location != CGPoint(x: 600, y: 200))
    let lastDragged = try #require(poster.events.last { $0.type == .leftMouseDragged })
    #expect(up.location == lastDragged.location)
}

// MARK: X8 — our menus/tooltips (CG window list) and the title bar

@Test func pointOnOurMenuWindowIsRefused() {
    let me: pid_t = 77, other: pid_t = 88
    let p = CGPoint(x: 400, y: 300)
    let menu = OwnWindows.CGWindowInfo(number: 5, ownerPid: me, bounds: CGRect(x: 380, y: 280, width: 200, height: 300), alpha: 1)
    let overlay = OwnWindows.CGWindowInfo(number: 9, ownerPid: me, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 1)
    let target = OwnWindows.CGWindowInfo(number: 3, ownerPid: other, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), alpha: 1)
    // Our menu on top: refused.
    #expect(OwnWindows.topWindowIsOurs(at: p, windows: [menu, target], ownPid: me, overlayWindowNumbers: [],
                                       overlayInteractive: false))
    // The overlay is on top but click-through here: the target below decides.
    #expect(!OwnWindows.topWindowIsOurs(at: p, windows: [overlay, target], ownPid: me, overlayWindowNumbers: [9],
                                        overlayInteractive: false))
    // The overlay's controls at that point: refused.
    #expect(OwnWindows.topWindowIsOurs(at: p, windows: [overlay, target], ownPid: me, overlayWindowNumbers: [9],
                                       overlayInteractive: true))
    // An unknown window of ours (not the overlay) covering the point: refused.
    #expect(OwnWindows.topWindowIsOurs(at: p, windows: [overlay, target], ownPid: me, overlayWindowNumbers: [],
                                       overlayInteractive: false))
    // Another app on top: not ours.
    #expect(!OwnWindows.topWindowIsOurs(at: p, windows: [target, menu], ownPid: me, overlayWindowNumbers: [],
                                        overlayInteractive: false))
}

// MARK: Minors

@Test @MainActor func performRefusesWhenAlreadyCancelled() async throws {
    let scene = FakeScene()
    let ex = scene.executor()
    let registry = scene.registry
    let id = scene.id("Save")
    let task = Task.detached { () -> Bool in
        withUnsafeCurrentTask { $0?.cancel() }
        return ok(await ex.perform(act(["type": "click", "element_id": id]), registry: registry))
    }
    let succeeded = await task.value
    #expect(!succeeded)
    #expect(scene.ax.calls.isEmpty)
}
#endif
