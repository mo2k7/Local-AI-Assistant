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

/// One on-screen target window, as the AX window list reports it.
private func listing(_ frames: [CGRect] = [CGRect(x: 320, y: 120, width: 800, height: 600)],
                     complete: Bool = true) -> AXWindowListing {
    AXWindowListing(
        windows: frames.enumerated().map { i, f in
            AXWindowListing.Entry(element: AXUIElementCreateApplication(960_000 + Int32(i)), frame: f)
        },
        complete: complete
    )
}

/// L3: a screenshot always names the windows it includes. Tests that are not
/// about coverage use one small layer-101 window (allowed without a walk).
let incidentalWindow = CapturedWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10), layer: 101)

private func fakeProvider(
    screenshot: @escaping @Sendable (pid_t) async throws -> LiveScreenshot = { _ in
        LiveScreenshot(image: blankImage(width: 1440, height: 900), widthPt: 1440, heightPt: 900, scale: 2.0,
                       windows: [incidentalWindow])
    },
    secureScan: @escaping @Sendable (AXWindowListing) -> SecureFieldScan = { _ in SecureFieldScan(frames: [], complete: true) },
    windows: AXWindowListing = listing(),
    freshlyEnabled: Bool = false,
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
        enableTree: { _ in freshlyEnabled },
        windowList: { _ in windows },
        elementMap: { _, _, _ in map },
        secureScan: secureScan,
        display: { DisplayGeometry(widthPt: 1440, heightPt: 900, scale: 2.0) },
        accessibilityTrusted: { trusted }
    )
}

// MARK: - MarkAnnotator

