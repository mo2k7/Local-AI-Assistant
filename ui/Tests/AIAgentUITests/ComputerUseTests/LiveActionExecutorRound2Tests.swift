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

@Test @MainActor func shellLatchComparesBytesNotCanonicalForms() {
    let latch = ShellApprovalLatch()
    let nfc = "echo caf\u{E9}"            // é precomposed
    let nfd = "echo cafe\u{301}"          // e + combining acute: == nfc as Swift Strings
    #expect(nfc == nfd)
    #expect(approveThroughOverlay(latch, nfc, scope: .task))
    #expect(!latch.consume(nfd))
    #expect(latch.consume(nfc))
}

/// Z4: any way of making the token outside the two allowed files. Matched on
/// the raw text AND on a copy with `//` and `/* */` comments removed, so a
/// comment between the type name and `.init` can't hide it (and a `//` inside
/// a string literal can't hide the rest of its line).
func tokenScanViolations(_ text: String) -> [String] {
    let uncommented = text
        .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"//[^\n]*"#, with: " ", options: .regularExpression)
    return Array(Set(tokenScanViolationsIn(text) + tokenScanViolationsIn(uncommented))).sorted()
}

private func tokenScanViolationsIn(_ text: String) -> [String] {
    let compact = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    var found: [String] = []
    if compact.contains("onlyTheLiveOverlayModelMayCreateThis") { found.append("initializer label") }
    // Module-qualified forms (AIAgentApp.OverlayApprovalToken) count too (Ruling 94).
    if compact.range(of: #"extension\s+(\w+\s*\.\s*)?OverlayApprovalToken\b"#, options: .regularExpression) != nil {
        found.append("extension")
    }
    if compact.range(of: #"typealias\s+\w+\s*=\s*(\w+\s*\.\s*)?OverlayApprovalToken\b"#,
                      options: .regularExpression) != nil {
        found.append("typealias")
    }
    // An unlabelled initializer reference (`OverlayApprovalToken.init`, e.g.
    // passed to `map`) or the metatype (`OverlayApprovalToken.self`, e.g. for
    // `unsafeBitCast`).
    if compact.range(of: #"OverlayApprovalToken\s*\.\s*(init|self)\b"#, options: .regularExpression) != nil {
        found.append("init reference or metatype")
    }
    if compact.range(of: #"\bunsafeBitCast\s*\("#, options: .regularExpression) != nil { found.append("unsafeBitCast") }
    // 13b-2: the init is fileprivate; any construction or the DEBUG test
    // factory outside the overlay model is a violation.
    if compact.range(of: #"\bOverlayApprovalToken\s*\("#, options: .regularExpression) != nil {
        found.append("construction")
    }
    if compact.contains("makeForTesting") { found.append("test factory") }
    return found
}

@Test func shellLatchApproveOnlyCalledFromOverlay() throws {
    // The scanner catches every bypass form.
    for bypass in ["let t = OverlayApprovalToken(onlyTheLiveOverlayModelMayCreateThis: ())",
                   "let t: OverlayApprovalToken = .init(onlyTheLiveOverlayModelMayCreateThis: ())",
                   "OverlayApprovalToken (\n  onlyTheLiveOverlayModelMayCreateThis : () )",
                   "extension OverlayApprovalToken { static var any: Self { fatalError() } }",
                   "extension   OverlayApprovalToken\n{ }",
                   "typealias Tok = OverlayApprovalToken",
                   "typealias   T=OverlayApprovalToken"] {
        #expect(!tokenScanViolations(bypass).isEmpty, "\(bypass)")
    }
    #expect(tokenScanViolations("let latch = ShellApprovalLatch.shared").isEmpty)

    // Only the declaring file and the overlay model (13b-2) may do any of it.
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()      // …/ui
        .appendingPathComponent("AIAgentUI")
    // 13b-2: only the overlay model (where the token lives). The shared spawn
    // helper is scanned too, minus its one disclaim bit-cast (Ruling 99; it
    // moved there from the latch file with Task S3).
    let allowed: Set<String> = ["Views/ComputerUse/Live/LiveOverlayModel.swift"]
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var offenders: [String] = []
    var scanned = 0
    for case let url as URL in files where url.pathExtension == "swift" {
        scanned += 1
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if url.lastPathComponent == "DisclaimedSpawn.swift" {
            text = text.replacingOccurrences(of: "unsafeBitCast(symbol, to: DisclaimFunction.self)", with: "")
        }
        let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
        if !allowed.contains(rel), !tokenScanViolations(text).isEmpty { offenders.append(rel) }
    }
    #expect(scanned > 50, "scanned only \(scanned) files under \(root.path)")
    #expect(offenders.isEmpty, "token made outside the overlay model: \(offenders)")
}

// MARK: Ruling 68 — no NUL / C0 / DEL in shell commands

@Test @MainActor func runShellRejectsNulAndControls() async throws {
    for bad in ["ls\u{0}rm -rf ~", "echo \u{1B}[2J", "ls\u{7F}", "ls\u{8}", "a\rb"] {
        #expect(!ShellApprovalLatch.isAcceptableCommand(bad), "\(bad.debugDescription)")
        let latch = ShellApprovalLatch()
        #expect(!approveThroughOverlay(latch, bad, scope: .task))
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
    #expect(!approveThroughOverlay(latch, command, scope: .task))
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
    #expect(!approveThroughOverlay(latch, command, scope: .task))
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
    // Only what a clean `/bin/zsh -c 'ls /dev/fd'` shows by itself: 0–2 plus
    // the two descriptors zsh/ls open on their own (3 and 4 on macOS).
    #expect(Set(listed).isSubset(of: [0, 1, 2, 3, 4]), "unexpected descriptors in the child: \(listed)")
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
    ex.activate = { _, _ in log.activate(); return true }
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
// MARK: Fix round 3

private func waitGone(_ pid: pid_t) async -> Bool {
    for _ in 0..<60 {
        if kill(pid, 0) != 0 && errno == ESRCH { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return false
}

@Test func runShellKillsGroupWhoseLeaderIgnoresSigterm() async throws {
    for variant in ["timeout", "cancel"] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ShellTERM-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("pid").path
        let cmd = "trap '' TERM; echo $$ > '\(pidFile)'; while true; do sleep 0.1; done"
        let started = Date()
        let task = Task { await ShellRunner.run(cmd, timeout: variant == "timeout" ? 0.5 : 60, graceSeconds: 0.5) }
        if variant == "cancel" {
            for _ in 0..<40 where !FileManager.default.fileExists(atPath: pidFile) {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            task.cancel()
        }
        let result = await task.value
        let elapsed = Date().timeIntervalSince(started)
        #expect(result != nil, "\(variant)")
        // Generous: a leader that was never killed would never return at all. The bound only
        // rules out "not escalated"; it must not measure scheduler speed (load 45 → 3.2 s).
        let limit = 10.0
        #expect(elapsed < limit, "\(variant): run took \(elapsed)s")
        let text = (try? String(contentsOfFile: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shell = try #require(text.flatMap { pid_t($0) }, "\(variant)")
        #expect(await waitGone(shell), "\(variant): shell \(shell) survived")
    }
}

@Test func systemLayoutResolvesCtrlAndCmdOptionLetterCombosOnUS() async throws {
    let us = SystemKeyboardLayout(sourceID: "com.apple.keylayout.US")
    let ctrlC = try #require(await SyntheticEvents.resolve("ctrl+c", layout: us), "US layout not available")
    #expect(ctrlC.keyCode == 8)
    #expect(ctrlC.flags.contains(.maskControl))
    let cmdOptI = try #require(await SyntheticEvents.resolve("cmd+option+i", layout: us))
    #expect(cmdOptI.keyCode == 34)
    #expect(cmdOptI.flags.contains(.maskCommand))
    #expect(cmdOptI.flags.contains(.maskAlternate))
    let optA = try #require(await SyntheticEvents.resolve("option+a", layout: us))
    #expect(optA.keyCode == 0)
    #expect(optA.flags.contains(.maskAlternate))
}

@Test func commandLayerOnlyWhenCmdIsInTheCombo() async {
    // Dvorak–QWERTY ⌘ stays right (X5): the ⌘ layer for cmd combos, none otherwise.
    #expect(await SyntheticEvents.resolve("cmd+option+c", layout: CommandLayerLayout())?.keyCode == 8)
    #expect(await SyntheticEvents.resolve("ctrl+c", layout: CommandLayerLayout())?.keyCode == 34)
    #expect(await SyntheticEvents.resolve("option+c", layout: CommandLayerLayout())?.keyCode == 34)
}

@Test func plusAndAsteriskResolveToMainRowOnUS() async throws {
    let us = SystemKeyboardLayout(sourceID: "com.apple.keylayout.US")
    let plus = try #require(await SyntheticEvents.resolve("cmd+plus", layout: us), "cmd+plus refused on US")
    #expect(plus.keyCode == 24)
    #expect(plus.flags.contains(.maskShift))
    let star = try #require(await SyntheticEvents.resolve("cmd+*", layout: us), "cmd+* refused on US")
    #expect(star.keyCode == 28)
    #expect(star.flags.contains(.maskShift))
    let one = try #require(await SyntheticEvents.resolve("cmd+1", layout: us))
    #expect(one.keyCode == 18)
}

@Test @MainActor func typeAtPointRefusesWhenFocusIsContainerOfSecureHit() async throws {
    let point = CGPoint(x: 300, y: 352)                  // inside "Password" (200, 340, 200, 24)
    // Focus lands on a container whose descendant under the point is secure.
    var scene = FakeScene()
    scene.ax.settable = []
    let container = scene.tree.add(role: "AXGroup", frame: (150, 290, 400, 120))
    scene.ax.parents = [(child: scene.secure, parent: container)]
    scene.ax.elementAtPoint = scene.secure
    scene.poster.onPost = { [ax = scene.ax] e in if e.type == .leftMouseUp { ax.focused = container } }
    scene.ax.pidFor = { _ in 4242 }
    // A point only the window covers in the map (so the pre-click check passes).
    let open = CGPoint(x: 500, y: 400)
    var r = await scene.executor().perform(act(["type": "type_text", "x": open.x, "y": open.y, "text": "pw"]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("clicked, but nothing was typed"))
    #expect(scene.poster.events.filter { $0.type == .keyDown }.isEmpty)
    // The mapped element under the point is secure: refused before the click.
    scene = FakeScene()
    r = await scene.executor().perform(act(["type": "type_text", "x": point.x, "y": point.y, "text": "pw"]),
                                       registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)
}

@Test @MainActor func typingStopsWhenFocusMovesToPasswordFieldMidway() async throws {
    let scene = FakeScene()
    scene.ax.settable = []
    let secure = scene.secure!
    var keyDowns = 0
    scene.poster.onPost = { [ax = scene.ax] e in
        if e.type == .keyDown { keyDowns += 1; if keyDowns == 3 { ax.focused = secure } }
    }
    let text = String(repeating: "abcdefghij", count: 20)          // 10 chunks
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": text]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(keyDowns < 10)
    #expect(errorText(r).contains("focus"))
}

@Test func cgWindowEntriesThatFailToParseCountAsOursOnTop() {
    let parsed = OwnWindows.parseWindows([["kCGWindowOwnerPID": "garbage"]], ownPid: 77)
    #expect(parsed.count == 1)
    #expect(parsed.first?.ownerPid == 77)
    #expect(OwnWindows.topWindowIsOurs(at: CGPoint(x: 10, y: 10), windows: parsed, ownPid: 77,
                                       overlayWindowNumbers: [], overlayInteractive: false))
}
// MARK: Ruling 90 — Return/Tab are their own chunk and focus settles after them

final class OrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

@Test @MainActor func returnChunkSettlesBeforeNextChunk() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    let log = OrderLog()
    scene.ax.log = log
    scene.poster.onPost = { e in
        guard e.type == .keyDown else { return }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        log.add(code == 36 ? "return" : code == 48 ? "tab" : "chunk")
    }
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"),
                                                "text": "ab\tcd\nef"]), registry: scene.registry)
    #expect(ok(r), "\(r)")
    let entries = log.all
    let posts = entries.filter { $0 != "focus" }
    #expect(posts == ["chunk", "tab", "chunk", "return", "chunk"])     // Tab/Return never inside a chunk
    // At least two focus reads (the settle) between each Tab/Return and the next chunk.
    for marker in ["tab", "return"] {
        let i = try #require(entries.firstIndex(of: marker))
        let next = try #require(entries[(i + 1)...].firstIndex(of: "chunk"))
        let reads = entries[(i + 1)..<next].filter { $0 == "focus" }.count
        #expect(reads >= 2, "\(marker): only \(reads) focus reads before the next chunk")
    }
}

@Test @MainActor func typingStopsWhenReturnMovesFocusToPasswordField() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    let secure = scene.secure!
    scene.poster.onPost = { [ax = scene.ax] e in
        if e.type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 36 { ax.focused = secure }
    }
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"),
                                                "text": "user\nhunter2"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("focus moved after Return/Tab"))
    #expect(errorText(r).contains("5 characters"))          // "user" + Return (T3: terminators count)
    #expect((r["typed_chars"] as? Int) == 5)
    let chunks = scene.poster.events.filter { $0.type == .keyDown && $0.getIntegerValueField(.keyboardEventKeycode) == 0 }
    #expect(chunks.count == 1)                 // "hunter2" never typed
}

