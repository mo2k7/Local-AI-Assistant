#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 9 fix round 3 (Ruling 70 + W2–W4 + U1). Fakes only: nothing captures
// the screen, reads another app or shows a window.

private func image() -> CGImage {
    let ctx = CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1440, height: 900))
    return ctx.makeImage()!
}

private let mainFrame = CGRect(x: 100, y: 100, width: 800, height: 600)

private func listing(_ frames: [CGRect] = [mainFrame], complete: Bool = true) -> AXWindowListing {
    AXWindowListing(windows: frames.enumerated().map { i, f in
        AXWindowListing.Entry(element: AXUIElementCreateApplication(950_000 + Int32(i)), frame: f)
    }, complete: complete)
}

private func shot(_ windows: [CapturedWindow]) -> LiveScreenshot {
    LiveScreenshot(image: image(), widthPt: 1440, heightPt: 900, scale: 2, windows: windows)
}

/// Successive window lists (the last one repeats).
final class Lists: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AXWindowListing]
    init(_ items: [AXWindowListing]) { self.items = items }
    func next() -> AXWindowListing {
        lock.lock(); defer { lock.unlock() }
        return items.count > 1 ? items.removeFirst() : items[0]
    }
}

final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private func provider(
    captured: [CapturedWindow] = [CapturedWindow(frame: mainFrame, layer: 0)],
    walked: [CGRect] = [mainFrame],
    windowLists: [AXWindowListing] = [listing()],
    treeReady: Bool = true,
    elementMap: @escaping @Sendable (pid_t, Int, ElementRegistry) -> ElementMap = { _, _, _ in ElementMap(elements: [], truncated: false, tier: "ax") },
    screenshot: (@Sendable (pid_t) async throws -> LiveScreenshot)? = nil,
    secureScan: (@Sendable (AXWindowListing) -> SecureFieldScan)? = nil
) -> ScreenStateProvider {
    let lists = Lists(windowLists)
    var p = ScreenStateProvider(
        screenshot: screenshot ?? { _ in shot(captured) },
        targetApp: { TargetApp(pid: 4242, name: "App", bundleID: "x.app") },
        enableTree: { _ in false },
        windowList: { _ in lists.next() },
        elementMap: elementMap,
        secureScan: secureScan ?? { _ in SecureFieldScan(frames: [], complete: true, walked: walked) },
        display: { DisplayGeometry(widthPt: 1440, heightPt: 900, scale: 2) },
        accessibilityTrusted: { true }
    )
    p.treeReady = { _ in treeReady }
    return p
}

private func imageSent(_ payload: [String: Any]) -> Bool {
    !((payload["screenshot_png_b64"] as? String) ?? "").isEmpty
}

// MARK: W1 — capture ⊆ scanned (Ruling 70)

@Test func unscannedLayerOneWindowDropsImage() async throws {
    for layer in [0, 1, 100] {
        let p = provider(captured: [CapturedWindow(frame: mainFrame, layer: 0),
                                    CapturedWindow(frame: CGRect(x: 950, y: 100, width: 200, height: 200), layer: layer)])
        let payload = try await p.capture(opId: "op", maxElements: 400)
        #expect(!imageSent(payload), "layer \(layer)")
        #expect(payload["error"] == nil)
    }
    // Edges off by 3 pt don't count as the walked frame either.
    let p = provider(captured: [CapturedWindow(frame: mainFrame.insetBy(dx: 3, dy: 0), layer: 0)])
    let payload = try await p.capture(opId: "op", maxElements: 400)
    #expect(!imageSent(payload))
}

@Test func largeHighLayerWindowDropsImage() async throws {
    let big = CapturedWindow(frame: CGRect(x: 0, y: 0, width: 1000, height: 300), layer: 101)    // wider than 50%
    let p = provider(captured: [CapturedWindow(frame: mainFrame, layer: 0), big])
    #expect(!imageSent(try await p.capture(opId: "op", maxElements: 400)))
    let wide = CapturedWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 500), layer: 200)    // taller than 50%
    let q = provider(captured: [CapturedWindow(frame: mainFrame, layer: 0), wide])
    #expect(!imageSent(try await q.capture(opId: "op", maxElements: 400)))
}

