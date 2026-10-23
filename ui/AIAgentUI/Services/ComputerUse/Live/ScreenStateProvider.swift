#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One screenshot of the primary display. `image` may be smaller than the
/// display's pixel size; `widthPt`/`heightPt`/`scale` describe the display (C5).
struct LiveScreenshot: @unchecked Sendable {
    let image: CGImage
    let widthPt: Int
    let heightPt: Int
    /// The display's backing scale (pixels per point), e.g. 2.0 on Retina.
    let scale: Double
    /// Every window the image includes (Ruling 70). Required (L3): an image
    /// that names no window is never "covered".
    var windows: [CapturedWindow]
}

/// One window included in a capture: frame (global, top-left) and window layer.
struct CapturedWindow: Sendable, Equatable {
    let frame: CGRect
    let layer: Int
}

/// The primary display's size, for payloads sent without an image.
struct DisplayGeometry: Sendable, Equatable {
    let widthPt: Int
    let heightPt: Int
    let scale: Double

    static func main() -> DisplayGeometry {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let scale = NSScreen.screens.first?.backingScaleFactor ?? 2.0
        return DisplayGeometry(widthPt: Int(bounds.width), heightPt: Int(bounds.height), scale: Double(scale))
    }
}

/// The app the agent perceives and acts on.
struct TargetApp: Sendable, Equatable {
    let pid: pid_t
    let name: String
    let bundleID: String

    /// The frontmost app, unless that is this app (the owner started the task
    /// from our window, or our overlay took focus): then the app owning the
    /// topmost normal-layer (layer 0) window that is not ours.
    /// `windowOwners` is front-to-back, as `CGWindowListCopyWindowInfo` lists it.
    static func pick(frontmost: pid_t?, selfPid: pid_t, windowOwners: [(pid: pid_t, layer: Int)]) -> pid_t? {
        if let frontmost, frontmost != selfPid { return frontmost }
        return windowOwners.first { $0.layer == 0 && $0.pid != selfPid }?.pid
    }

    static func current() -> TargetApp? {
        let me = ProcessInfo.processInfo.processIdentifier
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var owners: [(pid: pid_t, layer: Int)] = []
        if frontmost == nil || frontmost == me {
            // Window metadata only (owner pid + layer); no pixels are read.
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            owners = info.compactMap { w in
                guard let pid = w[kCGWindowOwnerPID as String] as? Int32 else { return nil }
                return (pid, (w[kCGWindowLayer as String] as? Int) ?? 0)
            }
        }
        guard let pid = pick(frontmost: frontmost, selfPid: me, windowOwners: owners),
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return TargetApp(pid: pid, name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "")
    }
}

/// Builds the `computer.screen_state` payload (docs/computer-use-live-protocol.md):
/// an annotated screenshot of the primary display showing only the target
/// app's scanned windows (never one of this app's), plus the target app's
/// element map.
///
/// Order (Rulings 31, 54): enable the AX tree if needed → read the target's
/// AX window list → start, at the same moment, the screenshot (filtered to
/// those windows), the value-free secure-field scan of exactly those windows
/// (own 0.5 s budget) and the element map (1.0 s). An image is sent only when
/// the window list was read and is non-empty, the scan completed, the tree
/// was not freshly enabled on this perceive, the target had a capturable
/// window, and redaction drawing succeeded. Otherwise the payload carries no
/// image (`screenshot_png_b64: ""`) but still the elements. Other failures
/// become `{op_id, error}` (C1); it never throws for a perception failure.
struct ScreenStateProvider: Sendable {
    var screenshot: @Sendable (_ targetPid: pid_t) async throws -> LiveScreenshot
    var targetApp: @Sendable () -> TargetApp?
    /// True when this call newly enabled the AX tree (Chromium/Electron).
    var enableTree: @Sendable (_ pid: pid_t) -> Bool
    var windowList: @Sendable (_ pid: pid_t) -> AXWindowListing
    /// Builds the map INTO `registry` (the agent passes a scratch registry and
    /// adopts it into `.shared` only once no act is running).
    var elementMap: @Sendable (_ pid: pid_t, _ maxElements: Int, _ registry: ElementRegistry) -> ElementMap
    var secureScan: @Sendable (_ windows: AXWindowListing) -> SecureFieldScan
    var display: @Sendable () -> DisplayGeometry
    var accessibilityTrusted: @Sendable () -> Bool
    /// W2: may an image be sent for this pid's tree yet? Checked AFTER the
    /// element map, so a late enable inside the map withholds this image too.
    var treeReady: @Sendable (_ pid: pid_t) -> Bool = { AXEnablement.isTreeReady(pid: $0) }
    /// Annotation seam (tests); nil means it could not draw.
    var annotate: @Sendable (CGImage, [LiveElement], CGFloat, [CGRect]) -> CGImage? = {
        MarkAnnotator.annotate(image: $0, elements: $1, scale: $2, redact: $3)
    }

