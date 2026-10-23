#if os(macOS)
import CoreGraphics
import Vision
import AppKit
import ScreenCaptureKit

// MARK: - Result Type

/// Encapsulates a screen capture with OCR text and scaled image data.
struct ScreenCaptureResult: Sendable {
    let imageData: Data   // JPEG bytes (scaled to maxDimension)
    let ocrText: String   // Vision-framework OCR text
    let width: Int
    let height: Int
}

/// What a live capture needs to know about one window (pure stand-in for SCWindow).
struct CaptureWindow: Sendable, Equatable {
    let id: CGWindowID
    let ownerPid: pid_t?
    let onScreen: Bool
    /// Global points, top-left origin.
    var frame: CGRect = .zero
    /// 0 = normal window; > 0 = menus, popovers, tooltips.
    var layer: Int = 0
}

// MARK: - Errors

enum ScreenCaptureError: LocalizedError, Sendable {
    case captureFailedNoPermission
    case encodingFailed
    case noDisplayFound
    case unsupportedRuntime
    case noTargetWindow

    var errorDescription: String? {
        switch self {
        case .captureFailedNoPermission:
            return "Screen capture failed — screen recording permission may not be granted"
        case .encodingFailed:
            return "Failed to encode screenshot as JPEG"
        case .noDisplayFound:
            return "No display found to capture"
        case .unsupportedRuntime:
            return "Screen capture requires macOS 26 or newer runtime APIs"
        case .noTargetWindow:
            return "The app being controlled has no window on screen"
        }
    }
}

// MARK: - Service

/// Read-only screen capture service using native ScreenCaptureKit + Vision.
///
/// Captures the full screen via `SCScreenshotManager`, runs accurate
/// OCR through Vision's text recognition APIs, and scales the image
/// down to a max dimension for efficient IPC transmission.
///
/// Production features:
/// - Dynamic Retina scale factor (not hardcoded × 2)
/// - Self-exclusion: excludes the AI Agent's own window from capture
/// - HDR screenshot presets on macOS 15+ (WWDC24)
/// - RecognizeDocumentsRequest for paragraph-level OCR on macOS 26+ (WWDC25)
final class ScreenCaptureService: Sendable {

    static let shared = ScreenCaptureService()

    /// Maximum pixel dimension (longest edge) for the transmitted image.
    /// Full-resolution is used for OCR; only the transmitted copy is scaled.
    private let maxDimension: CGFloat = 2048

    // MARK: - Capture

