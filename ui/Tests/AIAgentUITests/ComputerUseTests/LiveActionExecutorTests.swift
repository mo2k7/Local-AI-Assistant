#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Accessibility-first executor (Task 10). Safety assertions run against fakes
// (no Accessibility trust needed). Only the tests that prove AX really presses
// or edits a real control use an in-process test window, behind the trust gate.
// Nothing here posts a real event, moves the real cursor or opens a URL/app.

// MARK: - Doubles

final class RecordingPoster: EventPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CGEvent] = []
    var events: [CGEvent] { lock.lock(); defer { lock.unlock() }; return recorded }
    /// Called after each recorded event (e.g. to move the fake focus on a click).
    var onPost: ((CGEvent) -> Void)?
    func post(_ event: CGEvent) {
        lock.lock(); recorded.append(event.copy() ?? event); lock.unlock()
        onPost?(event)
    }
}

final class FakeCursor: CursorControlling, @unchecked Sendable {
    var position: CGPoint
    private(set) var warps: [CGPoint] = []
    init(_ p: CGPoint = CGPoint(x: 500, y: 500)) { position = p }
    func location() -> CGPoint { position }
    func warp(to point: CGPoint) { warps.append(point); position = point }
}

/// AX actions double. Records every call; never touches a real element.
final class FakeAXActions: AXActing, @unchecked Sendable {
    private(set) var calls: [String] = []
    var pidFor: (AXUIElement) -> pid_t? = { _ in 4242 }
    var settable: Set<String> = [kAXValueAttribute, kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute]
    var copies: [String: AnyObject] = [:]
    var focused: AXUIElement?
    var result: AXError = .success
    /// Setting AXFocused moves the (fake) keyboard focus there.
    var focusFollowsSet = true
    /// Whether each AX write happened on the main thread.
    private(set) var onMainThread: [Bool] = []

    func perform(_ action: String, on element: AXUIElement) -> AXError {
        onMainThread.append(Thread.isMainThread)
        calls.append("perform:\(action)"); return result
    }
    /// Called on every AX write (T10 r4: advance a clock mid-act).
    var onSet: ((String) -> Void)?
    /// Attributes whose writes are refused (`.failure`).
    var refused: Set<String> = []
    func set(_ attribute: String, to value: AnyObject, on element: AXUIElement) -> AXError {
        onMainThread.append(Thread.isMainThread)
        calls.append("set:\(attribute)")
        onSet?(attribute)
        if refused.contains(attribute) { return .failure }
        if attribute == kAXFocusedAttribute, focusFollowsSet { focused = element }
        return result
    }
    /// Every focus read is logged ("focus") into `log`, if set.
    var log: OrderLog?
    /// When set, decides what each focus read returns (Ruling 92 flicker tests).
    var focusScript: (@Sendable () -> AXUIElement?)?
    func focusedElement(ofPid pid: pid_t) -> AXUIElement? {
        log?.add("focus")
        if let focusScript { return focusScript() }
        return focused
    }
    func isSettable(_ attribute: String, on element: AXUIElement) -> Bool { settable.contains(attribute) }
    func copy(_ attribute: String, of element: AXUIElement) -> AnyObject? { calls.append("copy:\(attribute)"); return copies[attribute] }
    func pid(of element: AXUIElement) -> pid_t? { pidFor(element) }
    func focusedElement() -> AXUIElement? { focused }
    var windowsList: [AXUIElement] = []
    func windows(ofPid pid: pid_t) -> [AXUIElement] { windowsList }
    /// What `AXUIElementCopyElementAtPosition` returns (X1).
    var elementAtPoint: AXUIElement?
    var parents: [(child: AXUIElement, parent: AXUIElement)] = []
    func element(at point: CGPoint, inPid pid: pid_t) -> AXUIElement? { elementAtPoint }
    func parent(of element: AXUIElement) -> AXUIElement? {
        parents.first { CFEqual($0.child, element) }?.parent
    }
}

