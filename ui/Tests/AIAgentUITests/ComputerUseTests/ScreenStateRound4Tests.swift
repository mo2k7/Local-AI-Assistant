#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Task 9 fix round 4 (L1–L4 + minors). Pure functions and fakes only: no
// screen is read and no window is shown.

// MARK: L1 — userinfo up to the LAST "@"

@Test func userinfoWithAtSignFullyStripped() {
    #expect(AXElementMapBuilder.scrubIfURL("postgres://admin:p@ssw0rd@db:5432/app") == "postgres://db:5432/app")
    #expect(AXElementMapBuilder.scrubIfURL("see jdbc:mysql://u:a@b@c@h:3306/x?pw=1 now")
            == "see jdbc:mysql://h:3306/x now")
    let http = AXElementMapBuilder.scrubIfURL("https://u:p@ss@example.com/x")
    #expect(!http.contains("ss@"), "\(http)")
    #expect(!http.contains("u:p"), "\(http)")
    #expect(http.contains("example.com/x"), "\(http)")
}

// MARK: L2 — nested / percent-encoded URLs and ";" pairs in query values

@Test func nestedUrlInQueryValueRedacted() {
    let s = AXElementMapBuilder.webURL("https://a.com/login?next=https://b.com/cb?token=abc&page=2" as NSString)
    #expect(!s.contains("b.com"), "\(s)")
    #expect(!s.contains("abc"), "\(s)")
    #expect(s.contains("page=2"), "\(s)")
    let inText = AXElementMapBuilder.scrubIfURL("go to https://a.com/?r=ftp://u@files/x now")
    #expect(!inText.contains("files"), "\(inText)")
}

@Test func percentEncodedNestedUrlRedacted() {
    let s = AXElementMapBuilder.webURL("https://a.com/?next=https%3A%2F%2Fb.com%2F%3Ftoken%3Dabc&page=2" as NSString)
    #expect(!s.contains("b.com"), "\(s)")
    #expect(!s.contains("abc"), "\(s)")
    #expect(s.contains("page=2"), "\(s)")
}

@Test func semicolonSeparatedPairsRedacted() {
    let s = AXElementMapBuilder.webURL("https://a.com/p?a=1;token=abc&b=2" as NSString)
    #expect(!s.contains("abc"), "\(s)")
    #expect(s.contains("b=2"), "\(s)")
    // Harmless values are kept.
    #expect(AXElementMapBuilder.webURL("https://a.com/p?a=1;b=2&q=swift" as NSString)
            == "https://a.com/p?a=1;b=2&q=swift")
}

// MARK: L3 — an empty capture list is not "covered"

@Test func emptyCapturedWindowListDoesNotPassCoverage() {
    let display = CGSize(width: 1440, height: 900)
    #expect(!ScreenStateProvider.captureIsCovered([], walked: [CGRect(x: 100, y: 100, width: 800, height: 600)],
                                                  display: display))
}

@Test func smallLayerWindowsHaveAnAggregateAreaCap() {
    let display = CGSize(width: 1440, height: 900)                 // 1 296 000 pt²
    let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    // Each 700×400 = 21.6 %: one is fine, three (64.8 %) are not.
    let one = [CapturedWindow(frame: main, layer: 0),
               CapturedWindow(frame: CGRect(x: 10, y: 10, width: 700, height: 400), layer: 101)]
    #expect(ScreenStateProvider.captureIsCovered(one, walked: [main], display: display))
    let three = [CapturedWindow(frame: main, layer: 0)] + (0..<3).map {
        CapturedWindow(frame: CGRect(x: 10 + $0 * 20, y: 10, width: 700, height: 400), layer: 101)
    }
    #expect(!ScreenStateProvider.captureIsCovered(three, walked: [main], display: display))
}

// MARK: L4 — lazy-AX browsers get the enable and the settle