@Test func annotatorDrawsBadgeForEveryElementWithinBounds() throws {
    let base = blankImage(width: 400, height: 300)
    let elements = [
        element(1, [10, 10, 100, 40]),
        element(2, [200, 150, 80, 30]),
        element(3, [350, 260, 40, 30]),
        element(4, [900, 900, 50, 50]),     // off this display: no badge, no crash
    ]
    let out = try #require(MarkAnnotator.annotate(image: base, elements: elements, scale: 1.0))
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

@Test func annotatorScalesPointsToPixels() throws {
    let base = blankImage(width: 800, height: 600)    // a 2x capture of a 400x300 pt display
    let out = try #require(MarkAnnotator.annotate(image: base, elements: [element(7, [100, 100, 50, 20])], scale: 2.0))
    #expect(isBadgeColor(pixel(out, 201, 201)))
    let untouched = pixel(out, 104, 104 + 300)          // the 1x location of the same point, far below
    #expect([untouched.r, untouched.g, untouched.b] == [255, 255, 255])
}

@Test func secureElementGetsBadgeAndItsContentIsCovered() throws {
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
    let out = try #require(MarkAnnotator.annotate(image: base, elements: [secure], scale: 1.0))
    #expect(isBadgeColor(pixel(out, 101, 101)))
    // Every bullet position is covered by one flat redaction color.
    let samples = (0..<8).map { pixel(out, 125 + $0 * 20, 125) } + [pixel(out, 300, 130)]
    let first = samples[0]
    #expect([first.r, first.g, first.b] != [0, 0, 0], "bullets still visible")
    for s in samples { #expect([s.r, s.g, s.b] == [first.r, first.g, first.b]) }
}

@Test func annotateAndEncodeFitTheScreenshotBudget() throws {
    // Ruling 15: screenshot + annotation ≤ 1.0 s. 400 badges on a 1440x900 pt,
    // 2x image, then JPEG + base64, must leave most of that budget for capture.
    let base = blankImage(width: 2880, height: 1800)
    let elements = (1...400).map { i in element(i, [Double((i % 40) * 36), Double((i / 40) * 90), 30, 20]) }
    let started = Date()
    let out = try #require(MarkAnnotator.annotate(image: base, elements: elements, scale: 2.0))
    let jpeg = try #require(ScreenStateProvider.jpegData(out))
    _ = jpeg.base64EncodedString()
    let elapsed = Date().timeIntervalSince(started)
    #expect(elapsed < 0.6, "annotate+encode took \(elapsed)s")
}

// MARK: - JPEG model image (A3)

@Test func encodesJPEGWithinLongEdge() async throws {
    // The live capture is rendered at most 1440 px on its long edge, whatever the
    // display's backing scale: a 1470 x 956 pt display at 2x becomes 1440 x 936.
    #expect(ScreenCaptureService.liveMaxLongEdge == 1440)
    let size = ScreenCaptureService.liveCaptureSize(
        widthPt: 1470, heightPt: 956, backingScale: 2.0, maxLongEdge: ScreenCaptureService.liveMaxLongEdge)
    #expect(max(size.width, size.height) <= 1440)
    #expect(size.width == 1440 && size.height == 936)
    // A small display is not scaled up past its backing scale (1280 x 800 pt at 1x).
    let small = ScreenCaptureService.liveCaptureSize(widthPt: 1280, heightPt: 800, backingScale: 1.0, maxLongEdge: 1440)
    #expect(small.width == 1280 && small.height == 800)
    // A 1440 pt display at 2x is capped to 1440 px, not 2880.
    let retina = ScreenCaptureService.liveCaptureSize(widthPt: 1440, heightPt: 900, backingScale: 2.0, maxLongEdge: 1440)
    #expect(retina.width == 1440 && retina.height == 900)

    let image = blankImage(width: size.width, height: size.height)
    let provider = fakeProvider(screenshot: { _ in
        LiveScreenshot(image: image, widthPt: 1470, heightPt: 956, scale: 2.0, windows: [incidentalWindow])
    })
    let payload = try await provider.capture(opId: "op", maxElements: 400)

    #expect(payload["screenshot_mime"] as? String == "image/jpeg")
    let b64 = try #require(payload["screenshot_png_b64"] as? String)
    let data = try #require(Data(base64Encoded: b64))
    #expect(Array(data.prefix(3)) == [0xFF, 0xD8, 0xFF], "not a JPEG (SOI)")
    #expect(Array(data.suffix(2)) == [0xFF, 0xD9], "JPEG not terminated (EOI)")
    let decoded = try #require(NSBitmapImageRep(data: data))
    #expect(decoded.pixelsWide == size.width && decoded.pixelsHigh == size.height)
    #expect(max(decoded.pixelsWide, decoded.pixelsHigh) <= 1440)
    // The wire still describes the display, not the image (C5, C18).
    #expect(payload["width_pt"] as? Int == 1470 && payload["scale"] as? Double == 2.0)
}

@Test func jpegQualityIsPointEight() throws {
    // A page-like image with many badges drawn on it.
    let base = blankImage(width: 1440, height: 900, gray: 0.9)
    let elements = (1...120).map { i in element(i, [Double((i % 20) * 70), Double((i / 20) * 120), 60, 30]) }
    let out = try #require(MarkAnnotator.annotate(image: base, elements: elements, scale: 1.0))
    let jpeg = try #require(ScreenStateProvider.jpegData(out))
    #expect(ScreenStateProvider.modelImageQuality == 0.8)
    let lowQ = try #require(ScreenStateProvider.jpegData(out, quality: 0.2))
    #expect(lowQ.count < jpeg.count, "quality is not applied")
    let rep = try #require(NSBitmapImageRep(data: jpeg))
    #expect(rep.pixelsWide == 1440 && rep.pixelsHigh == 900)
}

@Test func redactionIsDrawnBeforeTheJPEGEncode() async throws {
    // Secure field over a high-contrast stripe pattern: after JPEG the field is still one
    // flat colour (the pixels were overwritten before encoding), so nothing under it can
    // be recovered from the encoded image.
    let w = 1440, h = 900
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for i in 0..<(w / 4) {
        ctx.setFillColor(CGColor(gray: i % 2 == 0 ? 0 : 1, alpha: 1))
        ctx.fill(CGRect(x: i * 4, y: 0, width: 4, height: h))
    }
    let striped = ctx.makeImage()!
    let provider = fakeProvider(
        screenshot: { _ in LiveScreenshot(image: striped, widthPt: 1440, heightPt: 900, scale: 2.0, windows: [incidentalWindow]) },
        secureScan: { _ in SecureFieldScan(frames: [CGRect(x: 400, y: 400, width: 400, height: 100)], complete: true) }
    )
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    #expect(payload["screenshot_mime"] as? String == "image/jpeg")
    let image = try decodedImage(payload)
    // Interior of the redacted frame (away from its 2 px outset edge and JPEG block bleed).
    let samples = stride(from: 430, to: 770, by: 17).flatMap { x in
        stride(from: 420, to: 480, by: 11).map { y in pixel(image, x, y) }
    }
    let first = samples[0]
    for s in samples {
        #expect(abs(Int(s.r) - Int(first.r)) <= 6 && abs(Int(s.g) - Int(first.g)) <= 6
                    && abs(Int(s.b) - Int(first.b)) <= 6, "stripes visible through the redaction")
    }
    let redact = MarkAnnotator.redactColor.components ?? []
    #expect(abs(Double(first.r) / 255 - redact[0]) < 0.06)
}

@Test func imagelessPayloadHasNoMime() async throws {
    // Nothing to describe: the key is sent only with an image.
    let payload = try await fakeProvider().capture(opId: "op", maxElements: 400, wantImage: false)
    #expect(payload["screenshot_png_b64"] as? String == "")
    #expect(payload["screenshot_mime"] == nil)
    let fixture = try fixtureObject("screen_state_textedit.json")
    #expect(Set(payload.keys) == Set(fixture.keys))
}

// MARK: - ScreenStateProvider

@Test func payloadMatchesProtocolKeys() async throws {
    let payload = try await fakeProvider().capture(opId: "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c", maxElements: 400)
    // A full perceive is the JPEG message (C18); an image-less one is the older shape.
    let fixture = try fixtureObject("screen_state_jpeg.json")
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

    // The screenshot is a real JPEG (C18), base64 encoded, and says so.
    #expect(payload["screenshot_mime"] as? String == "image/jpeg")
    let b64 = try #require(payload["screenshot_png_b64"] as? String)
    let jpeg = try #require(Data(base64Encoded: b64))
    #expect(Array(jpeg.prefix(3)) == [0xFF, 0xD8, 0xFF])
    let decoded = try #require(NSBitmapImageRep(data: jpeg))
    #expect(decoded.pixelsWide == 1440)

    // Round trip through JSON as the IPC layer does: width/height stay integers.
    let json = try JSONSerialization.data(withJSONObject: payload)
    let text = String(decoding: json, as: UTF8.self)
    #expect(text.contains("\"width_pt\":1440"))
}

@Test func captureFailureReturnsErrorPayloadNotCrash() async throws {
    let failing = fakeProvider(screenshot: { _ in throw FakeCaptureError() })
    let payload = try await failing.capture(opId: "op-1", maxElements: 400)
    #expect(Set(payload.keys) == ["op_id", "error"])
    #expect(payload["op_id"] as? String == "op-1")
    #expect(payload["error"] as? String == "Screen Recording permission is not granted")

    let noApp = try await fakeProvider(target: nil).capture(opId: "op-2", maxElements: 400)
    #expect(Set(noApp.keys) == ["op_id", "error"])
    let noAppError = (noApp["error"] as? String) ?? ""
    #expect(!noAppError.isEmpty)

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
        screenshot: { _ in LiveScreenshot(image: blankImage(width: 10, height: 10), widthPt: 10, heightPt: 10, scale: 1,
                                               windows: [incidentalWindow]) },
        targetApp: { TargetApp(pid: 1, name: "A", bundleID: "a") },
        enableTree: { _ in false },
        windowList: { _ in listing() },
        elementMap: { _, max, _ in seen.set(max); return ElementMap(elements: [], truncated: false, tier: "canvas") },
        secureScan: { _ in SecureFieldScan(frames: [], complete: true) },
        display: { DisplayGeometry(widthPt: 10, heightPt: 10, scale: 1) },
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

// MARK: - A2: perceives whose screenshot nobody reads (pre-check, observe polls)

/// Counts how often each seam ran, thread-safely (the seams run off the main actor).
private final class SeamCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func hit(_ name: String) { lock.lock(); counts[name, default: 0] += 1; lock.unlock() }
    func count(_ name: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[name] ?? 0 }
}

private func countingProvider(_ seams: SeamCounts) -> ScreenStateProvider {
    var provider = ScreenStateProvider(
        screenshot: { _ in
            seams.hit("screenshot")
            return LiveScreenshot(image: blankImage(width: 1440, height: 900), widthPt: 1440, heightPt: 900,
                                  scale: 2.0, windows: [incidentalWindow])
        },
        targetApp: { TargetApp(pid: 4242, name: "TextEdit", bundleID: "com.apple.TextEdit") },
        enableTree: { _ in false },
        windowList: { _ in listing() },
        elementMap: { _, _, _ in
            seams.hit("map")
            return ElementMap(
                elements: [
                    element(1, [320, 120, 800, 600], role: "AXWindow", label: "Untitled"),
                    element(3, [520, 372, 400, 48], role: "AXTextField", secure: true, label: "Password",
                            value: "leak"),
                ],
                truncated: false, tier: "ax", windowTitle: "Untitled", url: ""
            )
        },
        secureScan: { _ in seams.hit("scan"); return SecureFieldScan(frames: [], complete: true) },
        display: { DisplayGeometry(widthPt: 1440, heightPt: 900, scale: 2.0) },
        accessibilityTrusted: { true }
    )
    provider.annotate = { image, _, _, _ in seams.hit("annotate"); return image }
    return provider
}

@Test func capturesNoScreenshotWhenNotWanted() async throws {
    let seams = SeamCounts()
    let payload = try await countingProvider(seams).capture(opId: "op", maxElements: 400, wantImage: false)

    // No capture, no annotation, no encode: an empty screenshot is a legal screen_state.
    #expect(seams.count("screenshot") == 0)
    #expect(seams.count("annotate") == 0)
    #expect(payload["screenshot_png_b64"] as? String == "")
    #expect(payload["error"] == nil)
    // Everything else is the ordinary payload, with the same keys as a full one (the mime
    // type describes an image, so it is sent only with one: protocol C18).
    let full = try await countingProvider(SeamCounts()).capture(opId: "op", maxElements: 400)
    #expect(Set(payload.keys) == Set(full.keys).subtracting(["screenshot_mime"]))
    #expect(payload["screenshot_mime"] == nil && full["screenshot_mime"] as? String == "image/jpeg")
    #expect(payload["app_name"] as? String == "TextEdit")
    #expect(payload["window_title"] as? String == "Untitled")
    #expect(payload["width_pt"] as? Int == 1440)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 2)
    #expect(JSONSerialization.isValidJSONObject(payload))
}

@Test func secureScanStillRunsWithoutImage() async throws {
    let seams = SeamCounts()
    let payload = try await countingProvider(seams).capture(opId: "op", maxElements: 400, wantImage: false)

    // The redaction scan and the AX element map decide targets and secure state for the
    // pre-action check, so they run whether or not anybody reads the pixels.
    #expect(seams.count("scan") == 1)
    #expect(seams.count("map") == 1)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    let password = try #require(elements.first { ($0["id"] as? Int) == 3 })
    #expect(password["secure"] as? Bool == true)
    #expect(password["value"] as? String == "")

    // The default is unchanged: an image is wanted unless the caller says otherwise.
    let defaults = SeamCounts()
    let image = try await countingProvider(defaults).capture(opId: "op", maxElements: 400)
    #expect(defaults.count("screenshot") == 1)
    #expect(defaults.count("annotate") == 1)
    #expect(defaults.count("scan") == 1 && defaults.count("map") == 1)
    #expect(!((image["screenshot_png_b64"] as? String) ?? "").isEmpty)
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

#if os(macOS)
// MARK: - Fix round 1: URL scrubbing, target-only capture, full redaction

@Test func urlUserinfoFragmentAndSecretParamsAreScrubbed() {
    let raw = "https://alice:hunter2@mail.example.com:8443/inbox/42?access_token=abc123&code=9f8e"
        + "&q=hello&X-Amz-Signature=deadbeef&SessionID=s1&apiKey=k&page=2#token=leak"
    let out = AXElementMapBuilder.webURL(raw as NSString)
    #expect(out == "https://mail.example.com:8443/inbox/42?access_token=REDACTED&code=REDACTED"
        + "&q=hello&X-Amz-Signature=REDACTED&SessionID=REDACTED&apiKey=REDACTED&page=2")
    #expect(!out.contains("alice"))
    #expect(!out.contains("hunter2"))
    #expect(!out.contains("#"))
    #expect(!out.contains("abc123"))
    for word in ["jwt", "otp", "refresh_token", "pwd", "password", "auth", "credential", "secret", "sig", "pass", "sess"] {
        let u = AXElementMapBuilder.webURL("https://x.example/p?\(word)=v4lue" as NSString)
        #expect(u == "https://x.example/p?\(word)=REDACTED", "\(word) not redacted: \(u)")
    }
    // Capped at 2048 characters.
    let long = "https://example.com/" + String(repeating: "a", count: 5000)
    #expect(AXElementMapBuilder.webURL(long as NSString).count <= 2048)
}

@Test func ordinaryQueryParamsSurvive() {
    let raw = "https://www.google.com/search?q=swift%20testing&hl=en&start=10&tbm=isch"
    #expect(AXElementMapBuilder.webURL(raw as NSString) == raw)
    #expect(AXElementMapBuilder.webURL(URL(string: "https://example.com/a/b") as AnyObject?) == "https://example.com/a/b")
    #expect(AXElementMapBuilder.webURL("https://example.com/?flag" as NSString) == "https://example.com/?flag")
}

@Test func captureFilterIncludesOnlyTargetAppWindows() {
    let me: pid_t = 10, target: pid_t = 20, other: pid_t = 30
    let main = CGRect(x: 100, y: 100, width: 800, height: 600)
    let windows = [
        CaptureWindow(id: 1, ownerPid: me, onScreen: true, frame: main),               // our overlay / chat
        CaptureWindow(id: 2, ownerPid: target, onScreen: true, frame: main),           // target main window
        CaptureWindow(id: 3, ownerPid: other, onScreen: true, frame: main),            // another app: never captured
        CaptureWindow(id: 4, ownerPid: target, onScreen: false, frame: main),          // target, minimised / hidden
        CaptureWindow(id: 5, ownerPid: target, onScreen: true, frame: main, layer: 101), // target popover / menu
        CaptureWindow(id: 6, ownerPid: nil, onScreen: true, frame: main),              // unknown owner (window server)
    ]
    #expect(ScreenCaptureService.windowIDsToCapture(windows, targetPid: target, ownPid: me) == [2, 5])
    // Our own windows are excluded even if we were (wrongly) the target.
    #expect(ScreenCaptureService.windowIDsToCapture(windows, targetPid: me, ownPid: me).isEmpty)
}

private func decodedImage(_ payload: [String: Any]) throws -> CGImage {
    let b64 = try #require(payload["screenshot_png_b64"] as? String)
    let data = try #require(Data(base64Encoded: b64))
    let rep = try #require(NSBitmapImageRep(data: data))
    return try #require(rep.cgImage)
}

@Test func truncatedMapStillRedactsAllSecureFields() async throws {
    // The map was cut before it reached the password field at (600, 500); the
    // secure-field pass finds it and its frame is redacted in the screenshot.
    let truncatedMap = ElementMap(
        elements: [element(1, [0, 0, 1440, 900], role: "AXWindow", label: "Big page")],
        truncated: true, tier: "ax", windowTitle: "Big page", url: ""
    )
    let scans = LockedBox(0)
    let provider = fakeProvider(
        secureScan: { _ in scans.set(scans.get() + 1); return SecureFieldScan(frames: [CGRect(x: 600, y: 500, width: 200, height: 30)], complete: true) },
        map: truncatedMap
    )
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    #expect(scans.get() == 1)
    let image = try decodedImage(payload)
    #expect(image.width == 1440)
    let inside = pixel(image, 700, 515), outside = pixel(image, 300, 515)
    #expect([inside.r, inside.g, inside.b] != [255, 255, 255], "secure field not redacted")
    #expect([outside.r, outside.g, outside.b] == [255, 255, 255])

    // A complete map gets the pass too (Ruling 31), over exactly the listed windows.
    let seen = LockedBox<[CGRect]>([])
    let two = listing([CGRect(x: 0, y: 0, width: 600, height: 400), CGRect(x: 700, y: 100, width: 500, height: 500)])
    _ = try await fakeProvider(secureScan: { l in seen.set(l.windows.map(\.frame)); return SecureFieldScan(frames: [], complete: true) },
                               windows: two)
        .capture(opId: "op", maxElements: 400)
    #expect(seen.get() == two.windows.map(\.frame))
}

@Test func screenshotRequiresCompleteSecureScanEvenWhenMapNotTruncated() async throws {
    // The map looks complete (not truncated, one window), but the value-free
    // scan could not finish: the map may have missed a field it could not
    // classify, so no image is sent.
    let scans = LockedBox(0)
    let provider = fakeProvider(secureScan: { _ in
        scans.set(scans.get() + 1)
        return SecureFieldScan(frames: [], complete: false)
    })
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    #expect(scans.get() == 1)
    #expect(payload["screenshot_png_b64"] as? String == "")
    #expect(payload["error"] == nil)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 3)

    // With a complete scan the image is sent.
    let ok = try await fakeProvider().capture(opId: "op", maxElements: 400)
    let okImage = (ok["screenshot_png_b64"] as? String) ?? ""
    #expect(!okImage.isEmpty)
}

@Test func childrenReadErrorMakesScanIncomplete() {
    let tree = FakeAXTree()
    let group = tree.add(role: "AXGroup", frame: (100, 100, 300, 300),
                         errors: [kAXChildrenAttribute: .cannotComplete])
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [group])
    #expect(!AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree).complete)
}

