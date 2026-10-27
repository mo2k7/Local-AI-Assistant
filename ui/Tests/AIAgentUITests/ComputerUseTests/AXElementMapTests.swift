#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import AIAgentApp

// Accessibility element map (Task 8). Every test builds its own in-process
// NSWindow and reads it through the real AX API. Nothing here reads another
// app, moves the mouse or posts events.
//
// The AX suite is skipped (visibly, as "skipped") when the test process is not
// trusted for Accessibility; grant the terminal running `swift test`
// Accessibility access to run it. Its windows are invisible and click-through
// (alpha 0, ignoresMouseEvents, no shadow, transient), never key or main, and
// always ordered out and closed in a `defer` (Ruling 46). The same security
// properties are also covered without AX trust in AXElementMapFakeTreeTests.

// MARK: - Test host

/// Records every AX request so tests can prove what the builder did NOT read.
final class RecordingAXReader: AXAttributeReading, @unchecked Sendable {
    let base: any AXAttributeReading
    /// Called before each request; return a value to override the real read.
    var intercept: ((AXUIElement, [String]) -> AXReadResult?)?
    private(set) var requests: [(element: AXUIElement, attributes: [String])] = []
    private(set) var actionRequests: [AXUIElement] = []

    init(base: any AXAttributeReading = LiveAXReader(perCallTimeout: 0.25)) {
        self.base = base
    }

    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        requests.append((element, attributes))
        if let forced = intercept?(element, attributes) { return forced }
        return base.read(element, attributes)
    }

    func actionNames(_ element: AXUIElement) -> [String] {
        actionRequests.append(element)
        return base.actionNames(element)
    }

    func attributesRequested(for element: AXUIElement) -> Set<String> {
        Set(requests.filter { CFEqual($0.element, element) }.flatMap(\.attributes))
    }
}

@MainActor
final class AXTestWindow {
    private static var launched = false

    let window: NSWindow
    let title: String

    /// A titled window placed on the main screen, holding `views` at the given
    /// content-view frames (bottom-left origin, AppKit coordinates).
    init(size: NSSize = NSSize(width: 520, height: 360), views: [NSView]) {
        Self.launchOnce()
        title = "AXElementMapTests-\(UUID().uuidString.prefix(8))"
        window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: size.width, height: size.height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = title
        // Never visible or clickable for the owner (Ruling 46): fully
        // transparent, click-through, no shadow, kept out of window cycling.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.transient, .ignoresCycle]
        for view in views { window.contentView?.addSubview(view) }
        // AX lists only windows that are ordered in; never made key or main.
        window.orderFrontRegardless()
    }

    /// AX needs a launched NSApplication. The policy is `.prohibited`: no Dock
    /// icon, no menu bar, and the test process can never become active or take
    /// keyboard focus from the owner (Ruling 46). Nothing here calls activate.
    private static func launchOnce() {
        guard !launched else { return }
        launched = true
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
    }

    /// This window's AX element, found by title among the test process's windows.
    func axWindow(within seconds: TimeInterval = 15) -> AXUIElement? {
        // Cold SwiftPM/AppKit accessibility registration can take several seconds.
        // Pump only this test process's run loop until AX exposes the real fixture;
        // never activate it or substitute a fake element. Assertions retain their
        // original traversal budgets after this bounded fixture-readiness wait.
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            let app = AXUIElementCreateApplication(getpid())
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
               let windows = raw as? [AXUIElement] {
                if let found = windows.first(where: { element in
                    var t: CFTypeRef?
                    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &t)
                    return (t as? String) == title
                }) { return found }
            }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        } while Date() < deadline
        return nil
    }

    func close() { window.orderOut(nil); window.close() }
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
    return raw as? String
}

private func button(_ title: String, _ frame: NSRect) -> NSButton {
    let b = NSButton(title: title, target: nil, action: nil)
    b.frame = frame
    return b
}

// MARK: - Can this runner read its own windows through AX?