@Test func knownLazyBrowsersRequireSettle() throws {
    let state = launchedState()
    for id in ["com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
               "company.thebrowser.Browser", "com.google.Chrome.canary", "org.chromium.Chromium",
               "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition"] {
        let kind = AXEnablement.kind(bundleID: id, bundleURL: nil)
        #expect(kind != .native, "\(id)")
        #expect(!AXEnablement.attributes(for: kind).isEmpty, "\(id)")
        #expect(!AXEnablement.isTreeReady(pid: 99_001, kind: kind, state: state, now: 1_000), "\(id)")
    }
    let firefox = AXEnablement.kind(bundleID: "org.mozilla.firefox", bundleURL: nil)
    #expect(AXEnablement.attributes(for: firefox) == ["AXEnhancedUserInterface"])

    // Any app embedding the Chromium Embedded Framework.
    let fm = FileManager.default
    let app = fm.temporaryDirectory.appendingPathComponent("CEFApp-\(UUID().uuidString).app")
    defer { try? fm.removeItem(at: app) }
    try fm.createDirectory(at: app.appendingPathComponent("Contents/Frameworks/Chromium Embedded Framework.framework"),
                           withIntermediateDirectories: true)
    let cef = AXEnablement.kind(bundleID: "com.example.cefapp", bundleURL: app)
    #expect(cef != .native)
    #expect(AXEnablement.attributes(for: cef).contains("AXEnhancedUserInterface"))
}

// MARK: Minors — monotonic settle clock, enabledAt after the sets, observer

@Test func enabledAtIsRecordedAfterTheAttributeSets() {
    let state = launchedState()
    let clock = UptimeClock(100)
    #expect(AXEnablement.prepare(pid: 99_002, attributes: ["AXManualAccessibility", "AXEnhancedUserInterface"],
                                 deadline: nil, state: state, now: { clock.now }) { _ in clock.advance(1); return true })
    #expect(state.enabledSince(99_002) == 102)                    // after both (slow) sets
    #expect(!AXEnablement.isTreeReady(pid: 99_002, kind: .chromium, state: state, now: 103.9))
    #expect(AXEnablement.isTreeReady(pid: 99_002, kind: .chromium, state: state, now: 104))
}

@Test func terminationObserverForgetsThePid() throws {
    let center = NotificationCenter()                              // private: nothing system-wide
    let state = launchedState()
    state.observeTerminations(on: center)
    let me = NSRunningApplication.current
    #expect(AXEnablement.prepare(pid: me.processIdentifier, attributes: ["AXManualAccessibility"], deadline: nil,
                                 state: state, now: { 1 }) { _ in true })
    #expect(AXEnablement.isPrepared(me.processIdentifier, state: state))
    center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                userInfo: [NSWorkspace.applicationUserInfoKey: me])
    #expect(!AXEnablement.isPrepared(me.processIdentifier, state: state))
}

final class UptimeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval
    init(_ t: TimeInterval) { self.t = t }
    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}
#endif

#if os(macOS)
// MARK: Task 9 fix round 5 (N1–N3)

private func leaks(_ s: String, _ secrets: [String]) -> [String] { secrets.filter { s.contains($0) } }

@Test func doublePercentEncodedNestedUrlRedacted() {
    for raw in ["https://a.com/?next=https%253A%252F%252Fb.com%252F%253Ftoken%253Dabc&page=2",
                "https://a.com/?next=https%25253A%25252F%25252Fb.com%25252F&page=2"] {
        let s = AXElementMapBuilder.webURL(raw as NSString)
        #expect(leaks(s, ["b.com", "abc"]).isEmpty, "\(raw) → \(s)")
        #expect(s.contains("page=2"), "\(s)")
    }
}

@Test func strayPercentDoesNotHideNestedUrl() {
    let raw = "https://a.com/?x=5%&next=https%3A%2F%2Fb.com%2F%3Ftoken%3Dabc&page=2"
    for s in [AXElementMapBuilder.webURL(raw as NSString), AXElementMapBuilder.scrubIfURL("see \(raw) now")] {
        #expect(leaks(s, ["b.com", "abc"]).isEmpty, "\(s)")
    }
    let viaURL = URL(string: "https://a.com/?x=100%25&next=https%253A%252F%252Fb.com%252F%253Ftoken%253Dabc")
    let s = AXElementMapBuilder.webURL(viaURL.map { $0 as NSURL })
    #expect(leaks(s, ["b.com", "abc"]).isEmpty, "\(s)")
}

@Test func embeddedSecretPairInDecodedValueRedacted() {
    for raw in ["https://a.com/?state=x%26token%3Dabc&page=2",
                "https://a.com/?next=%2Fcb%3Ftoken%3Dabc&page=2",
                "https://a.com/?next=//b.com/cb?token=abc&page=2"] {
        let s = AXElementMapBuilder.webURL(raw as NSString)
        #expect(leaks(s, ["abc"]).isEmpty, "\(raw) → \(s)")
        #expect(s.contains("page=2"), "\(s)")
    }
    // A harmless word that happens to be a key name is not a pair: kept.
    #expect(AXElementMapBuilder.webURL("https://a.com/?q=token&page=2" as NSString) == "https://a.com/?q=token&page=2")
}