@Test func walkedSheetIsAllowedInImage() async throws {
    let sheet = CGRect(x: 250, y: 130, width: 500, height: 300)
    let p = provider(captured: [CapturedWindow(frame: mainFrame, layer: 0),
                                CapturedWindow(frame: sheet.offsetBy(dx: 1, dy: 1), layer: 0)],
                     walked: [mainFrame, sheet])
    #expect(imageSent(try await p.capture(opId: "op", maxElements: 400)))
}

@Test func smallTooltipLayerWindowAllowed() async throws {
    let tip = CapturedWindow(frame: CGRect(x: 400, y: 400, width: 200, height: 30), layer: 101)
    let p = provider(captured: [CapturedWindow(frame: mainFrame, layer: 0), tip])
    #expect(imageSent(try await p.capture(opId: "op", maxElements: 400)))
    // The pure rule itself.
    let display = CGSize(width: 1440, height: 900)
    #expect(ScreenStateProvider.captureIsCovered([tip], walked: [], display: display))
    #expect(!ScreenStateProvider.captureIsCovered([CapturedWindow(frame: tip.frame, layer: 100)], walked: [], display: display))
}

@Test func scanReportsWalkedWindowsAndSheets() {
    let tree = FakeAXTree()
    let field = tree.add(role: "AXTextField", frame: (300, 200, 100, 24))
    let sheet = tree.add(role: "AXSheet", frame: (250, 130, 500, 300), children: [field])
    let popover = tree.add(role: "AXPopover", frame: (600, 600, 120, 80))
    let group = tree.add(role: "AXGroup", frame: (110, 110, 50, 50))
    let win = tree.add(role: "AXWindow", frame: (100, 100, 800, 600), children: [sheet, popover, group])
    let scan = AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree)
    #expect(scan.complete)
    #expect(Set(scan.walked.map { [$0.minX, $0.minY, $0.width, $0.height] })
            == [[100, 100, 800, 600], [250, 130, 500, 300], [600, 600, 120, 80]])
}

// MARK: W2 — tree readiness

@Test func enableFailureOnChromiumSendsNoImage() async throws {
    let state = launchedState()
    // Every attribute set fails: attempted, not prepared.
    #expect(!AXEnablement.prepare(pid: 931, attributes: ["AXManualAccessibility"], deadline: nil, state: state,
                                  now: { 1_000 }) { _ in false })
    #expect(!AXEnablement.isTreeReady(pid: 931, kind: .chromium, state: state, now: 1_000))
    #expect(AXEnablement.isTreeReady(pid: 931, kind: .native, state: state, now: 1_000))
    // Through the provider: not ready ⇒ no image, elements still sent.
    let payload = try await provider(treeReady: false).capture(opId: "op", maxElements: 400)
    #expect(!imageSent(payload))
    #expect(payload["elements"] is [[String: Any]])
}

@Test func imageWithheldUntilTreeHadTimeToBuild() {
    let state = launchedState()
    let t0: TimeInterval = 1_000_000          // monotonic uptime seconds
    #expect(AXEnablement.prepare(pid: 932, attributes: ["AXManualAccessibility"], deadline: nil, state: state,
                                 now: { t0 }) { _ in true })
    #expect(!AXEnablement.isTreeReady(pid: 932, kind: .electron, state: state, now: t0 + 1.9))
    #expect(AXEnablement.isTreeReady(pid: 932, kind: .electron, state: state, now: t0 + 2.0))
    // Never prepared at all (e.g. a deadline cut it): not ready.
    #expect(!AXEnablement.isTreeReady(pid: 933, kind: .chromium, state: state, now: t0))
}

@Test func latePrepareInMapWithholdsImage() async throws {
    // The tree gets enabled only inside the element map (build(pid:) calls
    // prepare): readiness is checked AFTER the map, so this perceive has no image.
    let enabled = LockFlag()
    var p = provider(elementMap: { _, _, _ in enabled.set(); return ElementMap(elements: [], truncated: false, tier: "ax") })
    p.treeReady = { _ in !enabled.get() }      // freshly enabled ⇒ not ready yet
    #expect(!imageSent(try await p.capture(opId: "op", maxElements: 400)))
}

// MARK: W3 — window list completeness