@Test func secureFrameReadErrorMakesScanIncomplete() {
    for attr in [kAXPositionAttribute, kAXSizeAttribute] {
        let tree = FakeAXTree()
        let pw = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (120, 150, 200, 24),
                          errors: [attr: .cannotComplete])
        let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [pw])
        #expect(!AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree).complete, "\(attr)")
    }
    // Same for an element whose role could not be read.
    let tree = FakeAXTree()
    let unknown = tree.add(role: "AXTextField", frame: (120, 150, 200, 24),
                           errors: [kAXRoleAttribute: .cannotComplete, kAXSizeAttribute: .cannotComplete])
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [unknown])
    #expect(!AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree).complete)
}

@Test func secureScanTimeoutDropsScreenshot() async throws {
    let truncatedMap = ElementMap(
        elements: [element(1, [0, 0, 1440, 900], role: "AXWindow", label: "Huge")],
        truncated: true, tier: "ax", windowTitle: "Huge", url: ""
    )
    let provider = fakeProvider(
        secureScan: { _ in SecureFieldScan(frames: [CGRect(x: 10, y: 10, width: 50, height: 20)], complete: false) },
        map: truncatedMap
    )
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    // No image at all rather than one that may show an unredacted field.
    #expect(payload["screenshot_png_b64"] as? String == "")
    #expect(payload["error"] == nil)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 1)
    let fixtureKeys = Set(try fixtureObject("screen_state_textedit.json").keys)
    #expect(Set(payload.keys) == fixtureKeys)
}