@Test @MainActor func focusCheckUsesCurrentlyFocusedElementSecureFlag() async throws {
    // The focused element is still the anchored one, but it now reads as a
    // password field (e.g. a page swapped the input type): stop.
    let scene = FakeScene()
    scene.ax.settable = []
    var downs = 0
    let field = scene.field!
    scene.poster.onPost = { [tree = scene.tree] e in
        guard e.type == .keyDown else { return }
        downs += 1
        if downs == 2 { tree.update(field) { $0.attrs[kAXSubroleAttribute] = "AXSecureTextField" as NSString } }
    }
    let text = String(repeating: "abcdefghij", count: 10)          // 5 chunks
    let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": text]),
                                           registry: scene.registry)
    #expect(!ok(r))
    #expect(downs < 5)
}
// MARK: Ruling 92 — control characters refused; Return/Tab scope by role

@Test @MainActor func typeTextRejectsControlAndSeparatorCharacters() async throws {
    let bad = ["a\u{0}b", "a\u{1B}[31mb", "a\u{7F}b", "a\u{85}b", "a\u{2028}b", "a\u{2029}b", "a\u{0B}b",
               "a\u{0C}b", "a\u{9B}b", "a\u{8}b"]
    for text in bad {
        let scene = FakeScene(fieldRole: "AXTextArea")
        scene.ax.settable = []
        let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": text]),
                                               registry: scene.registry)
        #expect(!ok(r), "\(text.unicodeScalars.map { $0.value })")
        #expect(errorText(r).contains("text contains control characters"))
        #expect(scene.poster.events.isEmpty)
    }
    for text in ["a\tb", "a\nb", "a\rb", "a\r\nb"] {
        let scene = FakeScene(fieldRole: "AXTextArea")
        scene.ax.settable = []
        let r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": text]),
                                               registry: scene.registry)
        #expect(ok(r), "\(text.unicodeScalars.map { $0.value }): \(r)")
    }
}

