#if os(macOS)
import AppKit
import SwiftUI
import Testing
import Vision
@testable import AIAgentApp

/// Live-states smoke harness: a surface hosted in a real (hidden, Ruling 46) window, so AppKit
/// lays it out and draws it as the app's window would.
///
/// What it measures, and why this way: SwiftUI's elements don't appear in the in-process
/// accessibility tree of a hosting view, and ImageRenderer can't draw split or scroll views, so
/// "not blank" is read from the window's own drawing: the share of pixels that differ from the
/// background ("ink"), the text a person can read in it (on-device recognition) and that text's
/// contrast. The drawing is composited over the window's real background first: cacheDisplay
/// leaves what the window frame paints (the panes' base) transparent.
@MainActor
final class SmokeHost {
    final class CountingHostingView: NSHostingView<AnyView> {
        private(set) var layouts = 0
        override func layout() {
            layouts += 1
            super.layout()
        }
        func resetLayouts() { layouts = 0 }
    }

    let window: NSWindow
    let host: CountingHostingView
    let scheme: ColorScheme

    init<V: View>(_ view: V, size: CGSize = CGSize(width: 1400, height: 880), scheme: ColorScheme) {
        self.scheme = scheme
        host = CountingHostingView(rootView: AnyView(view.environment(\.colorScheme, scheme)))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled, .resizable, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        HiddenTestWindow.orderIn(window)
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }

    /// Lets AppKit and SwiftUI settle: runs the main run loop for `seconds`, drawing as the app would.
    func settle(_ seconds: Double = 0.6) async {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while ContinuousClock.now < end {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    // MARK: (a) Not blank

    /// The window as a person sees it: the host's drawing over the window's own background.
    func capture() -> CGImage? {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let drawn = rep.cgImage else { return nil }
        let rect = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
        guard let context = CGContext(data: nil, width: drawn.width, height: drawn.height,
                                      bitsPerComponent: 8, bytesPerRow: drawn.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var background = CGColor(gray: scheme == .dark ? 0.12 : 1, alpha: 1)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            background = window.backgroundColor.cgColor
        }
        context.setFillColor(background)
        context.fill(rect)
        context.draw(drawn, in: rect)
        let image = context.makeImage()
        // SMOKE_DUMP_DIR=<folder> writes each capture, to see what a failing check saw.
        if let dir = ProcessInfo.processInfo.environment["SMOKE_DUMP_DIR"], let image {
            let rep = NSBitmapImageRep(cgImage: image)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "\(dir)/smoke-\(scheme)-\(Int(Date().timeIntervalSince1970 * 1000)).png"))
        }
        return image
    }

    /// The share of the window's pixels that differ clearly from its dominant colour ("ink"):
    /// a window of empty panes (the owner's blank Run Board) is near zero.
    func inkRatio() -> Double? {
        capture().map(SmokeHost.ink)
    }

    /// One piece of readable text and its WCAG contrast (light vs dark end of its box).
    struct ReadText {
        let string: String
        let contrast: Double
    }

    /// The text a person can read in the window: missing, clipped or invisible text isn't found,
    /// and text drawn too close to its background shows up with a low contrast.
    func readText() -> [ReadText] {
        guard let image = capture(), let pixels = SmokeHost.rgba(image) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let string = observation.topCandidates(1).first?.string else { return nil }
            return ReadText(string: string,
                            contrast: SmokeHost.contrast(pixels, image.width, image.height, observation.boundingBox))
        }
    }

    static func ink(_ image: CGImage) -> Double {
        guard let pixels = rgba(image) else { return 0 }
        let count = image.width * image.height
        var histogram: [UInt32: Int] = [:]
        let step = max(1, count / 200_000)
        var sampled = 0
        var index = 0
        while index < count {
            let o = index * 4
            let key = (UInt32(pixels[o] >> 3) << 10) | (UInt32(pixels[o + 1] >> 3) << 5) | UInt32(pixels[o + 2] >> 3)
            histogram[key, default: 0] += 1
            sampled += 1
            index += step
        }
        guard let dominant = histogram.max(by: { $0.value < $1.value })?.key else { return 0 }
        let dr = Int((dominant >> 10) & 31), dg = Int((dominant >> 5) & 31), db = Int(dominant & 31)
        var ink = 0
        for (key, count) in histogram {
            let r = Int((key >> 10) & 31), g = Int((key >> 5) & 31), b = Int(key & 31)
            if abs(r - dr) + abs(g - dg) + abs(b - db) > 6 { ink += count }
        }
        return Double(ink) / Double(max(sampled, 1))
    }

    static func rgba(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    /// WCAG contrast ratio between the light and dark ends (95th / 5th luminance percentile)
    /// of the pixels in a normalized box (bottom-left origin, as Vision gives it).
    static func contrast(_ pixels: [UInt8], _ width: Int, _ height: Int, _ box: CGRect) -> Double {
        let x0 = max(0, Int(box.minX * Double(width))), x1 = min(width, Int(box.maxX * Double(width)))
        // The bitmap's first row is the image's top; Vision's y grows upwards.
        let top = max(0, Int((1 - box.maxY) * Double(height)))
        let bottom = min(height, Int((1 - box.minY) * Double(height)))
        func linear(_ value: UInt8) -> Double {
            let c = Double(value) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var luminances: [Double] = []
        for y in top..<max(top, bottom) {
            for x in x0..<max(x0, x1) {
                let o = (y * width + x) * 4
                luminances.append(0.2126 * linear(pixels[o]) + 0.7152 * linear(pixels[o + 1])
                                  + 0.0722 * linear(pixels[o + 2]))
            }
        }
        guard luminances.count > 8 else { return 1 }
        luminances.sort()
        let dark = luminances[luminances.count * 5 / 100], light = luminances[luminances.count * 95 / 100]
        return (light + 0.05) / (dark + 0.05)
    }

    // MARK: (b) No layout loop

    /// Main-thread CPU (ms) and host layout passes over `seconds` of idling (run loop pumped).
    func idle(_ seconds: Double = 2) async -> (cpuMs: Double, layouts: Int) {
        host.resetLayouts()
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        await settle(seconds)
        let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
        return (cpu, host.layouts)
    }
}
#endif