@Test func annotatorFailureNeverReturnsUnredactedImage() async throws {
    // The annotator itself fails closed: no image instead of the original.
    let base = blankImage(width: 100, height: 100)
    let secure = element(1, [10, 10, 50, 20], role: "AXTextField", secure: true)
    #expect(MarkAnnotator.annotate(image: base, elements: [secure], scale: 0) == nil)
    #expect(MarkAnnotator.annotate(image: base, elements: [secure], scale: -1) == nil)
    #expect(MarkAnnotator.annotate(image: base, elements: [secure], scale: 1) != nil)

    // And the provider then sends the state with no screenshot at all.
    var provider = fakeProvider()
    provider.annotate = { _, _, _, _ in nil }
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    #expect(payload["screenshot_png_b64"] as? String == "")
    #expect(payload["error"] == nil)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 3)
}

@Test func badgeFontIsAtLeast11Pixels() {
    #expect(MarkAnnotator.badgeFontPixels(scale: 1) >= 11)
    #expect(MarkAnnotator.badgeFontPixels(scale: 0.5) >= 11)
    #expect(MarkAnnotator.badgeFontPixels(scale: 2) == 20)
}

@Test func secureScanFindsEveryFieldWithoutReadingValues() {
    let tree = FakeAXTree()
    var kids: [AXUIElement] = []
    for i in 0..<600 { kids.append(tree.add(role: "AXButton", title: "b\(i)", frame: (110, 110, 10, 10))) }
    let pw1 = tree.add(role: "AXTextField", subrole: "AXSecureTextField", value: "pw-one", frame: (120, 300, 200, 24))
    let pw2 = tree.add(role: "AXTextField", value: "pw-two", frame: (120, 340, 200, 24),
                       errors: [kAXSubroleAttribute: .cannotComplete])   // unknown subrole: fail closed
    let plain = tree.add(role: "AXTextField", subrole: "AXSearchField", value: "query", frame: (120, 380, 200, 24))
    let group = tree.add(role: "AXGroup", frame: (100, 100, 400, 400), children: kids + [pw1, pw2, plain])
    let win1 = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [group])
    let pw3 = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (700, 300, 200, 24))
    let win2 = tree.add(role: "AXWindow", frame: (650, 100, 400, 400), children: [pw3])

    let scan = AXElementMapBuilder.secureFieldScan(windows: [win1, win2], budget: 1.0, reader: tree)
    #expect(scan.complete)
    #expect(Set(scan.frames.map { [$0.minX, $0.minY] }) == [[120, 300], [120, 340], [700, 300]])
    for node in [pw1, pw2, plain] + kids.prefix(3) {
        #expect(tree.attributesRequested(for: node).isDisjoint(with: ["AXValue", "AXSelectedText", "AXSelectedTextRange"]))
    }
}