@Test func leadingSemicolonPairsRedacted() {
    for raw in ["https://a.com/p?a=;token=abc&b=2", "https://a.com/p?a=;;token=abc&b=2"] {
        let s = AXElementMapBuilder.webURL(raw as NSString)
        #expect(leaks(s, ["abc"]).isEmpty, "\(raw) → \(s)")
        #expect(s.contains("b=2"), "\(s)")
    }
}

@Test func userinfoWithRawSpecialCharsStripped() {
    for (raw, secret) in [("postgres://admin:pa#ss@db/app", "pa"), ("redis://u:p?w@cache:6379/0", "p?w"),
                          ("mongodb://root:a/b@db:27017/x", "a/b"), ("ftp://me:x#y?z/q@files/pub", "x#y")] {
        let s = AXElementMapBuilder.scrubIfURL(raw)
        #expect(!s.contains("admin") && !s.contains("root") && !s.contains(secret + "@") && !s.contains("me:"),
                "\(raw) → \(s)")
        #expect(!s.contains("@"), "\(raw) → \(s)")
    }
    #expect(AXElementMapBuilder.scrubIfURL("postgres://admin:pa#ss@db/app") == "postgres://db/app")
}

private func fakeBundle(_ name: String, _ paths: [String]) throws -> URL {
    let fm = FileManager.default
    let app = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).app")
    for p in paths {
        let url = app.appendingPathComponent(p)
        if p.hasSuffix(".framework") || p.hasSuffix("/") {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
    }
    return app
}

@Test func geckoDerivativeDetectedByXUL() throws {
    let zen = try fakeBundle("Zen", ["Contents/MacOS/XUL"])
    let other = try fakeBundle("Wolf", ["Contents/MacOS/XUL.framework"])
    defer { try? FileManager.default.removeItem(at: zen); try? FileManager.default.removeItem(at: other) }
    #expect(AXEnablement.kind(bundleID: "app.zen-browser.zen", bundleURL: zen) == .firefox)
    #expect(AXEnablement.kind(bundleID: "io.gitlab.librewolf", bundleURL: other) == .firefox)
}

@Test func chromiumDerivativeDetectedByFramework() throws {
    let fm = FileManager.default
    for fw in ["Thorium Chromium Framework.framework", "Yandex Framework.framework", "Whale Framework.framework",
               "Microsoft Edge Framework.framework", "Google Chrome Framework.framework"] {
        let app = try fakeBundle("Derivative", ["Contents/Frameworks/\(fw)"])
        defer { try? fm.removeItem(at: app) }
        #expect(AXEnablement.kind(bundleID: "com.example.browser", bundleURL: app) == .chromium, "\(fw)")
    }
    let plain = try fakeBundle("Plain", ["Contents/Frameworks/Sparkle.framework"])
    defer { try? fm.removeItem(at: plain) }
    #expect(AXEnablement.kind(bundleID: "com.example.plain", bundleURL: plain) == .native)
}

@Test func pwaShimTreatedAsChromium() {
    #expect(AXEnablement.kind(bundleID: "com.google.Chrome.app.abcdefghijklmnop", bundleURL: nil) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.microsoft.edgemac.app.qrstuv", bundleURL: nil) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.google.Chromeapp", bundleURL: nil) == .native)
}
#endif

#if os(macOS)
// MARK: Ruling 103 (1, 3, 4)