/// Trust alone isn't enough: a runner can be trusted for Accessibility yet get no AX windows
/// for its own process. Each AX test then spun the main run loop for its full 15 s fixture wait
/// (8 tests: about 2 minutes), starving every other @MainActor test in the run. The suite now
/// runs only where AX really reads the runner's windows: probed once (trust, then one probe
/// window with the same 15 s cold-start allowance), and otherwise skipped, visibly, with why.
enum AXRunnerAccess {
    // The probe uses only raw system AX calls on the runner's own pid (AXUIElementCreateApplication
    // and attribute copies, through AXTestWindow.axWindow), never AXElementMap or other code under
    // test: a bug there must fail the suite, never turn it into a skip (pinned below).

    /// nil when the AX suite can run; otherwise why it's skipped. The window probe runs only
    /// for a trusted runner.
    @MainActor
    static func skipReason(trusted: Bool, seesOwnWindow: @MainActor () -> Bool) -> String? {
        guard trusted else { return "the test runner is not trusted for Accessibility" }
        guard seesOwnWindow() else { return "Accessibility can't see the test runner's own windows" }
        return nil
    }

    /// The live answer, computed once for the whole run.
    @MainActor static let liveSkipReason: String? = {
        let reason = skipReason(trusted: AXIsProcessTrusted()) {
            let probe = AXTestWindow(views: [])
            defer { probe.close() }
            return probe.axWindow() != nil
        }
        if let reason { print("AXElementMapTests skipped: \(reason).") }
        return reason
    }()

    static func canRun() async -> Bool {
        await MainActor.run { liveSkipReason == nil }
    }
}

@Suite("Accessibility gate for the AX suite")
@MainActor
struct AXRunnerAccessTests {
    @Test func theAXSuiteRunsOnlyWhereAXReadsTheRunnersOwnWindows() {
        var probed = 0
        #expect(AXRunnerAccess.skipReason(trusted: false) { probed += 1; return true }
                == "the test runner is not trusted for Accessibility")
        #expect(probed == 0)                                     // no probe window when untrusted
        #expect(AXRunnerAccess.skipReason(trusted: true) { probed += 1; return false }
                == "Accessibility can't see the test runner's own windows")
        #expect(AXRunnerAccess.skipReason(trusted: true) { probed += 1; return true } == nil)
        #expect(probed == 2)
    }

    @Test func theGateNeverDependsOnTheCodeUnderTest() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath), encoding: .utf8)
        func body(from start: String, to end: String) throws -> String {
            let head = try #require(source.range(of: start))
            let tail = try #require(source.range(of: end, range: head.upperBound..<source.endIndex))
            return String(source[head.lowerBound..<tail.lowerBound])
        }
        let gate = try body(from: "enum AXRunnerAccess {", to: "\n}\n")
        let probe = try body(from: "    func axWindow(within seconds:", to: "\n    }\n")
        #expect(probe.contains("AXUIElementCreateApplication(getpid())"))
        #expect(probe.contains("AXUIElementCopyAttributeValue"))
        // The identifiers the code uses (comments aside): a whole-name match, so the suite's own
        // name (AXElementMapTests) isn't mistaken for the type under test.
        func identifiers(_ code: String) -> Set<String> {
            let lines = code.split(separator: "\n").filter {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }
            return Set(lines.joined(separator: "\n")
                .split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).map(String.init))
        }
        for underTest in ["AXElementMap", "AXElementMapBuilder", "LiveAXReader", "AXAttributeReading"] {
            #expect(!identifiers(gate).contains(underTest), "the gate uses \(underTest)")
            #expect(!identifiers(probe).contains(underTest), "the probe uses \(underTest)")
        }
    }

    @Test func theAXSuiteIsGatedByTheLiveProbe() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath), encoding: .utf8)
        #expect(source.contains(".enabled(\"needs Accessibility to read the test runner's own windows\") "
                                + "{ await AXRunnerAccess.canRun() }"))
    }
}