@Test func secureScanReportsIncompleteWhenOutOfTime() {
    let tree = FakeAXTree()
    let kids = (0..<40).map { tree.add(role: "AXButton", title: "s\($0)", frame: (110, 110, 10, 10)) }
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: kids)
    tree.delay = 0.02
    let started = Date()
    let scan = AXElementMapBuilder.secureFieldScan(windows: [win], budget: 0.1, reader: tree)
    #expect(!scan.complete)
    let elapsed = Date().timeIntervalSince(started)
    let limit = 0.1 + 0.25 + 0.1
    #expect(elapsed < limit)

    // A read that fails (hung app) also leaves the scan incomplete.
    let hung = FakeAXTree()
    let ghost = AXUIElementCreateApplication(968_001)          // not in the tree: read fails
    let w = hung.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [ghost])
    #expect(!AXElementMapBuilder.secureFieldScan(windows: [w], budget: 1.0, reader: hung).complete)
}
// MARK: - Fix round 2 (Ruling 54)

@Test func secureScanWindowsListReadErrorIsIncomplete() {
    // AXWindows itself fails / errors / is missing: nothing is known about the
    // windows, so the scan cannot vouch for the image.
    for setup in ["failed", "errored", "missing"] {
        let tree = FakeAXTree()
        let pw = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (120, 150, 200, 24))
        let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [pw])
        let app: AXUIElement
        switch setup {
        case "failed": app = AXUIElementCreateApplication(967_001)            // unknown to the tree: read fails
        case "errored": app = tree.add(role: "AXApplication", errors: [kAXWindowsAttribute: .cannotComplete])
        default: app = tree.add(role: "AXApplication")                        // no AXWindows value at all
        }
        _ = win
        let scan = AXElementMapBuilder.secureFieldScan(pid: 967_000, budget: 1.0, reader: tree, app: app,
                                                      screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(!scan.complete, "\(setup)")
        let list = AXElementMapBuilder.listWindows(app: app, reader: tree,
                                                   screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(!list.complete, "\(setup)")
    }
    // With a readable window list the same tree scans fine.
    let tree = FakeAXTree()
    let pw = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (120, 150, 200, 24))
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [pw])
    let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: [win] as CFArray])
    let scan = AXElementMapBuilder.secureFieldScan(pid: 967_000, budget: 1.0, reader: tree, app: app,
                                                      screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(scan.complete)
    #expect(scan.frames.count == 1)
}