    static let secureScanBudget: TimeInterval = 0.5

    static let live = ScreenStateProvider(
        screenshot: { pid in try await ScreenCaptureService.shared.captureLiveScreenshot(targetPid: pid) },
        targetApp: { TargetApp.current() },
        enableTree: { pid in AXEnablement.prepare(pid: pid, deadline: Date().addingTimeInterval(AXEnablement.enableBudget)) },
        windowList: { pid in AXElementMapBuilder.listWindows(pid: pid) },
        elementMap: { pid, maxElements, registry in
            AXElementMapBuilder.build(pid: pid, maxElements: maxElements, registry: registry)
        },
        secureScan: { windows in
            AXElementMapBuilder.secureFieldScan(listing: windows, budget: secureScanBudget,
                                                reader: LiveAXReader(perCallTimeout: 0.25))
        },
        display: { DisplayGeometry.main() },
        accessibilityTrusted: { AXIsProcessTrusted() }
    )

    /// The exact `computer.screen_state` params for the perceive `opId`.
    /// Throws only `CancellationError`.
    ///
    /// `wantImage: false` (protocol C17) skips the screenshot capture, the mark
    /// annotation and the JPEG encode, and replies `screenshot_png_b64: ""`. The
    /// secure-field scan and the AX element map still run, so targets, secure
    /// flags, window title and URL are exactly what a full perceive reports.
    func capture(opId: String, maxElements: Int = 400, wantImage: Bool = true,
                 registry: ElementRegistry = .shared) async throws -> sending [String: Any] {
        guard accessibilityTrusted() else {
            return Self.errorPayload(opId, "Accessibility permission is not granted")
        }
        guard let app = targetApp() else {
            return Self.errorPayload(opId, "There is no app window to read")
        }
        let freshlyEnabled = enableTree(app.pid)
        let windows = windowList(app.pid)

        let (elementMap, secureScan, screenshot) = (self.elementMap, self.secureScan, self.screenshot)
        let scanTask = Task.detached(priority: .userInitiated) { secureScan(windows) }
        let mapTask = Task.detached(priority: .userInitiated) { elementMap(app.pid, maxElements, registry) }

        var shot: LiveScreenshot?
        if wantImage, windows.complete, !windows.windows.isEmpty {
            do {
                shot = try await screenshot(app.pid)
            } catch let error as ScreenCaptureError where error == .noTargetWindow {
                shot = nil      // no capturable window: elements without an image
            } catch {
                scanTask.cancel(); mapTask.cancel()
                _ = await scanTask.value
                _ = await mapTask.value
                try Task.checkCancellation()
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return Self.errorPayload(opId, text)
            }
        }
        // W4: the windows must not have changed while the capture ran.
        let windowsAfter = shot == nil ? windows : windowList(app.pid)
        let scan = await scanTask.value
        let map = await mapTask.value
        try Task.checkCancellation()

        let displaySize = shot.map { CGSize(width: $0.widthPt, height: $0.heightPt) } ?? .zero
        // Ruling 103: an unbuilt web area (any app, detected or not) withholds
        // the image, whether the capped map or the uncapped scan found it.
        let imageAllowed = shot != nil && scan.complete && !freshlyEnabled && treeReady(app.pid)
            && !map.webAreaUnbuilt && !scan.unbuiltWebArea
            && windowsAfter.complete && Self.sameWindows(windows.frames, windowsAfter.frames)
            && Self.captureIsCovered(shot?.windows ?? [], walked: scan.walked, display: displaySize)
        var encoded = ""
        if let shot, imageAllowed {
            let imageScale = shot.widthPt > 0 ? CGFloat(shot.image.width) / CGFloat(shot.widthPt) : 1
            let elements = map.elements
            let redact = scan.frames
            let annotate = self.annotate
            // Fail closed: if annotation (redaction) fails, no image is sent. The encode is
            // last, so no pixel of a redacted field is in the JPEG (protocol C18).
            let jpeg: String? = await Task.detached(priority: .userInitiated) {
                guard let annotated = annotate(shot.image, elements, imageScale, redact) else { return nil }
                return Self.jpegData(annotated)?.base64EncodedString()
            }.value
            encoded = jpeg ?? ""
        }
        let geometry = shot.map { DisplayGeometry(widthPt: $0.widthPt, heightPt: $0.heightPt, scale: $0.scale) }
            ?? display()

        var payload: [String: Any] = [
            "op_id": opId,
            "screenshot_png_b64": encoded,
            "width_pt": geometry.widthPt,
            "height_pt": geometry.heightPt,
            "scale": geometry.scale,
            "app_name": app.name,
            "bundle_id": app.bundleID,
            "window_title": map.windowTitle,
            "url": map.url,
            "elements": map.elements.map(\.wirePayload),
            "truncated": map.truncated,
            "tier": map.tier,
        ]
        // Only with an image: missing means png on the wire, and there is nothing to describe.
        if !encoded.isEmpty { payload["screenshot_mime"] = Self.modelImageMime }
        if let fullscreen = map.windowFullscreen { payload["window_fullscreen"] = fullscreen }
        return payload
    }
    /// Ruling 70: every captured window is either (a) a frame the scan walked
    /// (each edge within 2 pt), or (b) a small menu/popover/tooltip window at
    /// layer ≥ 101 (each side ≤ 50% of the display, area ≤ 25%). The (b)
    /// windows TOGETHER may cover at most 25% of the display, and an empty
    /// list is not covered (L3: nothing proves what the image holds).
    static func captureIsCovered(_ captured: [CapturedWindow], walked: [CGRect], display: CGSize) -> Bool {
        guard !captured.isEmpty else { return false }
        let displayArea = display.width * display.height
        var unscannedArea: CGFloat = 0
        for w in captured {
            if walked.contains(where: { framesMatch($0, w.frame) }) { continue }
            guard w.layer >= 101, display.width > 0, display.height > 0 else { return false }
            let area = w.frame.width * w.frame.height
            guard w.frame.width <= display.width * 0.5, w.frame.height <= display.height * 0.5,
                  area <= displayArea * 0.25 else { return false }
            unscannedArea += area
        }
        return unscannedArea <= displayArea * 0.25
    }

    static func framesMatch(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }

    /// The same set of frames (each matched once, within 2 pt).
    static func sameWindows(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        guard a.count == b.count else { return false }
        var remaining = b
        for frame in a {
            guard let i = remaining.firstIndex(where: { framesMatch($0, frame) }) else { return false }
            remaining.remove(at: i)
        }
        return true
    }

    static func errorPayload(_ opId: String, _ text: String) -> [String: Any] {
        ["op_id": opId, "error": text]
    }

    /// The format of the model image and what `screenshot_mime` says (protocol C18).
    static let modelImageMime = "image/jpeg"
    /// JPEG quality of the model image: text and UI chrome stay legible, at a fraction of
    /// a PNG's size.
    static let modelImageQuality: CGFloat = 0.8

    /// JPEG-encodes an (already redacted and annotated) image. The image is opaque, so the
    /// white background only guards against a stray alpha channel turning black.
    static func jpegData(_ image: CGImage, quality: CGFloat = ScreenStateProvider.modelImageQuality) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1),
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
#endif