@Test func windowFrameReadFailureMakesListingIncomplete() {
    for errors in [[kAXPositionAttribute: AXError.cannotComplete], [kAXSizeAttribute: AXError.failure]] {
        let tree = FakeAXTree()
        let w1 = tree.add(role: "AXWindow", frame: (100, 100, 400, 300))
        let w2 = tree.add(role: "AXWindow", frame: (600, 100, 300, 300), errors: errors)
        let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: [w1, w2] as CFArray])
        #expect(!AXElementMapBuilder.listWindows(app: app, reader: tree).complete)
    }
    // A window whose read fails outright, too.
    let tree = FakeAXTree()
    let ghost = AXUIElementCreateApplication(930_001)
    let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: [ghost] as CFArray])
    #expect(!AXElementMapBuilder.listWindows(app: app, reader: tree).complete)
}

@Test func tooManyWindowsMakesListingIncomplete() {
    let tree = FakeAXTree()
    let windows = (0..<33).map { i in tree.add(role: "AXWindow", frame: (Double(10 + i), 100, 300, 300)) }
    let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: windows as CFArray])
    #expect(!AXElementMapBuilder.listWindows(app: app, reader: tree).complete)
    let ok = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: Array(windows.prefix(32)) as CFArray])
    #expect(AXElementMapBuilder.listWindows(app: ok, reader: tree).complete)
}

@Test func windowListDeadlineMakesListingIncomplete() {
    let tree = FakeAXTree()
    let windows = (0..<10).map { i in tree.add(role: "AXWindow", frame: (Double(10 + i), 100, 300, 300)) }
    let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: windows as CFArray])
    tree.delay = 0.05
    let started = Date()
    let list = AXElementMapBuilder.listWindows(app: app, reader: tree, budget: 0.12)
    let elapsed = Date().timeIntervalSince(started)
    #expect(!list.complete)
    let limit = 0.12 + 0.25 + 0.1
    #expect(elapsed < limit)
    #expect(AXElementMapBuilder.windowListBudget == 0.3)
    #expect(AXEnablement.enableBudget == 0.3)
}

// MARK: W4 — windows changed during the capture

@Test func windowsChangedDuringCaptureDropsImage() async throws {
    let moved = mainFrame.offsetBy(dx: 40, dy: 0)
    let p = provider(windowLists: [listing(), listing([moved])])
    #expect(!imageSent(try await p.capture(opId: "op", maxElements: 400)))
    // Within 2 pt is the same set.
    let q = provider(windowLists: [listing(), listing([mainFrame.offsetBy(dx: 1.5, dy: 0)])])
    #expect(imageSent(try await q.capture(opId: "op", maxElements: 400)))
    // A window appeared.
    let r = provider(windowLists: [listing(), listing([mainFrame, CGRect(x: 0, y: 0, width: 50, height: 50)])])
    #expect(!imageSent(try await r.capture(opId: "op", maxElements: 400)))
}

// MARK: Minor — the scan starts before the capture completes

private func waitBriefly(_ s: DispatchSemaphore) -> Bool { s.wait(timeout: .now() + 1.0) == .success }

@Test func scanStartsBeforeCaptureCompletes() async throws {
    let scanStarted = DispatchSemaphore(value: 0)
    let captureSawScan = LockFlag()
    let p = provider(
        screenshot: { _ in
            if waitBriefly(scanStarted) { captureSawScan.set() }
            return shot([CapturedWindow(frame: mainFrame, layer: 0)])
        },
        secureScan: { _ in scanStarted.signal(); return SecureFieldScan(frames: [], complete: true, walked: [mainFrame]) }
    )
    _ = try await p.capture(opId: "op", maxElements: 400)
    #expect(captureSawScan.get())
}

// MARK: U1 — scrubIfURL fails closed

@Test func unparseableHttpTextIsStillStripped() {
    // An unterminated IPv6 literal makes URLComponents refuse these; they
    // must still be cut (user info, and everything from ? or #).
    let raw = "https://alice:pw@[bad/a?token=t0k&x=1#frag"
    let out = AXElementMapBuilder.scrubIfURL(raw)
    #expect(!out.contains("alice"))
    #expect(!out.contains("pw@"))
    #expect(!out.contains("t0k"))
    #expect(!out.contains("frag"))
    #expect(out == "https://[bad/a")
    let upper = AXElementMapBuilder.scrubIfURL("HTTP://u:p@[h/x?session=s")
    #expect(upper == "HTTP://[h/x")
}