@Test func windowListSkipsMinimisedAndOffscreenWindowsFrontFirst() {
    let tree = FakeAXTree()
    let front = tree.add(role: "AXWindow", frame: (100, 100, 400, 300))
    let mini = tree.add(role: "AXWindow", frame: (100, 100, 400, 300), extra: [kAXMinimizedAttribute: kCFBooleanTrue])
    let off = tree.add(role: "AXWindow", frame: (-9000, -9000, 400, 300))
    let back = tree.add(role: "AXWindow", frame: (600, 200, 300, 300))
    let app = tree.add(role: "AXApplication", extra: [kAXWindowsAttribute: [front, mini, off, back] as CFArray])
    let list = AXElementMapBuilder.listWindows(app: app, reader: tree,
                                                   screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(list.complete)
    #expect(list.windows.map(\.frame) == [CGRect(x: 100, y: 100, width: 400, height: 300),
                                           CGRect(x: 600, y: 200, width: 300, height: 300)])
}

@Test func captureFilterTakesEveryOnScreenTargetWindow() {
    // Ruling 70: the filter takes the target's on-screen windows; whether the
    // image may be SENT is decided afterwards against what the scan walked.
    let target: pid_t = 20
    let windows = [
        CaptureWindow(id: 7, ownerPid: target, onScreen: true, frame: CGRect(x: 300, y: 30, width: 200, height: 400), layer: 101),
        CaptureWindow(id: 8, ownerPid: target, onScreen: true, frame: CGRect(x: 300, y: 30, width: 200, height: 40), layer: 3),
        CaptureWindow(id: 9, ownerPid: target, onScreen: true, frame: CGRect(x: 0, y: 0, width: 900, height: 700)),
    ]
    #expect(ScreenCaptureService.windowIDsToCapture(windows, targetPid: target, ownPid: 10) == [7, 8, 9])
}