    /// Captures the full screen, runs OCR at native resolution, and returns
    /// a scaled JPEG plus the extracted text.
    ///
    /// - The agent's own window is excluded from the capture to avoid the
    ///   "hall of mirrors" effect and reduce token waste.
    /// - On macOS 15+, uses HDR screenshot presets for better detail.
    /// - On macOS 26+, uses `RecognizeDocumentsRequest` for paragraph-level OCR.
    ///
    /// - Throws: `ScreenCaptureError` if the capture or encoding fails.
    func captureScreen() async throws -> ScreenCaptureResult {
        let cgImage = try await captureRawCGImage()

        // OCR at full resolution for best text recognition
        let ocrText = try await performOCR(on: cgImage)

        // Scale for IPC / model input (keeps token cost sane), encode JPEG
        let scaled = scaleImage(cgImage, maxDimension: maxDimension)
        let bitmapRep = NSBitmapImageRep(cgImage: scaled)
        guard let jpegData = bitmapRep.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.85]
        ) else {
            throw ScreenCaptureError.encodingFailed
        }

        return ScreenCaptureResult(
            imageData: jpegData,
            ocrText: ocrText,
            width: scaled.width,
            height: scaled.height
        )
    }

    /// Computer-use capture: a scaled PNG of the screen, no OCR.
    ///
    /// The computer-use model **requires PNG** in its function responses (it
    /// rejects JPEG), and it reads the pixels directly so the OCR pass is pure
    /// overhead here. Coordinates are normalized (0-999) by the model, so the
    /// scaled pixel size doesn't affect action placement — the caller pairs
    /// this with the display's point size.
    func capturePNG() async throws -> Data {
        let cgImage = try await captureRawCGImage()
        let scaled = scaleImage(cgImage, maxDimension: maxDimension)
        let bitmapRep = NSBitmapImageRep(cgImage: scaled)
        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            throw ScreenCaptureError.encodingFailed
        }
        return pngData
    }

    /// Live computer-use capture: the primary display (the one whose top-left
    /// is the origin of every element frame, protocol C5), rendered at most
    /// `maxLongEdge` pixels on the long edge, showing ONLY the on-screen windows
    /// of `targetPid` (never one of this process). Every included window's
    /// frame and layer is returned, so the provider can check, after the scan,
    /// that the image holds nothing the secure scan did not walk (Ruling 70).
    func captureLiveScreenshot(targetPid: pid_t, maxLongEdge: Int = ScreenCaptureService.liveMaxLongEdge) async throws -> LiveScreenshot {
        // The ScreenCaptureKit call is the permission probe (as in
        // PermissionsManager): without the grant it throws — fail closed.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailedNoPermission
        }
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID })
            ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }
        let wanted = Set(Self.windowIDsToCapture(
            content.windows.map {
                CaptureWindow(id: $0.windowID, ownerPid: $0.owningApplication?.processID, onScreen: $0.isOnScreen,
                              frame: $0.frame, layer: $0.windowLayer)
            },
            targetPid: targetPid,
            ownPid: ProcessInfo.processInfo.processIdentifier
        ))
        let windows = content.windows.filter { wanted.contains($0.windowID) }
        guard !windows.isEmpty else { throw ScreenCaptureError.noTargetWindow }
        let filter = SCContentFilter(display: display, including: windows)

        let widthPt = display.width, heightPt = display.height
        let backing = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                == display.displayID
        }?.backingScaleFactor ?? 2.0
        // Render straight at the target size (no full-res capture + resample).
        let size = Self.liveCaptureSize(widthPt: widthPt, heightPt: heightPt, backingScale: Double(backing),
                                        maxLongEdge: maxLongEdge)
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return LiveScreenshot(image: image, widthPt: widthPt, heightPt: heightPt, scale: Double(backing),
                              windows: windows.map { CapturedWindow(frame: $0.frame, layer: $0.windowLayer) })
    }

    /// The longest edge, in pixels, of a live computer-use capture (A3). The model reads a
    /// 1440 px image as well as a 1920 px one, at a fraction of the encode, upload and
    /// token cost.
    static let liveMaxLongEdge = 1440

    /// The pixel size a live capture is rendered at (pure, for tests): the display's
    /// backing scale, reduced so the long edge is at most `maxLongEdge`. Never above the
    /// backing scale, so a small display is not scaled up.
    static func liveCaptureSize(widthPt: Int, heightPt: Int, backingScale: Double,
                                maxLongEdge: Int) -> (width: Int, height: Int) {
        let longest = Double(max(widthPt, heightPt))
        let factor = min(backingScale, Double(maxLongEdge) / max(longest, 1))
        return (max(1, Int((Double(widthPt) * factor).rounded())),
                max(1, Int((Double(heightPt) * factor).rounded())))
    }

    /// The windows a live capture includes (pure, for tests): on-screen
    /// windows owned by `targetPid`, never one owned by this process. Whether
    /// the image may be SENT is decided later against what the scan walked.
    static func windowIDsToCapture(_ windows: [CaptureWindow], targetPid: pid_t, ownPid: pid_t) -> [CGWindowID] {
        guard targetPid != ownPid else { return [] }
        return windows.filter { $0.onScreen && $0.ownerPid == targetPid && $0.ownerPid != ownPid }.map(\.id)
    }

    /// Shared capture path: full-resolution screenshot of the main display,
    /// excluding our own window. Used by both the JPEG+OCR read-screen path
    /// and the PNG computer-use path.
    private func captureRawCGImage() async throws -> CGImage {
        guard #available(macOS 26, *) else {
            throw ScreenCaptureError.unsupportedRuntime
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true
        )
        guard let display = content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }

        let selfApp = content.applications.first {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier
        }
        let excludedApps = selfApp.map { [$0] } ?? []
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration(preset: .captureHDRScreenshotLocalDisplay)
        let scaleFactor = Int(NSScreen.main?.backingScaleFactor ?? 2.0)
        config.width = display.width * scaleFactor
        config.height = display.height * scaleFactor
        config.showsCursor = true

        return try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: config
        )
    }

    // MARK: - Private Helpers — OCR

    /// Performs OCR on the given image, using the best available API.
    ///
    /// - macOS 26+: `RecognizeDocumentsRequest` (WWDC25) — returns structured
    ///   paragraphs, tables, and semantic entities (emails, URLs, phones).
    private func performOCR(on image: CGImage) async throws -> String {
        guard #available(macOS 26, *) else {
            throw ScreenCaptureError.unsupportedRuntime
        }
        return try await performDocumentOCR(on: image)
    }

    /// Modern OCR using RecognizeDocumentsRequest (macOS 26+).
    /// Returns paragraph-grouped text with double-newline separators.
    @available(macOS 26, *)
    private func performDocumentOCR(on image: CGImage) async throws -> String {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.useLanguageCorrection = true
        let observations = try await request.perform(on: image)
        let paragraphs = observations.first?.document.paragraphs
            .map { $0.transcript } ?? []
        return paragraphs.joined(separator: "\n\n")
    }

    // MARK: - Private Helpers — Image Scaling

    private func scaleImage(_ image: CGImage, maxDimension: CGFloat) -> CGImage {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let longest = max(w, h)

        // No scaling needed if already within bounds
        if longest <= maxDimension { return image }

        let scale = maxDimension / longest
        let newW = Int(w * scale)
        let newH = Int(h * scale)

        guard let context = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: image.bitsPerComponent,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: image.bitmapInfo.rawValue
        ) else {
            return image  // Fallback: return unscaled
        }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return context.makeImage() ?? image
    }
}
#endif
