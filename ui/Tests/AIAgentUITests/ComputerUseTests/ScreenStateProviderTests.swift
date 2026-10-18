#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Screen State provider + set-of-marks annotator (Task 9). Every dependency
// that would touch the real screen, the real frontmost app or the AX tree of
// another app is replaced by a fake: these tests never capture the screen.

// MARK: - Helpers

private func blankImage(width: Int, height: Int, gray: CGFloat = 1.0) -> CGImage {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(gray: gray, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

/// RGBA of the pixel at (x, y) with a TOP-LEFT origin.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
    var buf = [UInt8](repeating: 0, count: 4)
    let ctx = CGContext(
        data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // Draw so that image pixel (x, y-from-top) lands on the 1x1 context.
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return (buf[0], buf[1], buf[2])
}

private func isBadgeColor(_ p: (r: UInt8, g: UInt8, b: UInt8)) -> Bool {
    // #8b5cf6 purple: clearly more blue/red than green.
    Int(p.b) > 180 && Int(p.g) < 140 && Int(p.r) > 100
}

private func element(_ id: Int, _ frame: [Double], role: String = "AXButton", secure: Bool = false,
                     label: String = "", value: String = "") -> LiveElement {
    LiveElement(
        id: id, role: role, subrole: secure ? "AXSecureTextField" : "", label: label, value: value,
        frame: frame, enabled: true, focused: false, selected: false, secure: secure,
        textSelection: nil, actions: ["AXPress"]
    )
}

private func fixtureObject(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/computer_use/\(name)")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

private struct FakeCaptureError: LocalizedError {
    var errorDescription: String? { "Screen Recording permission is not granted" }
}

private func fakeProvider(
    screenshot: @escaping @Sendable () async throws -> LiveScreenshot = {
        LiveScreenshot(image: blankImage(width: 1440, height: 900), widthPt: 1440, heightPt: 900, scale: 2.0)
    },
    target: TargetApp? = TargetApp(pid: 4242, name: "TextEdit", bundleID: "com.apple.TextEdit"),
    trusted: Bool = true,
    map: ElementMap = ElementMap(
        elements: [
            element(1, [320, 120, 800, 600], role: "AXWindow", label: "Untitled"),
            element(2, [332, 132, 14, 14], label: "close button"),
            element(3, [520, 372, 400, 48], role: "AXTextField", secure: true, label: "Password"),
        ],
        truncated: false, tier: "ax", windowTitle: "Untitled", url: ""
    )
) -> ScreenStateProvider {
    ScreenStateProvider(
        screenshot: screenshot,
        targetApp: { target },
        elementMap: { _, _ in map },
        accessibilityTrusted: { trusted }
    )
}

// MARK: - MarkAnnotator

@Test func annotatorDrawsBadgeForEveryElementWithinBounds() {
    let base = blankImage(width: 400, height: 300)
    let elements = [
        element(1, [10, 10, 100, 40]),
        element(2, [200, 150, 80, 30]),
        element(3, [350, 260, 40, 30]),
        element(4, [900, 900, 50, 50]),     // off this display: no badge, no crash
    ]
    let out = MarkAnnotator.annotate(image: base, elements: elements, scale: 1.0)
    #expect(out.width == 400)
    #expect(out.height == 300)
    for el in elements.prefix(3) {
        // Probe just inside the badge's top-left corner (badge sits at the
        // element's top-left, clamped inside the image).
        let x = min(Int(el.frame[0]) + 1, 398), y = min(Int(el.frame[1]) + 1, 298)
        #expect(isBadgeColor(pixel(out, x, y)), "no badge for #\(el.id) at \(x),\(y): \(pixel(out, x, y))")
    }
    // Far from any element the image is untouched.
    let p = pixel(out, 150, 100)
    #expect([p.r, p.g, p.b] == [255, 255, 255])
}

@Test func annotatorScalesPointsToPixels() {
    let base = blankImage(width: 800, height: 600)    // a 2x capture of a 400x300 pt display
    let out = MarkAnnotator.annotate(image: base, elements: [element(7, [100, 100, 50, 20])], scale: 2.0)
    #expect(isBadgeColor(pixel(out, 201, 201)))
    let untouched = pixel(out, 104, 104 + 300)          // the 1x location of the same point, far below
    #expect([untouched.r, untouched.g, untouched.b] == [255, 255, 255])
}

@Test func secureElementGetsBadgeAndItsContentIsCovered() {
    // A mid-gray "field" with dark dots stands in for a password field's bullets.
    let ctx = CGContext(
        data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    for i in 0..<8 { ctx.fillEllipse(in: CGRect(x: 120 + i * 20, y: 300 - 120 - 10, width: 10, height: 10)) }
    let base = ctx.makeImage()!

    let secure = element(5, [100, 100, 220, 40], role: "AXTextField", secure: true)
    let out = MarkAnnotator.annotate(image: base, elements: [secure], scale: 1.0)
    #expect(isBadgeColor(pixel(out, 101, 101)))
    // Every bullet position is covered by one flat redaction color.
    let samples = (0..<8).map { pixel(out, 125 + $0 * 20, 125) } + [pixel(out, 300, 130)]
    let first = samples[0]
    #expect([first.r, first.g, first.b] != [0, 0, 0], "bullets still visible")
    for s in samples { #expect([s.r, s.g, s.b] == [first.r, first.g, first.b]) }
}

@Test func annotateAndEncodeFitTheScreenshotBudget() throws {
    // Ruling 15: screenshot + annotation ≤ 1.0 s. 400 badges on a 1440x900 pt,
    // 2x image, then PNG + base64, must leave most of that budget for capture.
    let base = blankImage(width: 2880, height: 1800)
    let elements = (1...400).map { i in element(i, [Double((i % 40) * 36), Double((i / 40) * 90), 30, 20]) }
    let started = Date()
    let out = MarkAnnotator.annotate(image: base, elements: elements, scale: 2.0)
    let png = try #require(ScreenStateProvider.pngData(out))
    _ = png.base64EncodedString()
    let elapsed = Date().timeIntervalSince(started)
    #expect(elapsed < 0.6, "annotate+encode took \(elapsed)s")
}

// MARK: - ScreenStateProvider

@Test func payloadMatchesProtocolKeys() async throws {
    let payload = try await fakeProvider().capture(opId: "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c", maxElements: 400)
    let fixture = try fixtureObject("screen_state_textedit.json")
    #expect(Set(payload.keys) == Set(fixture.keys))
    #expect(JSONSerialization.isValidJSONObject(payload))

    #expect(payload["op_id"] as? String == "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c")
    #expect(payload["width_pt"] as? Int == 1440)
    #expect(payload["height_pt"] as? Int == 900)
    #expect(payload["scale"] as? Double == 2.0)
    #expect(payload["app_name"] as? String == "TextEdit")
    #expect(payload["bundle_id"] as? String == "com.apple.TextEdit")
    #expect(payload["window_title"] as? String == "Untitled")
    #expect(payload["url"] as? String == "")
    #expect(payload["tier"] as? String == "ax")
    let truncated = try #require(payload["truncated"] as? Bool)
    #expect(!truncated)

    let elements = try #require(payload["elements"] as? [[String: Any]])
    let fixtureElement = try #require((fixture["elements"] as? [[String: Any]])?.first)
    #expect(elements.count == 3)
    for el in elements { #expect(Set(el.keys) == Set(fixtureElement.keys)) }

    // The screenshot is a real PNG, base64 encoded.
    let b64 = try #require(payload["screenshot_png_b64"] as? String)
    let png = try #require(Data(base64Encoded: b64))
    #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let decoded = try #require(NSBitmapImageRep(data: png))
    #expect(decoded.pixelsWide == 1440)

    // Round trip through JSON as the IPC layer does: width/height stay integers.
    let json = try JSONSerialization.data(withJSONObject: payload)
    let text = String(decoding: json, as: UTF8.self)
    #expect(text.contains("\"width_pt\":1440"))
}

@Test func captureFailureReturnsErrorPayloadNotCrash() async throws {
    let failing = fakeProvider(screenshot: { throw FakeCaptureError() })
    let payload = try await failing.capture(opId: "op-1", maxElements: 400)
    #expect(Set(payload.keys) == ["op_id", "error"])
    #expect(payload["op_id"] as? String == "op-1")
    #expect(payload["error"] as? String == "Screen Recording permission is not granted")

    let noApp = try await fakeProvider(target: nil).capture(opId: "op-2", maxElements: 400)
    #expect(Set(noApp.keys) == ["op_id", "error"])
    #expect(!((noApp["error"] as? String) ?? "").isEmpty)

    let untrusted = try await fakeProvider(trusted: false).capture(opId: "op-3", maxElements: 400)
    #expect(Set(untrusted.keys) == ["op_id", "error"])
    #expect(untrusted["error"] as? String == "Accessibility permission is not granted")
}

@Test func secureValueNeverInPayload() async throws {
    let map = ElementMap(
        elements: [element(1, [520, 372, 400, 48], role: "AXTextField", secure: true, label: "Password", value: "leak")],
        truncated: true, tier: "ax", windowTitle: "Sign in", url: "https://accounts.example.com/signin"
    )
    let payload = try await fakeProvider(map: map).capture(opId: "op", maxElements: 400)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.first?["value"] as? String == "")
    let truncated = try #require(payload["truncated"] as? Bool)
    #expect(truncated)
    #expect(payload["url"] as? String == "https://accounts.example.com/signin")
}

@Test func maxElementsIsPassedToTheElementMap() async throws {
    let seen = LockedBox<Int?>(nil)
    let provider = ScreenStateProvider(
        screenshot: { LiveScreenshot(image: blankImage(width: 10, height: 10), widthPt: 10, heightPt: 10, scale: 1) },
        targetApp: { TargetApp(pid: 1, name: "A", bundleID: "a") },
        elementMap: { _, max in seen.set(max); return ElementMap(elements: [], truncated: false, tier: "canvas") },
        accessibilityTrusted: { true }
    )
    _ = try await provider.capture(opId: "op", maxElements: 123)
    #expect(seen.get() == 123)
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
}

// MARK: - Target app + URL policy (pure)

@Test func targetSkipsTheAgentsOwnApp() {
    let me: pid_t = 100
    // Another app is frontmost: it is the target.
    #expect(TargetApp.pick(frontmost: 200, selfPid: me, windowOwners: []) == 200)
    // We are frontmost (the owner started the task from our window): the
    // topmost normal-layer window of another app is the target.
    let owners: [(pid: pid_t, layer: Int)] = [(me, 0), (me, 25), (300, 25), (400, 0), (500, 0)]
    #expect(TargetApp.pick(frontmost: me, selfPid: me, windowOwners: owners) == 400)
    #expect(TargetApp.pick(frontmost: me, selfPid: me, windowOwners: [(me, 0)]) == nil)
    #expect(TargetApp.pick(frontmost: nil, selfPid: me, windowOwners: [(600, 0)]) == 600)
}

@Test func pageURLOnlyForWebSchemes() {
    #expect(AXElementMapBuilder.webURL(URL(string: "https://example.com/a?b=1") as AnyObject?) == "https://example.com/a?b=1")
    #expect(AXElementMapBuilder.webURL("http://example.com" as NSString) == "http://example.com")
    #expect(AXElementMapBuilder.webURL(URL(fileURLWithPath: "/Users/me/notes.txt") as AnyObject?) == "")
    #expect(AXElementMapBuilder.webURL("javascript:alert(1)" as NSString) == "")
    #expect(AXElementMapBuilder.webURL(nil) == "")
}
#endif
