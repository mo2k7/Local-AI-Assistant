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
    var screenshot: @Sendable (_ targetPid: pid_t, _ axWindowFrames: [CGRect]) async throws -> LiveScreenshot
    var targetApp: @Sendable () -> TargetApp?
    /// True when this call newly enabled the AX tree (Chromium/Electron).
    var enableTree: @Sendable (_ pid: pid_t) -> Bool
    var windowList: @Sendable (_ pid: pid_t) -> AXWindowListing
    var elementMap: @Sendable (_ pid: pid_t, _ maxElements: Int) -> ElementMap
    var secureScan: @Sendable (_ windows: AXWindowListing) -> SecureFieldScan
    var display: @Sendable () -> DisplayGeometry
    var accessibilityTrusted: @Sendable () -> Bool
    /// Annotation seam (tests); nil means it could not draw.
    var annotate: @Sendable (CGImage, [LiveElement], CGFloat, [CGRect]) -> CGImage? = {
        MarkAnnotator.annotate(image: $0, elements: $1, scale: $2, redact: $3)
    }

    static let secureScanBudget: TimeInterval = 0.5

    static let live = ScreenStateProvider(
        screenshot: { pid, frames in
            try await ScreenCaptureService.shared.captureLiveScreenshot(targetPid: pid, axWindowFrames: frames)
        },
        targetApp: { TargetApp.current() },
        enableTree: { pid in AXEnablement.prepare(pid: pid) },
        windowList: { pid in AXElementMapBuilder.listWindows(pid: pid) },
        elementMap: { pid, maxElements in AXElementMapBuilder.build(pid: pid, maxElements: maxElements) },
        secureScan: { windows in
            AXElementMapBuilder.secureFieldScan(listing: windows, budget: secureScanBudget,
                                                reader: LiveAXReader(perCallTimeout: 0.25))
        },
        display: { DisplayGeometry.main() },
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
        let freshlyEnabled = enableTree(app.pid)
        let windows = windowList(app.pid)

        let (elementMap, secureScan, screenshot) = (self.elementMap, self.secureScan, self.screenshot)
        let scanTask = Task.detached(priority: .userInitiated) { secureScan(windows) }
        let mapTask = Task.detached(priority: .userInitiated) { elementMap(app.pid, maxElements) }

        var shot: LiveScreenshot?
        if windows.complete, !windows.windows.isEmpty {
            do {
                shot = try await screenshot(app.pid, windows.frames)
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
        let scan = await scanTask.value
        let map = await mapTask.value
        try Task.checkCancellation()

        var encoded = ""
        if let shot, scan.complete, !freshlyEnabled {
            let imageScale = shot.widthPt > 0 ? CGFloat(shot.image.width) / CGFloat(shot.widthPt) : 1
            let elements = map.elements
            let redact = scan.frames
            let annotate = self.annotate
            // Fail closed: if annotation (redaction) fails, no image is sent.
            let png: String? = await Task.detached(priority: .userInitiated) {
                guard let annotated = annotate(shot.image, elements, imageScale, redact) else { return nil }
                return Self.pngData(annotated)?.base64EncodedString()
            }.value
            encoded = png ?? ""
        }
        let geometry = shot.map { DisplayGeometry(widthPt: $0.widthPt, heightPt: $0.heightPt, scale: $0.scale) }
            ?? display()

        return [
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