@Test func noAXWindowsMeansNoImage() async throws {
    let shots = LockedBox(0)
    for list in [listing([]), listing(complete: false)] {
        let provider = fakeProvider(
            screenshot: { _ in
                shots.set(shots.get() + 1)
                return LiveScreenshot(image: blankImage(width: 1440, height: 900), widthPt: 1440, heightPt: 900, scale: 2.0,
                       windows: [incidentalWindow])
            },
            windows: list
        )
        let payload = try await provider.capture(opId: "op", maxElements: 400)
        #expect(payload["screenshot_png_b64"] as? String == "")
        #expect(payload["error"] == nil)
        #expect(payload["width_pt"] as? Int == 1440)
        let elements = try #require(payload["elements"] as? [[String: Any]])
        #expect(elements.count == 3)
    }
    #expect(shots.get() == 0)   // nothing captured at all
}

@Test func freshlyEnabledTreeSendsNoImage() async throws {
    let payload = try await fakeProvider(freshlyEnabled: true).capture(opId: "op", maxElements: 400)
    #expect(payload["screenshot_png_b64"] as? String == "")
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 3)
    // The next perceive (tree already on) carries the image.
    let next = try await fakeProvider(freshlyEnabled: false).capture(opId: "op", maxElements: 400)
    let nextImage = (next["screenshot_png_b64"] as? String) ?? ""
    #expect(!nextImage.isEmpty)
}

@Test func secureScanStartsWithoutWaitingForTheMap() async throws {
    // The map only finishes once the scan has started (or after 1 s): if the
    // provider ran them one after the other, the map would see no scan.
    let scanStarted = DispatchSemaphore(value: 0)
    let mapSawScan = LockedBox(false)
    let provider = ScreenStateProvider(
        screenshot: { _ in LiveScreenshot(image: blankImage(width: 100, height: 100), widthPt: 100, heightPt: 100, scale: 1,
                                               windows: [incidentalWindow]) },
        targetApp: { TargetApp(pid: 1, name: "A", bundleID: "a") },
        enableTree: { _ in false },
        windowList: { _ in listing() },
        elementMap: { _, _, _ in
            mapSawScan.set(scanStarted.wait(timeout: .now() + 1.0) == .success)
            return ElementMap(elements: [], truncated: false, tier: "ax")
        },
        secureScan: { _ in scanStarted.signal(); return SecureFieldScan(frames: [], complete: true) },
        display: { DisplayGeometry(widthPt: 100, heightPt: 100, scale: 1) },
        accessibilityTrusted: { true }
    )
    _ = try await provider.capture(opId: "op", maxElements: 400)
    #expect(mapSawScan.get())
    #expect(ScreenStateProvider.secureScanBudget == 0.5)
}

@Test func secureElementWithoutFrameMakesScanIncomplete() {
    for (subrole, errors) in [("AXSecureTextField", [String: AXError]()), (nil, [kAXSubroleAttribute: AXError.cannotComplete])] {
        let tree = FakeAXTree()
        let pw = tree.add(role: "AXTextField", subrole: subrole, frame: (120, 150, 0, 0), errors: errors)  // zero size
        let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [pw])
        #expect(!AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree).complete)
    }
    // Absent frame (no position/size attributes at all).
    let tree = FakeAXTree()
    let pw = tree.add(role: "AXTextField", subrole: "AXSecureTextField")
    tree.update(pw) { $0.attrs[kAXPositionAttribute] = nil; $0.attrs[kAXSizeAttribute] = nil }
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [pw])
    #expect(!AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree).complete)
}