@Test func nonHttpSchemeUserinfoStripped() {
    // Ruling 75: anything but a cleanly parsed http(s) URL loses its query
    // and fragment entirely.
    #expect(AXElementMapBuilder.scrubIfURL("postgres://admin:hunter2@db.internal:5432/app?sslmode=require&password=x")
            == "postgres://db.internal:5432/app")
    #expect(AXElementMapBuilder.scrubIfURL("wss://u:p@chat.example/socket?token=abc") == "wss://chat.example/socket")
    #expect(AXElementMapBuilder.scrubIfURL("smb://bob:pw@nas/share") == "smb://nas/share")
    #expect(AXElementMapBuilder.scrubIfURL("/Users/me/file.txt") == "/Users/me/file.txt")
    #expect(AXElementMapBuilder.scrubIfURL("just some words") == "just some words")
}

@Test func newSecretKeysRedacted() {
    for key in ["sid", "ticket", "pin", "csrf", "bearer", "cred", "nonce"] {
        let out = AXElementMapBuilder.scrubIfURL("https://x.example/p?\(key)=v4lue&q=1")
        #expect(out == "https://x.example/p?\(key)=REDACTED&q=1", "\(key): \(out)")
    }
}
// MARK: Ruling 75 follow-up

@Test func compoundSchemeUserinfoStripped() {
    #expect(AXElementMapBuilder.scrubIfURL("jdbc:mysql://u:p@h/db?password=x") == "jdbc:mysql://h/db")
    #expect(AXElementMapBuilder.scrubIfURL("git+ssh://git:tok@host/repo.git#main") == "git+ssh://host/repo.git")
}

@Test func embeddedUrlInTextScrubbed() {
    #expect(AXElementMapBuilder.scrubIfURL("see https://u:p@x.com/?token=1 now") == "see https://x.com/?token=REDACTED now")
    #expect(AXElementMapBuilder.scrubIfURL("open smb://bob:pw@nas/share?x=1 please") == "open smb://nas/share please")
    // No "://" at all: untouched, whitespace included.
    #expect(AXElementMapBuilder.scrubIfURL("  plain text, /Users/me/a.txt  ") == "  plain text, /Users/me/a.txt  ")
}

@Test func nonHttpWithWhitespaceStripped() {
    #expect(AXElementMapBuilder.scrubIfURL("postgres://admin:pw@db/app?password=x and more")
            == "postgres://db/app and more")
    #expect(AXElementMapBuilder.scrubIfURL("ws://a:b@h/s#frag\tnext") == "ws://h/s\tnext")
}

@Test func reusedPidIsNotTreatedAsPrepared() {
    let launch = LaunchDates()
    let state = AXEnablement.State(launchDate: { launch.date(for: $0) })
    let t0: TimeInterval = 2_000_000
    launch.set(941, Date(timeIntervalSince1970: 1_000))
    #expect(AXEnablement.prepare(pid: 941, attributes: ["AXManualAccessibility"], deadline: nil, state: state,
                                 now: { t0 }) { _ in true })
    #expect(AXEnablement.isTreeReady(pid: 941, kind: .chromium, state: state, now: t0 + 5))
    // The pid now belongs to a different process (different launch date).
    launch.set(941, Date(timeIntervalSince1970: 9_000))
    #expect(!AXEnablement.isPrepared(941, state: state))
    #expect(!AXEnablement.isTreeReady(pid: 941, kind: .chromium, state: state, now: t0 + 5))
    // Termination clears the entry too.
    launch.set(942, Date(timeIntervalSince1970: 1_000))
    #expect(AXEnablement.prepare(pid: 942, attributes: ["AXManualAccessibility"], deadline: nil, state: state,
                                 now: { t0 }) { _ in true })
    state.forget(942)
    #expect(!AXEnablement.isPrepared(942, state: state))
}

final class LaunchDates: @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [pid_t: Date] = [:]
    func set(_ pid: pid_t, _ d: Date) { lock.lock(); dates[pid] = d; lock.unlock() }
    func date(for pid: pid_t) -> Date? { lock.lock(); defer { lock.unlock() }; return dates[pid] }
}
#endif

#if os(macOS)
// MARK: Ruling 103 (2) — an unbuilt web area withholds the image