// MARK: - AX suite (in-process window)

@Suite(.serialized,
       .enabled("needs Accessibility to read the test runner's own windows") { await AXRunnerAccess.canRun() })
@MainActor
struct AXElementMapTests {

    @Test func elementMapListsButtonFieldAndLabels() throws {
        let label = NSTextField(labelWithString: "Name:")
        label.frame = NSRect(x: 20, y: 300, width: 80, height: 22)
        let field = NSTextField(frame: NSRect(x: 110, y: 300, width: 200, height: 24))
        field.stringValue = "Alice"
        field.placeholderString = "Your name"
        let save = button("Save", NSRect(x: 20, y: 20, width: 100, height: 32))
        let offscreen = button("Hidden", NSRect(x: -400, y: 20, width: 100, height: 32))
        let host = AXTestWindow(views: [label, field, save, offscreen])
        defer { host.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: registry)

        #expect(!map.truncated)
        #expect(map.tier == "ax")
        #expect(map.elements.map(\.id) == Array(1...map.elements.count))

        let win = try #require(map.elements.first)
        #expect(win.role == "AXWindow")
        #expect(win.label == host.title)

        let saveEl = try #require(map.elements.first { $0.role == "AXButton" && $0.label == "Save" })
        #expect(saveEl.actions.contains("AXPress"))
        #expect(saveEl.enabled)
        #expect(!saveEl.secure)
        // Frame is in screen points with a top-left origin: compare with the
        // button's AppKit screen rect flipped against the primary display
        // (AX pads bezel buttons by a point or two).
        #expect(saveEl.frame.count == 4)
        let appKitRect = host.window.convertToScreen(save.convert(save.bounds, to: nil))
        let primaryHeight = try #require(NSScreen.screens.first).frame.height
        let expected = [appKitRect.minX, primaryHeight - appKitRect.maxY, appKitRect.width, appKitRect.height]
        for (got, want) in zip(saveEl.frame, expected) {
            #expect(abs(got - Double(want)) <= 4, "Save frame \(saveEl.frame) vs \(expected)")
        }

        let fieldEl = try #require(map.elements.first { $0.role == "AXTextField" && $0.value == "Alice" })
        #expect(!fieldEl.secure)

        let labelEl = try #require(map.elements.first { $0.role == "AXStaticText" && $0.label == "Name:" })
        #expect(labelEl.value == "Name:")

        // Visible-only: the button laid out left of the window is not listed.
        #expect(!map.elements.contains { $0.label == "Hidden" })

        // Frames are AX screen points (top-left origin) inside the window frame.
        let winRect = CGRect(x: win.frame[0], y: win.frame[1], width: win.frame[2], height: win.frame[3])
        for el in map.elements {
            let r = CGRect(x: el.frame[0], y: el.frame[1], width: el.frame[2], height: el.frame[3])
            #expect(r.intersects(winRect), "element \(el.id) \(el.role) outside window")
        }
    }

    @Test func secureFieldValueIsNeverRead() throws {
        let secret = "hunter2-correct-horse"
        let secure = NSSecureTextField(frame: NSRect(x: 20, y: 200, width: 200, height: 24))
        secure.stringValue = secret
        let plain = NSTextField(frame: NSRect(x: 20, y: 260, width: 200, height: 24))
        plain.stringValue = "visible text"
        let host = AXTestWindow(views: [secure, plain])
        defer { host.close() }
        // Being edited: the field editor is live inside the secure field.
        #expect(host.window.makeFirstResponder(secure))
        #expect(host.window.firstResponder is NSText)
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        let spy = RecordingAXReader()
        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: registry, reader: spy)

        let secureEl = try #require(map.elements.first { $0.secure })
        #expect(secureEl.value == "")
        #expect(secureEl.textSelection == nil)
        #expect(secureEl.role == "AXSecureTextField" || secureEl.subrole == "AXSecureTextField")

