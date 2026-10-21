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
    let state = AXEnablement.State()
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
    let state = AXEnablement.State()
    let clock = UptimeClock(100)
    #expect(AXEnablement.prepare(pid: 99_002, attributes: ["AXManualAccessibility", "AXEnhancedUserInterface"],
                                 deadline: nil, state: state, now: { clock.now }) { _ in clock.advance(1); return true })
    #expect(state.enabledSince(99_002) == 102)                    // after both (slow) sets
    #expect(!AXEnablement.isTreeReady(pid: 99_002, kind: .chromium, state: state, now: 103.9))
    #expect(AXEnablement.isTreeReady(pid: 99_002, kind: .chromium, state: state, now: 104))
}

@Test func terminationObserverForgetsThePid() throws {
    let center = NotificationCenter()                              // private: nothing system-wide
    let state = AXEnablement.State()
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