final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private func fixtureObject(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/computer_use/\(name)")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

/// A fake target app: a window with a pressable button, a plain (no AXPress)
/// clickable static text, a text field and a password field.
struct FakeScene {
    let tree = FakeAXTree()
    let registry = ElementRegistry()
    let ax = FakeAXActions()
    let poster = RecordingPoster()
    let cursor = FakeCursor()
    let system = Calls()
    let latch = ShellApprovalLatch()
    let halt = LiveHalt()
    var button: AXUIElement!
    var plain: AXUIElement!
    var field: AXUIElement!
    var secure: AXUIElement!
    var map: ElementMap!

    /// `fieldRole`: the "Name" field's role (AXTextArea for multi-line tests).
    init(fieldRole: String = "AXTextField") {
        button = tree.add(role: "AXButton", title: "Save", frame: (200, 200, 80, 30), actions: ["AXPress"])
        plain = tree.add(role: "AXStaticText", value: "Open me", frame: (200, 260, 100, 20))
        field = tree.add(role: fieldRole, title: "Name", value: "Hello world", frame: (200, 300, 200, 24),
                         extra: [kAXFocusedAttribute: kCFBooleanTrue])
        secure = tree.add(role: "AXTextField", subrole: "AXSecureTextField", title: "Password",
                          frame: (200, 340, 200, 24))
        let window = tree.add(role: "AXWindow", title: "Fake", frame: (100, 100, 600, 400),
                              children: [button, plain, field, secure])
        map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: registry, reader: tree,
                                          screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        registry.perceivedPid = 4242           // the perceive was of the fake target app
        ax.focused = field
    }

    func id(_ label: String) -> Int { map.elements.first { $0.label == label }!.id }

    func executor() -> LiveActionExecutor {
        var ex = LiveActionExecutor()
        ex.reader = tree
        ex.ax = ax
        ex.events = poster
        ex.cursor = cursor
        ex.ownPid = 1                       // the fake target (4242) is not us
        ex.ownsPoint = { _ in false }
        ex.frontmostPid = { 4242 }
        ex.targetPid = { 4242 }
        let system = self.system
        ex.activate = { pid, _ in system.add("activate:\(pid)"); return true }
        ex.openURL = { url, _ in system.add("open:\(url.absoluteString)"); return true }
        ex.openApp = { name, _ in system.add("app:\(name)"); return nil }
        ex.runShell = { run, _ in system.add("shell:\(run.command)"); return .ok }
        ex.sleep = { ms in system.add("sleep:\(ms)") }
        ex.screen = { CGRect(x: 0, y: 0, width: 1440, height: 900) }
        ex.windowOwner = { _ in 4242 }      // the fake target's window is on top everywhere
        ex.keyboard = USTestLayout()
        ex.ourWindowIsKey = { false }
        ex.ourWindowIsKeyNow = { false }
        ex.topWindowIsOurs = { _, _, _ in false }
        ex.shellLatch = latch
        ex.halt = halt                      // never the process-wide halt in tests
        ex.runShell = { [system] run, _ in system.add("shell:\(run.command)"); return .ok }
        return ex
    }

    var nothingExecuted: Bool {
        ax.calls.filter { !$0.hasPrefix("copy:") }.isEmpty && poster.events.isEmpty
            && cursor.warps.isEmpty && system.all.isEmpty
    }
}

/// A fresh (disconnected) payload, so it can be `sending`-passed to the
/// `@concurrent` executor even when `action` is reused by the test.
/// Ruling 84: every act carries an expiry; tests that don't test expiry use one an hour ahead.
/// (A minute ran out mid-typing on a loaded machine: "expired; 3 characters were typed".)
/// Expiry itself is tested with explicit past expiries.
var farFutureMs: Double { Date().timeIntervalSince1970 * 1000 + 3_600_000 }

/// Ruling 86: an act names the perceive it was planned against. A FakeScene
/// registry is built once, so its epoch is 1; pass the real epoch otherwise.
func act(_ action: [String: Any], op: String = "op-1", perceiveId: Int = 1) -> sending [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: ["op_id": op, "action": action, "expires_at_ms": farFutureMs,
                                                            "perceive_id": perceiveId])
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

func precheck(_ r: [String: Any]) -> [String: Any] { (r["precheck"] as? [String: Any]) ?? [:] }
func ok(_ r: [String: Any]) -> Bool { (r["ok"] as? Bool) ?? false }
/// The result's error sentence ("" if absent), hoisted out of `#expect` (Ruling 36).
func errorText(_ r: [String: Any]) -> String { (r["error"] as? String) ?? "" }
/// precheck[key] as a Bool; `absent` when missing, so a missing key fails the assertion.
func flag(_ r: [String: Any], _ key: String, absent: Bool) -> Bool {
    (precheck(r)[key] as? Bool) ?? absent
}

// MARK: - Pre-check (Ruling 6, C2) — fakes, no trust needed

@Test @MainActor func precheckRejectsMovedOrMissingElement() async throws {
    let staleKeys = Set(try fixtureObject("act_result_stale.json").keys)

    // Moved: found, current frame reported, nothing executed.
    var scene = FakeScene()
    let saveID = scene.id("Save")
    scene.tree.update(scene.button) { $0.attrs.merge(FakeAXTree.frame(200, 260, 80, 30)) { $1 } }
    var r = await scene.executor().perform(
        act(["type": "click", "element_id": saveID, "expect_role": "AXButton", "expect_label": "Save"]),
        registry: scene.registry
    )
    #expect(Set(r.keys) == staleKeys)
    #expect(!ok(r))
    #expect(r["after"] is NSNull)
    #expect(flag(r, "found", absent: false))
    #expect(precheck(r)["frame"] as? [Double] == [200, 260, 80, 30])
    #expect(errorText(r).contains("moved"))
    #expect(scene.nothingExecuted)

    // Missing id: not found, frame null.
    scene = FakeScene()
    r = await scene.executor().perform(act(["type": "click", "element_id": 99]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(precheck(r)["frame"] is NSNull)
    #expect(scene.nothingExecuted)

    // Different element now answers to that id (role/label mismatch): not found.
    scene = FakeScene()
    r = await scene.executor().perform(
        act(["type": "click", "element_id": scene.id("Save"), "expect_role": "AXButton", "expect_label": "Delete"]),
        registry: scene.registry
    )
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(precheck(r)["frame"] is NSNull)
    #expect(scene.nothingExecuted)

    // expect_* absent (Ruling 11): compared with the perceive-time snapshot.
    scene = FakeScene()
    let id = scene.id("Save")
    scene.tree.update(scene.button) { $0.attrs[kAXTitleAttribute] = "Delete" as NSString }
    r = await scene.executor().perform(act(["type": "click", "element_id": id]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(scene.nothingExecuted)

    // Disabled.
    scene = FakeScene()
    scene.tree.update(scene.button) { $0.attrs[kAXEnabledAttribute] = kCFBooleanFalse }
    r = await scene.executor().perform(act(["type": "click", "element_id": scene.id("Save")]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "enabled", absent: true))
    #expect(scene.nothingExecuted)

    // Empty registry (e.g. first Chrome perceive): not found, no crash.
    scene = FakeScene()
    r = await scene.executor().perform(act(["type": "click", "element_id": 1]), registry: ElementRegistry())
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(scene.nothingExecuted)

    // Drag destination is checked the same way (Ruling 10).
    scene = FakeScene()
    r = await scene.executor().perform(
        act(["type": "drag", "element_id": scene.id("Save"), "to_element_id": scene.id("Name"),
             "expect_to_role": "AXTextField", "expect_to_label": "Elsewhere"]),
        registry: scene.registry
    )
    #expect(!ok(r))
    #expect(scene.nothingExecuted)
}

@Test @MainActor func pressGoesThroughAXAndReportsAfter() async throws {
    let okKeys = Set(try fixtureObject("act_result_ok.json").keys)
    let scene = FakeScene()
    let r = await scene.executor().perform(
        act(["type": "click", "element_id": scene.id("Save"), "expect_role": "AXButton", "expect_label": "Save"]),
        registry: scene.registry
    )
    #expect(Set(r.keys) == okKeys)
    #expect(ok(r))
    #expect(r["error"] as? String == "")
    #expect(r["used"] as? String == "ax")
    #expect(r["op_id"] as? String == "op-1")
    #expect(scene.ax.calls == ["perform:AXPress"])
    #expect(scene.poster.events.isEmpty)
    #expect(scene.cursor.warps.isEmpty)
    let after = try #require(r["after"] as? [String: Any])
    #expect(after["label"] as? String == "Save")
    #expect(precheck(r)["frame"] as? [Double] == [200, 200, 80, 30])
}

@Test @MainActor func targetlessActionReportsNeutralPrecheck() async throws {
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "wait", "ms": 1200]), registry: scene.registry)
    #expect(ok(r))
    #expect(flag(r, "found", absent: false))
    #expect(precheck(r)["frame"] is NSNull)
    #expect(flag(r, "enabled", absent: false))
    #expect(r["after"] is NSNull)
    #expect(scene.system.all == ["sleep:1200"])
}

// MARK: - Events, cursor, tags

@Test @MainActor func fallbackEventsAreTaggedAndCursorRestored() async throws {
    let scene = FakeScene()
    scene.cursor.position = CGPoint(x: 777, y: 333)
    // The static text has no AXPress: the click is posted as events at its centre.
    let r = await scene.executor().perform(act(["type": "click", "element_id": scene.id("Open me")]),
                                           registry: scene.registry)
    #expect(ok(r))
    #expect(r["used"] as? String == "events")
    #expect(!scene.poster.events.isEmpty)
    for e in scene.poster.events {
        #expect(e.getIntegerValueField(.eventSourceUserData) == LiveInput.syntheticTag)
    }
    let downs = scene.poster.events.filter { $0.type == .leftMouseDown }
    #expect(downs.count == 1)
    #expect(downs.first?.location == CGPoint(x: 250, y: 270))
    // Owner's cursor put back where it was.
    #expect(scene.cursor.warps.last == CGPoint(x: 777, y: 333))
    #expect(scene.cursor.position == CGPoint(x: 777, y: 333))
}

@Test @MainActor func postedEventsAreTaggedAndNotHIDSource() async throws {
    let scene = FakeScene()
    let ex = scene.executor()
    _ = await ex.perform(act(["type": "key", "combo": "cmd+shift+4"]), registry: scene.registry)
    _ = await ex.perform(act(["type": "click", "x": 640.0, "y": 380.0]), registry: scene.registry)
    _ = await ex.perform(act(["type": "double_click", "x": 640, "y": 380]), registry: scene.registry)
    _ = await ex.perform(act(["type": "scroll", "x": 640, "y": 380, "direction": "down"]), registry: scene.registry)
    _ = await ex.perform(act(["type": "drag", "x": 100, "y": 200, "to_x": 300, "to_y": 200]), registry: scene.registry)
    scene.ax.settable = []   // force the typing fallback
    _ = await ex.perform(act(["type": "type_text", "element_id": scene.id("Name"), "text": "abc\ndef", "mode": "insert"]),
                         registry: scene.registry)
    let events = scene.poster.events
    #expect(events.count > 10)
    let hid = Int64(CGEventSourceStateID.hidSystemState.rawValue)
    for e in events {
        #expect(e.getIntegerValueField(.eventSourceUserData) == LiveInput.syntheticTag)
        #expect(e.getIntegerValueField(.eventSourceStateID) != hid)
    }
    // The key combo really is cmd+shift+4.
    let keyDown = try #require(events.first { $0.type == .keyDown })
    #expect(keyDown.getIntegerValueField(.keyboardEventKeycode) == 21)
    #expect(keyDown.flags.contains(.maskCommand))
    #expect(keyDown.flags.contains(.maskShift))
    // Scroll defaults to 3 steps (Ruling 13).
    let scroll = try #require(events.first { $0.type == .scrollWheel })
    #expect(scroll.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
    // The source never suppresses the owner's hardware input.
    #expect(SyntheticEvents.makeSource()?.localEventsSuppressionInterval == 0)
}

// MARK: - Never act on ourselves (Ruling 32)

@Test @MainActor func refusesToActOnOwnAppWindow() async throws {
    // Element owned by our pid.
    var scene = FakeScene()
    var ex = scene.executor()
    ex.ownPid = 4242
    var r = await ex.perform(act(["type": "click", "element_id": scene.id("Save")]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(errorText(r).contains("target is the AI Agent app itself"))
    #expect(scene.nothingExecuted)

    // A point on one of our own windows (guard card, control bar, chat).
    scene = FakeScene()
    ex = scene.executor()
    ex.ownsPoint = { p in p.x > 600 }
    for action: [String: Any] in [
        ["type": "click", "x": 700, "y": 100],
        ["type": "right_click", "x": 700, "y": 100],
        ["type": "scroll", "x": 700, "y": 100, "direction": "up"],
        ["type": "drag", "x": 100, "y": 100, "to_x": 700, "to_y": 100],
        ["type": "type_text", "x": 700, "y": 100, "text": "hi"],
    ] {
        r = await ex.perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(errorText(r).contains("target is the AI Agent app itself"))
    }
    #expect(scene.nothingExecuted)

    // Typing into the focused element when it is ours.
    scene = FakeScene()
    ex = scene.executor()
    scene.ax.pidFor = { _ in 1 }   // everything belongs to us (ownPid = 1)
    r = await ex.perform(act(["type": "type_text", "text": "hello"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(errorText(r).contains("target is the AI Agent app itself"))
    #expect(scene.nothingExecuted)

    // Keys while we are frontmost and the target cannot be brought forward.
    scene = FakeScene()
    ex = scene.executor()
    ex.frontmostPid = { 1 }
    ex.activate = { _, _ in false }
    r = await ex.perform(act(["type": "key", "combo": "return"]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.poster.events.isEmpty)
}

@MainActor final class FakeOverlay: OverlayHitTesting {
    let regions: [CGRect]
    init(_ regions: [CGRect]) { self.regions = regions }
    func containsInteractivePoint(_ point: CGPoint) -> Bool { regions.contains { $0.contains(point) } }
}

@Test @MainActor func refusesPointsOnOverlayControls() async throws {
    // A control bar over (180..300, 190..240) covers the "Save" button's centre.
    let bar = CGRect(x: 180, y: 190, width: 120, height: 50)
    for action: [String: Any] in [
        ["type": "click", "x": 200, "y": 200],
        ["type": "double_click", "x": 200, "y": 200],
        ["type": "scroll", "x": 200, "y": 200, "direction": "down"],
        ["type": "drag", "x": 600, "y": 600, "to_x": 200, "to_y": 200],
    ] {
        let scene = FakeScene()
        var ex = scene.executor()
        ex.overlay = FakeOverlay([bar])
        let r = await ex.perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(errorText(r).contains("target is the AI Agent app itself"))
        #expect(scene.nothingExecuted, "\(action)")
    }
    // An element under an overlay control is refused too, even via AX.
    var scene = FakeScene()
    var ex = scene.executor()
    ex.overlay = FakeOverlay([bar])
    var r = await ex.perform(act(["type": "click", "element_id": scene.id("Save")]), registry: scene.registry)
    #expect(!ok(r))
    #expect(!flag(r, "found", absent: true))
    #expect(scene.nothingExecuted)

    // Outside the overlay's controls everything proceeds.
    scene = FakeScene()
    ex = scene.executor()
    ex.overlay = FakeOverlay([bar])
    r = await ex.perform(act(["type": "click", "x": 600, "y": 600]), registry: scene.registry)
    #expect(ok(r))
}

@Test @MainActor func refusesPointsCoveredByAnotherApp() async throws {
    // Another app's window (pid 999) covers (150..450, 150..450): the "Open me"
    // static text's centre (250, 270) and the coordinates below.
    let cover = CGRect(x: 150, y: 150, width: 300, height: 300)
    func covered(_ ex: inout LiveActionExecutor) { ex.windowOwner = { p in cover.contains(p) ? 999 : 4242 } }
    for action: [String: Any] in [
        ["type": "click", "x": 300, "y": 300],
        ["type": "right_click", "x": 300, "y": 300],
        ["type": "scroll", "x": 300, "y": 300, "direction": "up"],
        ["type": "drag", "x": 600, "y": 600, "to_x": 300, "to_y": 300],
        ["type": "type_text", "x": 300, "y": 300, "text": "hi"],
    ] {
        let scene = FakeScene()
        var ex = scene.executor()
        covered(&ex)
        let r = await ex.perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(errorText(r).contains("Another window covers"), "\(action)")
        #expect(scene.nothingExecuted, "\(action)")
    }
    // The element fallback click (no AXPress) is refused too, keeping its frame.
    var scene = FakeScene()
    var ex = scene.executor()
    covered(&ex)
    var r = await ex.perform(act(["type": "click", "element_id": scene.id("Open me")]), registry: scene.registry)
    #expect(!ok(r))
    #expect(flag(r, "found", absent: false))
    #expect(precheck(r)["frame"] as? [Double] == [200, 260, 100, 20])
    #expect(scene.nothingExecuted)

    // AXPress reaches the element whatever covers it.
    scene = FakeScene()
    ex = scene.executor()
    covered(&ex)
    r = await ex.perform(act(["type": "click", "element_id": scene.id("Save")]), registry: scene.registry)
    #expect(ok(r))
    #expect(scene.ax.calls == ["perform:AXPress"])

    // A point outside the other window proceeds; an unknown owner is refused.
    scene = FakeScene()
    ex = scene.executor()
    covered(&ex)
    r = await ex.perform(act(["type": "click", "x": 600, "y": 600]), registry: scene.registry)
    #expect(ok(r))
    scene = FakeScene()
    ex = scene.executor()
    ex.windowOwner = { _ in nil }
    r = await ex.perform(act(["type": "click", "x": 600, "y": 600]), registry: scene.registry)
    #expect(!ok(r))
    #expect(scene.nothingExecuted)
}

@Test @MainActor func openAppRejectsPathTraversalNames() async throws {
    for bad in ["../../../../bin/zsh", "/Applications/Calculator", "Calculator/../../x", "..", ".hidden",
                "a\\b", "Notes\u{0}", "Notes\nEvil", "  "] {
        #expect(!LiveActionExecutor.isSafeAppName(bad), "\(bad)")
        let scene = FakeScene()
        let r = await scene.executor().perform(act(["type": "open_app", "name": bad]), registry: scene.registry)
        #expect(!ok(r), "\(bad)")
        #expect(scene.system.all.isEmpty, "\(bad)")
    }
    for good in ["Notes", "Google Chrome", "com.apple.TextEdit", "Visual Studio Code"] {
        #expect(LiveActionExecutor.isSafeAppName(good), "\(good)")
    }
    // launchApp refuses on its own too (defence in depth).
    #expect(await LiveActionExecutor.launchApp(named: "../../bin/zsh", isHalted: { false }) != nil)
}

@Test func openAppResolvesOnlyInsideAllowedDirectories() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("OpenAppTests-\(UUID().uuidString)")
    let allowed = root.appendingPathComponent("Applications")
    let outside = root.appendingPathComponent("Elsewhere")
    defer { try? fm.removeItem(at: root) }
    func makeApp(_ dir: URL, file: String, name: String, display: String? = nil) throws -> URL {
        let app = dir.appendingPathComponent("\(file).app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleName": name, "CFBundleIdentifier": "test.\(file)", "CFBundlePackageType": "APPL"]
        if let display { info["CFBundleDisplayName"] = display }
        try (info as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
    let notes = try makeApp(allowed, file: "Notes", name: "Notes")
    _ = try makeApp(allowed, file: "Chrome", name: "Chrome", display: "Google Chrome")
    let evil = try makeApp(outside, file: "Evil", name: "Evil")
    // A symlink inside the allowed folder that points outside it.
    try fm.createSymbolicLink(at: allowed.appendingPathComponent("Sneaky.app"), withDestinationURL: evil)

    let dirs = [allowed]
    func resolve(_ name: String, bundleLookup: @escaping (String) -> URL? = { _ in nil }) -> URL? {
        LiveActionExecutor.resolveApp(named: name, in: dirs, bundleLookup: bundleLookup)
    }
    #expect(resolve("notes")?.resolvingSymlinksInPath() == notes.resolvingSymlinksInPath())   // case-insensitive
    #expect(resolve("Google Chrome")?.lastPathComponent == "Chrome.app")                     // display name
    #expect(resolve("Evil") == nil)                                                           // not in an allowed folder
    #expect(resolve("Sneaky") == nil)                                                         // symlink escapes
    #expect(resolve("Note") == nil)                                                           // exact match only
    // A bundle id that resolves outside the allowed folders is refused.
    #expect(resolve("test.Evil", bundleLookup: { _ in evil }) == nil)
    #expect(resolve("test.Notes", bundleLookup: { _ in notes })?.lastPathComponent == "Notes.app")
}

@Test @MainActor func busyAppPressReportsOutcomeUnknown() async throws {
    // kAXErrorCannotComplete: the app may or may not have done it. Never
    // success, never retried with events (Ruling 50).
    let actions: [(FakeScene) -> [String: Any]] = [
        { ["type": "click", "element_id": $0.id("Save")] },
        { ["type": "type_text", "element_id": $0.id("Name"), "text": "x", "mode": "replace_all"] },
        { ["type": "type_text", "element_id": $0.id("Name"), "text": "x", "mode": "replace_selection"] },
        { ["type": "select_text", "element_id": $0.id("Name"), "match": "world"] },
        { ["type": "set_value", "element_id": $0.id("Name"), "text": "old"] },
    ]
    for make in actions {
        let scene = FakeScene()
        scene.ax.result = .cannotComplete
        scene.ax.copies[kAXValueAttribute] = "Hello world" as NSString
        let action = make(scene)
        let r = await scene.executor().perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(r["error"] as? String == "outcome_unknown: app busy", "\(action)")
        #expect(r["after"] is NSNull)
        #expect(scene.poster.events.isEmpty, "\(action)")
        #expect(scene.cursor.warps.isEmpty, "\(action)")
    }
    // insert: the caret move is busy -> unknown, nothing typed.
    let scene = FakeScene()
    var range = CFRange(location: 0, length: 5)
    scene.ax.copies[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange, &range)!
    scene.ax.result = .cannotComplete
    let r = await scene.executor().perform(
        act(["type": "type_text", "element_id": scene.id("Name"), "text": "x", "mode": "insert"]), registry: scene.registry)
    #expect(r["error"] as? String == "outcome_unknown: app busy")
    #expect(scene.poster.events.isEmpty)
}

// MARK: - Text, secure fields, payload validation

@Test @MainActor func typeTextModesUseAXSelectedText() async throws {
    let scene = FakeScene()
    var r = await scene.executor().perform(
        act(["type": "type_text", "element_id": scene.id("Name"), "text": "X", "mode": "replace_all"]),
        registry: scene.registry)
    #expect(ok(r))
    #expect(scene.ax.calls.last == "set:\(kAXValueAttribute)")

    var range = CFRange(location: 0, length: 5)
    scene.ax.copies[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange, &range)!
    r = await scene.executor().perform(
        act(["type": "type_text", "element_id": scene.id("Name"), "text": "Y"]),   // mode defaults to insert
        registry: scene.registry)
    #expect(ok(r))
    // insert = collapse the selection to its end, then insert there.
    #expect(Array(scene.ax.calls.suffix(3)) == ["copy:\(kAXSelectedTextRangeAttribute)",
                                               "set:\(kAXSelectedTextRangeAttribute)", "set:\(kAXSelectedTextAttribute)"])

    // No element_id: the focused element (Ruling 13).
    r = await scene.executor().perform(act(["type": "type_text", "text": "Z", "mode": "replace_selection"]),
                                       registry: scene.registry)
    #expect(ok(r))
    #expect(scene.ax.calls.last == "set:\(kAXSelectedTextAttribute)")
}

@Test @MainActor func secureFieldValueAndRangeAreNeverRead() async throws {
    let scene = FakeScene()
    let pw = scene.id("Password")
    var r = await scene.executor().perform(act(["type": "select_text", "element_id": pw, "match": "a"]),
                                           registry: scene.registry)
    #expect(!ok(r))
    r = await scene.executor().perform(act(["type": "type_text", "element_id": pw, "text": "hunter2", "mode": "insert"]),
                                       registry: scene.registry)
    #expect(ok(r))
    #expect(!scene.ax.calls.contains { $0.hasPrefix("copy:") })
    #expect(scene.tree.attributesRequested(for: scene.secure).isDisjoint(with: [kAXValueAttribute, kAXSelectedTextRangeAttribute]))
    let after = try #require(r["after"] as? [String: Any])
    #expect(after["value"] as? String == "")
}

@Test @MainActor func selectTextUsesFullValueUTF16Ranges() async throws {
    let scene = FakeScene()
    let long = String(repeating: "é", count: 250) + "👋 target"
    scene.tree.update(scene.field) { $0.attrs[kAXValueAttribute] = long as NSString }
    scene.ax.copies[kAXValueAttribute] = long as NSString
    let r = await scene.executor().perform(
        act(["type": "select_text", "element_id": scene.id("Name"), "match": "target"]), registry: scene.registry)
    #expect(ok(r))
    #expect(scene.ax.calls.last == "set:\(kAXSelectedTextRangeAttribute)")
    #expect(LiveActionExecutor.utf16Range(of: "target", in: long) == [253, 6])
    #expect(LiveActionExecutor.utf16Range(of: "missing", in: long) == nil)
}

@Test @MainActor func invalidPayloadsExecuteNothing() async throws {
    for action: [String: Any] in [
        ["type": "frobnicate"],
        ["type": "click"],                                              // no target
        ["type": "scroll", "x": 1, "y": 1, "direction": "down", "amount": 0],
        ["type": "scroll", "x": 1, "y": 1, "direction": "down", "amount": 51],
        ["type": "scroll", "x": 1, "y": 1, "direction": "sideways"],
        ["type": "wait", "ms": 20000],
        ["type": "type_text", "element_id": 3, "text": "x", "mode": "overwrite"],
        ["type": "key", "combo": "cmd+notakey"],
        ["type": "key", "combo": "cmd+shift"],
        ["type": "click", "x": true, "y": 3],
    ] {
        let scene = FakeScene()
        let r = await scene.executor().perform(act(action), registry: scene.registry)
        #expect(!ok(r), "\(action)")
        #expect(!errorText(r).isEmpty)
        #expect(scene.nothingExecuted, "\(action)")
    }
    // A missing action dict still answers with the op_id.
    let scene = FakeScene()
    let r = await scene.executor().perform(["op_id": "op-x"], registry: scene.registry)
    #expect(r["op_id"] as? String == "op-x")
    #expect(!ok(r))
}

@Test @MainActor func navigateStillRejectsNonHTTP() async throws {
    for bad in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:com.apple.preference.security",
                "smb://server/share", "https://", ""] {
        let scene = FakeScene()
        let r = await scene.executor().perform(act(["type": "navigate", "url": bad]), registry: scene.registry)
        #expect(!ok(r), "\(bad)")
        #expect(scene.system.all.isEmpty, "\(bad)")
    }
    let scene = FakeScene()
    let r = await scene.executor().perform(act(["type": "navigate", "url": "https://example.com/"]), registry: scene.registry)
    #expect(ok(r))
    #expect(scene.system.all == ["open:https://example.com/"])
}

@Test func keyComboParsing() async {
    let us = USTestLayout()
    func code(_ c: String) async -> CGKeyCode? { await SyntheticEvents.resolve(c, layout: us)?.keyCode }
    #expect(await code("cmd+shift+4") == 21)
    #expect(await code("return") == 36)
    #expect(await code("escape") == 53)
    #expect(await code("pagedown") == 121)
    #expect(await code("f12") == 111)
    #expect(await code("f20") == 90)
    #expect(await code("ctrl+option+forward_delete") == 117)
    #expect(await code("cmd+/") == 44)
    // "#" is shift+3 on US: shift is added.
    let hash = await SyntheticEvents.resolve("cmd+#", layout: us)
    #expect(hash?.keyCode == 20)
    let shifted = hash?.flags.contains(.maskShift) ?? false
    #expect(shifted)
    #expect(KeyVocabulary.parse("cmd") == nil)
    #expect(KeyVocabulary.parse("cmd+a+b") == nil)
    #expect(KeyVocabulary.parse("hyper+a") == nil)
    #expect(KeyVocabulary.parse("alt+a") == nil)            // aliases are folded by the backend
    #expect(KeyVocabulary.parse("cmd+cmd+a") == nil)
    #expect(KeyVocabulary.parse("a+cmd") == nil)
}

// MARK: - Real AX on an in-process window (trust-gated)

/// Real-AX executor tests edit and press real (invisible) controls in this
/// process. An in-process `AXUIElementPerformAction` stops the test runner's
/// main run loop (the runner then exits silently), so they are opt-in:
/// `AIAGENT_UI_AX_TESTS=1 swift test --filter LiveActionExecutorAXTests`.
let axTestsOptedIn = ProcessInfo.processInfo.environment["AIAGENT_UI_AX_TESTS"] == "1"

final class PressCounter: NSObject {
    var hits = 0
    @objc func hit(_ sender: Any?) { hits += 1 }
}

@Suite(.serialized,
       .enabled(if: axTestsOptedIn, "opt-in: set AIAGENT_UI_AX_TESTS=1 (real in-process AX actions)"),
       .enabled(if: AXIsProcessTrusted(), "test process is not trusted for Accessibility"))
@MainActor
struct LiveActionExecutorAXTests {
    private func executor(poster: RecordingPoster, cursor: FakeCursor) -> LiveActionExecutor {
        var ex = LiveActionExecutor()
        ex.events = poster
        ex.cursor = cursor
        ex.ownPid = 1                    // the in-process test window is the "target app"
        ex.ownsPoint = { _ in false }
        ex.frontmostPid = { getpid() }
        ex.targetPid = { getpid() }
        ex.activate = { _, _ in true }      // never activates anything
        ex.openURL = { _, _ in false }
        ex.openApp = { _, _ in "disabled in tests" }
        ex.runShell = { _, _ in .failed("disabled in tests") }
        return ex
    }

    private func perform(_ ex: LiveActionExecutor, _ action: [String: Any],
                         _ registry: ElementRegistry) async -> [String: Any] {
        await ex.perform(["op_id": "t", "action": action, "expires_at_ms": farFutureMs, "perceive_id": registry.epoch],
                         registry: registry)
    }

    @Test func replaceSelectionEditsExactRange() async throws {
        let field = NSTextField(frame: NSRect(x: 20, y: 200, width: 240, height: 24))
        field.stringValue = "Hello world"
        let host = AXTestWindow(views: [field])
        defer { host.close() }
        #expect(host.window.makeFirstResponder(field))
        let window = try #require(host.axWindow(), "test window not visible to AX")
        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: registry)
        let el = try #require(map.elements.first { $0.role == "AXTextField" })
        let poster = RecordingPoster()
        let ex = executor(poster: poster, cursor: FakeCursor())
        func text() -> String { (host.window.firstResponder as? NSText)?.string ?? field.stringValue }

        var r = await perform(ex, ["type": "select_text", "element_id": el.id, "range": [6, 5]], registry)
        #expect(ok(r), "\(r)")
        r = await perform(ex, ["type": "type_text", "element_id": el.id, "text": "there", "mode": "replace_selection"], registry)
        #expect(ok(r), "\(r)")
        #expect(r["used"] as? String == "ax")
        #expect(text() == "Hello there")
        let after = try #require(r["after"] as? [String: Any])
        #expect(after["value"] as? String == "Hello there")

        // insert at the caret: select "Hello", insert "," after it.
        r = await perform(ex, ["type": "select_text", "element_id": el.id, "match": "Hello"], registry)
        #expect(ok(r))
        r = await perform(ex, ["type": "type_text", "element_id": el.id, "text": ",", "mode": "insert"], registry)
        #expect(ok(r))
        #expect(text() == "Hello, there")
        #expect(poster.events.isEmpty)
    }

    /// Last in the suite: the in-process press ends the runner afterwards.
    @Test func pressesButtonViaAXWithoutMovingCursor() async throws {
        let counter = PressCounter()
        let b = NSButton(title: "Press me", target: counter, action: #selector(PressCounter.hit(_:)))
        b.frame = NSRect(x: 20, y: 20, width: 120, height: 32)
        let host = AXTestWindow(views: [b])
        defer { host.close() }
        let window = try #require(host.axWindow(), "test window not visible to AX")
        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: registry)
        let el = try #require(map.elements.first { $0.label == "Press me" })

        let poster = RecordingPoster(), cursor = FakeCursor()
        let r = await perform(executor(poster: poster, cursor: cursor),
                              ["type": "click", "element_id": el.id, "expect_role": el.role, "expect_label": el.label],
                              registry)
        #expect(ok(r), "\(r)")
        #expect(r["used"] as? String == "ax")
        #expect(counter.hits == 1)
        #expect(poster.events.isEmpty)
        #expect(cursor.warps.isEmpty)
    }
}
#endif