        // The proof: no value-bearing attribute was ever requested for it.
        let secureAX = try #require(registry.resolve(secureEl.id))
        let asked = spy.attributesRequested(for: secureAX)
        #expect(!asked.isEmpty)
        let forbidden: Set<String> = [
            "AXValue", "AXSelectedText", "AXSelectedTextRange", "AXSelectedTextRanges",
            "AXNumberOfCharacters", "AXVisibleCharacterRange", "AXStringForRange",
            "AXAttributedStringForRange",
        ]
        #expect(asked.isDisjoint(with: forbidden), "secure field was asked for \(asked.intersection(forbidden))")

        // The non-secure field next to it is read normally.
        let plainEl = try #require(map.elements.first { $0.value == "visible text" })
        let plainAX = try #require(registry.resolve(plainEl.id))
        #expect(spy.attributesRequested(for: plainAX).contains("AXValue"))

        // And the secret never reaches the wire.
        let json = String(decoding: try JSONEncoder().encode(map.elements), as: UTF8.self)
        #expect(!json.contains(secret))
    }

    @Test func elementMapRespectsCapsAndTimeout() throws {
        // 600 buttons in 20 pt cells, all inside the window, so only the cap cuts.
        var views: [NSView] = []
        for i in 0..<600 {
            let col = i % 30, row = i / 30
            views.append(button("b\(i)", NSRect(x: 10 + col * 20, y: 10 + row * 20, width: 18, height: 18)))
        }
        let host = AXTestWindow(size: NSSize(width: 640, height: 440), views: views)
        defer { host.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        // Cap.
        let registry = ElementRegistry()
        let capped = AXElementMapBuilder.build(window: axWindow, menuBar: nil, maxElements: 400, registry: registry)
        #expect(capped.elements.count == 400)
        #expect(capped.truncated)
        #expect(capped.elements.map(\.id) == Array(1...400))
        #expect(registry.count == 400)

        // Depth cap: depth 0 keeps only the window and flags the cut.
        let shallow = AXElementMapBuilder.build(window: axWindow, menuBar: nil, maxDepth: 0, registry: ElementRegistry())
        #expect(shallow.elements.count == 1)
        #expect(shallow.truncated)

        // Time budget: a tree that answers slowly still returns within budget, flagged.
        let slow = RecordingAXReader()
        slow.intercept = { _, _ in Thread.sleep(forTimeInterval: 0.01); return nil }
        let started = Date()
        let budgeted = AXElementMapBuilder.build(
            window: axWindow, menuBar: nil, budget: 0.2, registry: ElementRegistry(), reader: slow
        )
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 0.6, "build took \(elapsed)s with a 0.2s budget")
        #expect(budgeted.truncated)
        #expect(budgeted.elements.count < 400)
        #expect(!budgeted.elements.isEmpty)

        // A call that times out (kAXErrorCannotComplete, what a hung app returns
        // after the per-call messaging timeout) drops that element and flags it.
        let hung = RecordingAXReader()
        hung.intercept = { element, _ in
            axString(element, "AXRole") == "AXButton" && axString(element, "AXTitle") == "b7"
                ? .failed(.cannotComplete) : nil
        }
        let partial = AXElementMapBuilder.build(window: axWindow, menuBar: nil, maxElements: 1000, registry: ElementRegistry(), reader: hung)
        #expect(partial.truncated)
        #expect(!partial.elements.contains { $0.label == "b7" })
        #expect(partial.elements.contains { $0.label == "b8" })
    }

    @Test func idsResolveBackToSameElement() throws {
        let a = button("Alpha", NSRect(x: 20, y: 20, width: 100, height: 32))
        let b = button("Beta", NSRect(x: 140, y: 20, width: 100, height: 32))
        let field = NSTextField(frame: NSRect(x: 20, y: 80, width: 200, height: 24))
        field.stringValue = "Gamma"
        let host = AXTestWindow(views: [a, b, field])
        defer { host.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: registry)
        #expect(registry.count == map.elements.count)
        for el in map.elements {
            let ax = try #require(registry.resolve(el.id), "id \(el.id) did not resolve")
            #expect(axString(ax, "AXRole") == el.role)
        }
        let beta = try #require(map.elements.first { $0.label == "Beta" })
        let betaAX = try #require(registry.resolve(beta.id))
        #expect(axString(betaAX, "AXTitle") == "Beta")
        // The single-element read preserves every element field. Only the map
        // has actual traversal ancestry: a point read must not invent it.
        let pointRead = try #require(AXElementMapBuilder.describe(betaAX, id: beta.id))
        #expect(beta.ancestry == ["AXWindow"])
        #expect(pointRead.ancestry.isEmpty)
        var expectedPointRead = beta
        expectedPointRead.ancestry = []
        #expect(pointRead == expectedPointRead)
        #expect(registry.resolve(0) == nil)
        #expect(registry.resolve(map.elements.count + 1) == nil)

        // Ids are per perceive: a second build resets the registry and
        // re-assigns from 1 in traversal order.
        let again = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: registry)
        #expect(again.elements.map(\.id) == map.elements.map(\.id))
        #expect(again.elements.map(\.label) == map.elements.map(\.label))
        #expect(registry.count == again.elements.count)
    }

    @Test func buildByPidReadsTheFrontmostWindow() throws {
        let host = AXTestWindow(views: [button("Only", NSRect(x: 20, y: 20, width: 100, height: 32))])
        defer { host.close() }
        _ = try #require(host.axWindow(), "test window not visible to AX")

        // The test process is an accessory app: no focused/main window and no
        // menu bar, so this exercises the first-on-screen-window fallback.
        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(pid: getpid(), registry: registry)
        #expect(!map.elements.isEmpty)
        #expect(map.elements.first?.role == "AXWindow")
        #expect(map.windowTitle == map.elements.first?.label)
        #expect(map.url == "")
        #expect(map.elements.map(\.id) == Array(1...map.elements.count))
        #expect(registry.count == map.elements.count)
        #expect(map.tier == "ax")
    }

    @Test func subroleReadErrorIsTreatedAsSecure() throws {
        let field = NSTextField(frame: NSRect(x: 20, y: 200, width: 200, height: 24))
        field.stringValue = "maybe-a-password"
        let host = AXTestWindow(views: [field])
        defer { host.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        // The subrole read fails (not "no value": a real error), so the builder
        // cannot know the field is not a password field. It must fail closed.
        let live = LiveAXReader(perCallTimeout: 0.25)
        let spy = RecordingAXReader(base: live)
        spy.intercept = { element, attributes in
            guard attributes.contains("AXSubrole"), axString(element, "AXRole") == "AXTextField",
                  case let .values(v, errors) = live.read(element, attributes) else { return nil }
            var stripped = v
            stripped["AXSubrole"] = nil
            var errs = errors
            errs["AXSubrole"] = .cannotComplete
            return .values(stripped, errors: errs)
        }
        let registry = ElementRegistry()
        let map = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: registry, reader: spy)

        let el = try #require(map.elements.first { $0.role == "AXTextField" })
        #expect(el.secure)
        #expect(el.value == "")
        #expect(el.textSelection == nil)
        let ax = try #require(registry.resolve(el.id))
        let asked = spy.attributesRequested(for: ax)
        #expect(!asked.contains("AXValue"))
        #expect(!asked.contains("AXSelectedTextRange"))
        let json = String(decoding: try JSONEncoder().encode(map.elements), as: UTF8.self)
        #expect(!json.contains("maybe-a-password"))
    }

    @Test func secureFieldDescendantsNeverRead() throws {
        let secure = NSSecureTextField(frame: NSRect(x: 20, y: 200, width: 200, height: 24))
        secure.stringValue = "pw"
        let host = AXTestWindow(views: [secure])
        defer { host.close() }
        // A second window supplies a real text element to graft under the
        // secure field (web password inputs can carry text children).
        let leaky = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        leaky.stringValue = "child-secret-text"
        let other = AXTestWindow(views: [leaky])
        defer { other.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")
        let otherWindow = try #require(other.axWindow(), "second window not visible to AX")
        var rawKids: CFTypeRef?
        AXUIElementCopyAttributeValue(otherWindow, kAXChildrenAttribute as CFString, &rawKids)
        let child = try #require((rawKids as? [AXUIElement])?.first { axString($0, "AXRole") == "AXTextField" })

        let live = LiveAXReader(perCallTimeout: 0.25)
        let spy = RecordingAXReader(base: live)
        var grafts = 0
        spy.intercept = { element, attributes in
            guard attributes.contains("AXChildren"), axString(element, "AXSubrole") == "AXSecureTextField",
                  case let .values(v, errors) = live.read(element, attributes) else { return nil }
            grafts += 1
            var grafted = v
            grafted["AXChildren"] = [child] as CFArray
            return .values(grafted, errors: errors)
        }
        let map = AXElementMapBuilder.build(window: axWindow, menuBar: nil, registry: ElementRegistry(), reader: spy)

        #expect(map.elements.contains { $0.secure })
        #expect(grafts > 0, "the graft intercept never fired")
        // The secure subtree is skipped: its descendant is never asked anything.
        #expect(spy.attributesRequested(for: child).isEmpty)
        let json = String(decoding: try JSONEncoder().encode(map.elements), as: UTF8.self)
        #expect(!json.contains("child-secret-text"))
    }

    @Test func hungAppIsReportedTruncatedNotEmptyCanvas() throws {
        let app = AXUIElementCreateApplication(getpid())
        let hung = RecordingAXReader()
        hung.intercept = { element, _ in CFEqual(element, app) ? .failed(.cannotComplete) : nil }
        let map = AXElementMapBuilder.build(pid: getpid(), registry: ElementRegistry(), reader: hung)
        #expect(map.elements.isEmpty)
        #expect(map.truncated)
    }

    @Test func tierSamplerStopsAtDeadline() throws {
        var views: [NSView] = []
        for i in 0..<40 { views.append(button("t\(i)", NSRect(x: 10 + (i % 10) * 40, y: 10 + (i / 10) * 30, width: 36, height: 24))) }
        let host = AXTestWindow(views: views)
        defer { host.close() }
        let axWindow = try #require(host.axWindow(), "test window not visible to AX")

        // Every element claims to be a text-free group and answers slowly.
        let slow = RecordingAXReader()
        slow.intercept = { element, attributes in
            Thread.sleep(forTimeInterval: 0.02)
            var kids: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &kids)
            var v: [String: AnyObject] = ["AXRole": "AXGroup" as NSString]
            if let kids { v["AXChildren"] = kids }
            return .values(v, errors: [:])
        }
        let started = Date()
        let tier = AXEnablement.tier(focused: axWindow, reader: slow, deadline: Date().addingTimeInterval(0.15))
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 0.4, "sampler took \(elapsed)s past a 0.15s deadline")
        #expect(tier == "ax")   // out of time: no verdict, keep the AX tier
    }
}