private func keyDowns(_ scene: FakeScene, code: Int64) -> Int {
    scene.poster.events.filter { $0.type == .keyDown && $0.getIntegerValueField(.keyboardEventKeycode) == code }.count
}

@Test @MainActor func singleLineFieldStopsAtFirstReturn() async throws {
    // Events path: "user" + Return, then nothing.
    var scene = FakeScene()
    scene.ax.settable = []
    var r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"),
                                                "text": "user\nhunter2\tx"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r) == "stopped at Return/Tab after 5 characters — the rest was not typed")
    #expect((r["typed_chars"] as? Int) == 5)
    #expect(keyDowns(scene, code: 0) == 1)        // one Unicode chunk ("user")
    #expect(keyDowns(scene, code: 36) == 1)       // the Return
    #expect(keyDowns(scene, code: 48) == 0)       // never the Tab after it

    // AX path: the text before the Tab is set through AX, the Tab is a key.
    scene = FakeScene()
    r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "abc\tdef",
                                            "mode": "replace_all"]), registry: scene.registry)
    #expect(!ok(r))
    #expect((r["typed_chars"] as? Int) == 4)
    #expect(scene.ax.calls.contains("set:\(kAXValueAttribute)"))
    #expect(keyDowns(scene, code: 48) == 1)
    #expect(keyDowns(scene, code: 0) == 0)

    // \r\n is one Return; typed_chars counts code points (a, b, \r, \n).
    scene = FakeScene()
    scene.ax.settable = []
    r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "ab\r\ncd"]),
                                       registry: scene.registry)
    #expect((r["typed_chars"] as? Int) == 4)
    #expect(keyDowns(scene, code: 36) == 1)

    // A combo box (or any non-text-area role) behaves the same.
    scene = FakeScene(fieldRole: "AXComboBox")
    scene.ax.settable = []
    r = await scene.executor().perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "x\ny"]),
                                       registry: scene.registry)
    #expect((r["typed_chars"] as? Int) == 2)
    #expect(keyDowns(scene, code: 0) == 1)
}