@Test func chromiumDetectedByRendererHelperStructure() throws {
    let fm = FileManager.default
    // The real ChatGPT/Codex layout: a framework whose NAME has no mark.
    let codex = try fakeBundleR103("Codex", [
        "Contents/Frameworks/Codex Framework.framework/Versions/A/Helpers/Codex (Renderer).app/",
        "Contents/Frameworks/Codex Framework.framework/Versions/A/Helpers/app_mode_loader",
    ], links: [("Contents/Frameworks/Codex Framework.framework/Helpers", "Versions/A/Helpers"),
               ("Contents/Frameworks/Codex Framework.framework/Versions/Current", "A")])
    let swiftshader = try fakeBundleR103("Shady", [
        "Contents/Frameworks/Shady Framework.framework/Libraries/libvk_swiftshader.dylib",
    ])
    let electronish = try fakeBundleR103("Elly", ["Contents/Frameworks/Elly Helper (Renderer).app/"])
    let plain = try fakeBundleR103("Plain", ["Contents/Frameworks/Sparkle.framework/Versions/A/Resources/"])
    defer { for u in [codex, swiftshader, electronish, plain] { try? fm.removeItem(at: u) } }
    #expect(AXEnablement.kind(bundleID: "com.openai.codex", bundleURL: codex) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.example.shady", bundleURL: swiftshader) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.example.elly", bundleURL: electronish) == .chromium)
    #expect(AXEnablement.kind(bundleID: "com.example.plain", bundleURL: plain) == .native)
    for id in ["com.brave.Browser.app.x", "com.vivaldi.Vivaldi.app.x", "org.chromium.Chromium.app.x",
               "com.google.Chrome.beta.app.x", "com.google.Chrome.dev.app.x", "com.google.Chrome.canary.app.x"] {
        #expect(AXEnablement.kind(bundleID: id, bundleURL: nil) == .chromium, "\(id)")
    }
}

private func fakeBundleR103(_ name: String, _ paths: [String], links: [(String, String)] = []) throws -> URL {
    let fm = FileManager.default
    let app = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).app")
    for p in paths {
        let url = app.appendingPathComponent(p)
        if p.hasSuffix("/") {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
    }
    for (at, dest) in links {
        try fm.createSymbolicLink(atPath: app.appendingPathComponent(at).path, withDestinationPath: dest)
    }
    return app
}

@Test func undecodableValueWithNestedSecretRedacted() {
    for raw in ["https://a.com/?next=https%3A%2F%2Fb.com%2F%3Ftoken%3Dabc%&page=2",
                "https://a.com/?next=https%3A%2F%2Fb.com%2F%3Ftoken%3Dabc%FF&page=2",
                "https://a.com/?next=https%3A%2F%2Fb.com%2Fcaf%E9%3Ftoken%3Dabc&page=2"] {
        for s in [AXElementMapBuilder.webURL(raw as NSString), AXElementMapBuilder.scrubIfURL("see \(raw) now")] {
            #expect(!s.contains("b.com") && !s.contains("abc"), "\(raw) → \(s)")
        }
    }
}

@Test func appKindIsCachedPerProcess() {
    let launch = LaunchDates()
    let state = AXEnablement.State(launchDate: { launch.date(for: $0) })
    launch.set(99_201, Date(timeIntervalSince1970: 1_000))
    let computed = Calls()
    let first = state.kind(for: 99_201) { computed.add("k"); return .chromium }
    let second = state.kind(for: 99_201) { computed.add("k"); return .native }
    #expect(first == .chromium)
    #expect(second == .chromium)
    #expect(computed.all.count == 1)
    // A new process on the same pid recomputes; so does a termination.
    launch.set(99_201, Date(timeIntervalSince1970: 2_000))
    #expect(state.kind(for: 99_201) { computed.add("k"); return .firefox } == .firefox)
    state.forget(99_201)
    #expect(state.kind(for: 99_201) { computed.add("k"); return .native } == .native)
    #expect(computed.all.count == 3)
}
#endif

#if os(macOS)
/// A readiness state whose processes all have a known launch date.
func launchedState() -> AXEnablement.State {
    AXEnablement.State(launchDate: { _ in Date(timeIntervalSince1970: 1_000) })
}

@Test func nilLaunchDateIsNeverCached() {
    let state = AXEnablement.State(launchDate: { _ in nil })
    let computed = Calls()
    _ = state.kind(for: 99_301) { computed.add("k"); return .chromium }
    _ = state.kind(for: 99_301) { computed.add("k"); return .chromium }
    #expect(computed.all.count == 2)                   // nil == nil is never a hit
    // No bundle URL: not cached either, even with a launch date.
    let dated = launchedState()
    _ = dated.kind(for: 99_302, cacheable: false) { computed.add("u"); return .native }
    _ = dated.kind(for: 99_302, cacheable: false) { computed.add("u"); return .native }
    #expect(computed.all.filter { $0 == "u" }.count == 2)
    // The readiness record is not kept for a process without a launch date.
    _ = AXEnablement.prepare(pid: 99_303, attributes: ["AXManualAccessibility"], deadline: nil, state: state,
                             now: { 1 }) { _ in true }
    #expect(!AXEnablement.isPrepared(99_303, state: state))
    #expect(!AXEnablement.isTreeReady(pid: 99_303, kind: .chromium, state: state, now: 1_000))
}
#endif