@Test func emptyWebAreaWithholdsImage() async throws {
    // Through the provider: the map reports an unbuilt web area ⇒ no image.
    let unbuilt = provider(elementMap: { _, _, _ in
        ElementMap(elements: [], truncated: false, tier: "ax", webAreaUnbuilt: true)
    })
    let payload = try await unbuilt.capture(opId: "op", maxElements: 400)
    #expect(!imageSent(payload))
    #expect(payload["elements"] is [[String: Any]])
    #expect(imageSent(try await provider().capture(opId: "op", maxElements: 400)))   // control

    // The walk flags a web area with no children, or whose children read failed.
    for variant in ["empty", "failed", "failedWithChildren", "built"] {
        let tree = FakeAXTree()
        let text = tree.add(role: "AXStaticText", value: "Hello", frame: (150, 150, 100, 20))
        let web = tree.add(role: "AXWebArea", title: "Page", frame: (110, 110, 700, 500),
                           children: variant == "built" || variant == "failedWithChildren" ? [text] : [],
                           errors: variant == "failed" ? [kAXChildrenAttribute: .cannotComplete] : [:])
        let win = tree.add(role: "AXWindow", title: "W", frame: (100, 100, 800, 600), children: [web])
        // "failedWithChildren": the children value comes back AND the read
        // reports an error for it (only the error marks it unbuilt).
        let reader: any AXAttributeReading = variant == "failedWithChildren"
            ? ChildrenErrorReader(base: tree, target: web) : tree
        let map = AXElementMapBuilder.build(window: win, menuBar: nil, registry: ElementRegistry(), reader: reader,
                                           screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let flagged = map.webAreaUnbuilt
        // (R36: no Bool == Bool inside #expect.)
        if variant == "built" { #expect(!flagged, "\(variant)") } else { #expect(flagged, "\(variant)") }
    }
}
#endif

#if os(macOS)
// MARK: Ruling 103 follow-up — the scan sees web areas the capped map misses

@Test func emptyWebAreaBeyondMapCapStillWithholdsImage() async throws {
    let tree = FakeAXTree()
    var kids: [AXUIElement] = []
    for i in 0..<420 {                                   // more than the map's 400 cap
        kids.append(tree.add(role: "AXButton", title: "B\(i)", frame: (110 + Double(i % 20) * 30, 110 + Double(i / 20) * 20, 25, 15),
                             actions: ["AXPress"]))
    }
    let web = tree.add(role: "AXWebArea", title: "Page", frame: (110, 560, 700, 100), children: [])
    let win = tree.add(role: "AXWindow", title: "W", frame: (100, 100, 800, 600), children: kids + [web])
    let map = AXElementMapBuilder.build(window: win, menuBar: nil, maxElements: 400, registry: ElementRegistry(),
                                        reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let mapFlag = map.webAreaUnbuilt
    #expect(!mapFlag)                                   // the map never reached it
    #expect(map.truncated)
    let scan = AXElementMapBuilder.secureFieldScan(windows: [win], budget: 2.0, reader: tree)
    #expect(scan.complete)
    let scanFlag = scan.unbuiltWebArea
    #expect(scanFlag)                                   // the uncapped scan did
    // Through the provider: the scan's flag alone withholds the image.
    let p = provider(secureScan: { _ in
        var s = SecureFieldScan(frames: [], complete: true, walked: [mainFrame])
        s.unbuiltWebArea = true
        return s
    })
    let payload = try await p.capture(opId: "op", maxElements: 400)
    #expect(!imageSent(payload))
    #expect(imageSent(try await provider().capture(opId: "op", maxElements: 400)))   // control
}
#endif

#if os(macOS)
/// Returns `base`'s values, but reports an error for `target`'s children even
/// though their value came back (a partial read).
struct ChildrenErrorReader: AXAttributeReading, @unchecked Sendable {
    let base: FakeAXTree
    let target: AXUIElement
    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        let result = base.read(element, attributes)
        guard CFEqual(element, target), attributes.contains(kAXChildrenAttribute),
              case let .values(v, errors) = result else { return result }
        var errs = errors
        errs[kAXChildrenAttribute] = .cannotComplete
        return .values(v, errors: errs)
    }
    func actionNames(_ element: AXUIElement) -> [String] { base.actionNames(element) }
}
#endif