// MARK: - Wire shape and pure helpers (no AX needed)

private func fixtureURL(_ name: String) -> URL {
    // ui/Tests/AIAgentUITests/ComputerUseTests/<this file> → repo root
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/computer_use/\(name)")
}

@Test func liveElementRoundTripsProtocolFixtureKeyForKey() throws {
    for name in ["screen_state_textedit.json", "screen_state_chrome_truncated.json"] {
        let data = try Data(contentsOf: fixtureURL(name))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawElements = try #require(root["elements"] as? [[String: Any]])
        let decoded = try JSONDecoder().decode(
            [LiveElement].self, from: JSONSerialization.data(withJSONObject: rawElements)
        )
        #expect(decoded.count == rawElements.count)
        for (raw, element) in zip(rawElements, decoded) {
            let encoded = try #require(
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(element)) as? [String: Any]
            )
            #expect(Set(encoded.keys) == Set(raw.keys), "\(name) element \(element.id)")
            #expect(NSDictionary(dictionary: encoded).isEqual(to: raw), "\(name) element \(element.id)")
            #expect(NSDictionary(dictionary: element.wirePayload).isEqual(to: raw), "\(name) element \(element.id)")
        }
    }
}

@Test func noWindowMeansCanvasTierAndEmptyRegistry() {
    let registry = ElementRegistry()
    let map = AXElementMapBuilder.build(window: nil, menuBar: nil, registry: registry)
    #expect(map.elements.isEmpty)
    #expect(!map.truncated)
    #expect(map.tier == "canvas")
    #expect(registry.count == 0)
}