/// Scripted focus after the first Return: `pattern` (true = the anchored
/// field) for the first reads, then `tail` forever.
final class FocusFlicker: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var reads = 0
    let anchor: AXUIElement, other: AXUIElement, pattern: [Bool], tail: Bool?
    init(anchor: AXUIElement, other: AXUIElement, pattern: [Bool], tail: Bool?) {
        self.anchor = anchor; self.other = other; self.pattern = pattern; self.tail = tail
    }
    func arm() { lock.lock(); armed = true; lock.unlock() }
    func read() -> AXUIElement? {
        lock.lock(); defer { lock.unlock() }
        guard armed else { return anchor }
        let i = reads; reads += 1
        let onAnchor = i < pattern.count ? pattern[i] : (tail ?? (i % 2 == 0))   // nil tail: alternate forever
        return onAnchor ? anchor : other
    }
}

@Test @MainActor func textAreaReturnRequiresStableFocusWindow() async throws {
    // (a) Focus flickers away twice after Return, then settles on the field:
    //     the next chunk waits for >= 150 ms of stability after the last flicker.
    var scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    var log = OrderLog()
    var flicker = FocusFlicker(anchor: scene.field, other: scene.button, pattern: [false, true, false], tail: true)
    scene.ax.focusScript = { [flicker, log] in let f = flicker.read(); log.add(CFEqual(f, flicker.anchor) ? "A" : "X"); return f }
    scene.poster.onPost = { [flicker, log] e in
        guard e.type == .keyDown else { return }
        if e.getIntegerValueField(.keyboardEventKeycode) == 36 { log.add("return"); flicker.arm() } else { log.add("chunk") }
    }
    var ex = scene.executor()
    ex.sleep = { [log] ms in log.add("sleep:\(ms)") }
    var r = await ex.perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "one\ntwo"]),
                             registry: scene.registry)
    #expect(ok(r), "\(r)")
    var entries = log.all
    let ret = try #require(entries.firstIndex(of: "return"))
    let next = try #require(entries[(ret + 1)...].firstIndex(of: "chunk"))
    let window = entries[(ret + 1)..<next]
    let lastAway = try #require(window.lastIndex(of: "X"))
    let stableMs = entries[(lastAway + 1)..<next].compactMap { $0.hasPrefix("sleep:") ? Int($0.dropFirst(6)) : nil }
        .reduce(0, +)
    #expect(stableMs >= 150, "only \(stableMs) ms of stable focus before the next chunk")

    // (b) Focus never stays put: give up within 500 ms, "two" is never typed.
    scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.settable = []
    log = OrderLog()
    flicker = FocusFlicker(anchor: scene.field, other: scene.button, pattern: [], tail: nil)
    scene.ax.focusScript = { [flicker] in flicker.read() }
    scene.poster.onPost = { [flicker] e in
        if e.type == .keyDown, e.getIntegerValueField(.keyboardEventKeycode) == 36 { flicker.arm() }
    }
    ex = scene.executor()
    ex.sleep = { [log] ms in log.add("sleep:\(ms)") }
    r = await ex.perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "one\ntwo"]),
                         registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("focus moved after Return/Tab"))
    entries = log.all
    let slept = entries.compactMap { $0.hasPrefix("sleep:") ? Int($0.dropFirst(6)) : nil }.reduce(0, +)
    #expect(slept >= 480)
    #expect(slept <= 520)
    #expect(keyDowns(scene, code: 0) == 1)        // only "one"
}
#endif
