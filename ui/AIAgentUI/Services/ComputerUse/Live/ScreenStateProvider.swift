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
    /// How many target-app windows the image shows.
    var windowCount: Int = 1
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
/// an annotated screenshot of the primary display, without any of this app's
/// windows, plus the target app's element map.
///
/// The element map (≤ 1.0 s budget, Ruling 15) and the screenshot run
/// concurrently. Any failure becomes `{op_id, error}` (C1); it never throws
/// for a perception failure.
///
/// Redaction: the screenshot shows only the target app's windows. Secure
/// fields listed in the map are covered by `MarkAnnotator`. When the map does
/// not cover everything the image shows (it was truncated, or the target has
/// more than one window on screen), a separate secure-field scan (no values
/// read, own 0.3 s budget) finds the rest. If that scan cannot finish, the
/// payload carries NO image (`screenshot_png_b64: ""`) rather than one that
/// may show an unredacted field.
struct ScreenStateProvider: Sendable {
    var screenshot: @Sendable (_ targetPid: pid_t) async throws -> LiveScreenshot
    var targetApp: @Sendable () -> TargetApp?
    var elementMap: @Sendable (_ pid: pid_t, _ maxElements: Int) -> ElementMap
    var secureScan: @Sendable (_ pid: pid_t) -> SecureFieldScan
    var accessibilityTrusted: @Sendable () -> Bool
    /// Annotation seam (tests); nil means it could not draw.
    var annotate: @Sendable (CGImage, [LiveElement], CGFloat, [CGRect]) -> CGImage? = {
        MarkAnnotator.annotate(image: $0, elements: $1, scale: $2, redact: $3)
    }

    static let live = ScreenStateProvider(
        screenshot: { pid in try await ScreenCaptureService.shared.captureLiveScreenshot(targetPid: pid) },
        targetApp: { TargetApp.current() },
        elementMap: { pid, maxElements in AXElementMapBuilder.build(pid: pid, maxElements: maxElements) },
        secureScan: { pid in AXElementMapBuilder.secureFieldScan(pid: pid) },
        accessibilityTrusted: { AXIsProcessTrusted() }
    )

    /// The exact `computer.screen_state` params for the perceive `opId`.
    /// Throws only `CancellationError`.
    func capture(opId: String, maxElements: Int = 400) async throws -> sending [String: Any] {
        guard accessibilityTrusted() else {
            return Self.errorPayload(opId, "Accessibility permission is not granted")
        }
        guard let app = targetApp() else {
            return Self.errorPayload(opId, "There is no app window to read")
        }
        let elementMap = self.elementMap
        let mapTask = Task.detached(priority: .userInitiated) { elementMap(app.pid, maxElements) }

        let shot: LiveScreenshot
        do {
            shot = try await screenshot(app.pid)
        } catch {
            mapTask.cancel()
            _ = await mapTask.value
            try Task.checkCancellation()
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return Self.errorPayload(opId, text)
        }
        let map = await mapTask.value
        try Task.checkCancellation()

        var redact: [CGRect] = []
        var imageAllowed = true
        if map.truncated || shot.windowCount > 1 {
            let secureScan = self.secureScan
            let scan = await Task.detached(priority: .userInitiated) { secureScan(app.pid) }.value
            redact = scan.frames
            imageAllowed = scan.complete
        }
        try Task.checkCancellation()

        var encoded = ""
        if imageAllowed {
            let imageScale = shot.widthPt > 0 ? CGFloat(shot.image.width) / CGFloat(shot.widthPt) : 1
            let elements = map.elements
            let annotate = self.annotate
            // Fail closed: if annotation (redaction) fails, no image is sent.
            let png: String? = await Task.detached(priority: .userInitiated) { [redact] in
                guard let annotated = annotate(shot.image, elements, imageScale, redact) else { return nil }
                return Self.pngData(annotated)?.base64EncodedString()
            }.value
            encoded = png ?? ""
        }

        return [
            "op_id": opId,
            "screenshot_png_b64": encoded,
            "width_pt": shot.widthPt,
            "height_pt": shot.heightPt,
            "scale": shot.scale,
            "app_name": app.name,
            "bundle_id": app.bundleID,
            "window_title": map.windowTitle,
            "url": map.url,
            "elements": map.elements.map(\.wirePayload),
            "truncated": map.truncated,
            "tier": map.tier,
        ]
    }

    static func errorPayload(_ opId: String, _ text: String) -> [String: Any] {
        ["op_id": opId, "error": text]
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
#endif