@Test func nullTextSelectionIsEncodedExplicitly() throws {
    let el = LiveElement(
        id: 1, role: "AXButton", subrole: "", label: "OK", value: "",
        frame: [1, 2, 3, 4], enabled: true, focused: false, selected: false, secure: false,
        textSelection: nil, actions: ["AXPress"]
    )
    let obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(el)) as? [String: Any])
    #expect(obj["text_selection"] is NSNull)
    #expect(el.wirePayload["text_selection"] is NSNull)
}

@Test func valueTextIsCappedAt200Characters() {
    #expect(AXElementMapBuilder.wireValue(String(repeating: "x", count: 500) as NSString).count == 200)
    #expect(AXElementMapBuilder.wireValue(NSNumber(value: 1)) == "1")
    #expect(AXElementMapBuilder.wireValue(kCFBooleanFalse) == "0")
    #expect(AXElementMapBuilder.wireValue(nil) == "")
    // Capped by Unicode scalars so the backend's len() never exceeds 200.
    let family = String(repeating: "👨‍👩‍👧", count: 100)
    #expect(AXElementMapBuilder.wireValue(family as NSString).unicodeScalars.count == 200)
}

@Test func canvasTierWhenFocusedWebAreaOrGroupHasNoText() {
    #expect(AXEnablement.tier(focusedRole: "AXWebArea", descendantRoles: ["AXGroup", "AXGroup"]) == "canvas")
    #expect(AXEnablement.tier(focusedRole: "AXGroup", descendantRoles: []) == "canvas")
    #expect(AXEnablement.tier(focusedRole: "AXWebArea", descendantRoles: ["AXGroup", "AXStaticText"]) == "ax")
    #expect(AXEnablement.tier(focusedRole: "AXGroup", descendantRoles: ["AXTextArea"]) == "ax")
    #expect(AXEnablement.tier(focusedRole: "AXTextArea", descendantRoles: []) == "ax")
    #expect(AXEnablement.tier(focusedRole: nil, descendantRoles: []) == "ax")
}

@Test func enablementTargetsChromiumAndElectronOnly() throws {
    #expect(AXEnablement.kind(bundleID: "com.google.Chrome", bundleURL: nil) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.brave.Browser", bundleURL: nil) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.apple.TextEdit", bundleURL: nil) == .native)
    #expect(AXEnablement.kind(bundleID: nil, bundleURL: nil) == .native)

    let fake = FileManager.default.temporaryDirectory
        .appendingPathComponent("AXEnablementTests-\(UUID().uuidString)/Fake.app")
    try FileManager.default.createDirectory(
        at: fake.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: fake.deletingLastPathComponent()) }
    #expect(AXEnablement.kind(bundleID: "com.example.slackish", bundleURL: fake) == .electron)
    #expect(AXEnablement.attributes(for: .chromium) == ["AXManualAccessibility", "AXEnhancedUserInterface"])
    #expect(AXEnablement.attributes(for: .electron) == ["AXManualAccessibility"])
    #expect(AXEnablement.attributes(for: .native).isEmpty)
}
#endif