@Test func secureScanDoesNotPruneByAncestorFrame() {
    // A group whose own frame is off the window still holds a password field
    // that is drawn on screen (ancestor frames lie in some apps).
    let tree = FakeAXTree()
    let pw = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (150, 150, 200, 24))
    let group = tree.add(role: "AXGroup", frame: (-5000, -5000, 10, 10), children: [pw])
    let win = tree.add(role: "AXWindow", frame: (100, 100, 400, 400), children: [group])
    let scan = AXElementMapBuilder.secureFieldScan(windows: [win], budget: 1.0, reader: tree)
    #expect(scan.complete)
    #expect(scan.frames == [CGRect(x: 150, y: 150, width: 200, height: 24)])
}

@Test func redactionRectIsOutset() throws {
    let base = blankImage(width: 300, height: 200)
    let out = try #require(MarkAnnotator.annotate(image: base, elements: [], scale: 1,
                                                  redact: [CGRect(x: 100, y: 100, width: 50, height: 20)]))
    let justOutside = pixel(out, 98, 110), farOutside = pixel(out, 95, 110)
    #expect([justOutside.r, justOutside.g, justOutside.b] != [255, 255, 255], "no 2 px outset")
    #expect([farOutside.r, farOutside.g, farOutside.b] == [255, 255, 255])
    let below = pixel(out, 120, 121)
    #expect([below.r, below.g, below.b] != [255, 255, 255])
}

@Test func appWithoutWindowsReturnsElementsWithoutImage() async throws {
    let provider = fakeProvider(screenshot: { _ in throw ScreenCaptureError.noTargetWindow })
    let payload = try await provider.capture(opId: "op", maxElements: 400)
    #expect(payload["error"] == nil)
    #expect(payload["screenshot_png_b64"] as? String == "")
    let fixtureKeys = Set(try fixtureObject("screen_state_textedit.json").keys)
    #expect(Set(payload.keys) == fixtureKeys)
    let elements = try #require(payload["elements"] as? [[String: Any]])
    #expect(elements.count == 3)
}

@Test func addressBarValueIsScrubbed() throws {
    let tree = FakeAXTree()
    let bar = tree.add(role: "AXTextField", title: "Address and search bar",
                       value: "  https://alex:pw@bank.example/acct?session=abc123&tab=2#frag ",
                       frame: (120, 110, 300, 24))
    let link = tree.add(role: "AXLink", title: "https://bank.example/reset?token=t0k", frame: (120, 150, 200, 20))
    let prose = tree.add(role: "AXStaticText", value: "see https://bank.example/?token=t0k now", frame: (120, 190, 300, 20))
    let path = tree.add(role: "AXStaticText", value: "/Users/me/Documents/report.pdf", frame: (120, 230, 300, 20))
    let win = tree.add(role: "AXWindow", title: "https://bank.example/acct?code=9#x", frame: (100, 100, 400, 300),
                       children: [bar, link, prose, path])
    let app = tree.add(role: "AXApplication", extra: [kAXFocusedWindowAttribute: win])
    let map = AXElementMapBuilder.build(pid: 966_000, registry: ElementRegistry(), reader: AppAs(tree, app: app),
                                       screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let values = map.elements.map(\.value), labels = map.elements.map(\.label)
    // Whitespace around the URL is kept; the URL itself is scrubbed.
    #expect(values.contains { $0.trimmingCharacters(in: .whitespaces) == "https://bank.example/acct?session=REDACTED&tab=2" })
    #expect(labels.contains("https://bank.example/reset?token=REDACTED"))
    #expect(values.contains("see https://bank.example/?token=REDACTED now"))   // embedded: scrubbed too (Ruling 75)
    #expect(values.contains("/Users/me/Documents/report.pdf"))              // paths untouched
    #expect(map.windowTitle == "https://bank.example/acct?code=REDACTED")
    let json = String(decoding: try JSONEncoder().encode(map.elements), as: UTF8.self)
    #expect(!json.contains("abc123"))
    #expect(!json.contains("alex"))
}

/// Routes the pid's application element to `app` in a fake tree.
private final class AppAs: AXAttributeReading, @unchecked Sendable {
    let tree: FakeAXTree, app: AXUIElement
    init(_ tree: FakeAXTree, app: AXUIElement) { self.tree = tree; self.app = app }
    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return tree.read(pid == 966_000 ? app : element, attributes)
    }
    func actionNames(_ element: AXUIElement) -> [String] { tree.actionNames(element) }
}
#endif
