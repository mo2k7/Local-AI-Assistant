#if os(macOS)
import ApplicationServices
import Foundation
import Testing
@testable import AIAgentApp

private enum FullscreenTestFailure: Error { case incorrectNativeState, unexpectedScreenshot }

private func fullscreenPayload(_ extra: [String: AnyObject],
                               errors: [String: AXError] = [:]) async throws -> [String: Any] {
    let tree = FakeAXTree()
    let content = tree.add(role: "AXStaticText", title: "Research")
    let window = tree.add(role: "AXWindow", title: "Safari", frame: (0, 0, 1440, 900),
                          children: [content], errors: errors, extra: extra)
    let map = AXElementMapBuilder.build(window: window, menuBar: nil,
        registry: ElementRegistry(), reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let provider = ScreenStateProvider(
        screenshot: { _ in throw CancellationError() },
        targetApp: { TargetApp(pid: 970_000, name: "Safari", bundleID: "com.apple.Safari") },
        enableTree: { _ in false },
        windowList: { _ in AXWindowListing(windows: [], complete: false) },
        elementMap: { _, _, _ in map },
        secureScan: { _ in SecureFieldScan(frames: [], complete: false) },
        display: { DisplayGeometry(widthPt: 1440, heightPt: 900, scale: 2) },
        accessibilityTrusted: { true }
    )
    return try await provider.capture(opId: "fullscreen-test", registry: ElementRegistry())
}

@Test(arguments: [true, false])
func fullscreenNativeStateSurvivesPerceptionWithoutScreenshot(value: Bool) async throws {
    let payload = try await fullscreenPayload(["AXFullScreen": NSNumber(value: value)])
    guard payload["window_fullscreen"] as? Bool == value else {
        throw FullscreenTestFailure.incorrectNativeState
    }
    guard payload["screenshot_png_b64"] as? String == "" else {
        throw FullscreenTestFailure.unexpectedScreenshot
    }
}

@Test func fullscreenUnavailableNeverGuessesFromWindowSizeOrText() async throws {
    let samples: [[String: AnyObject]] = [[:], ["AXFullScreen": "true" as NSString],
                                         ["AXFullScreen": NSNumber(value: 1)]]
    for extra in samples {
        let payload = try await fullscreenPayload(extra)
        guard payload["window_fullscreen"] == nil else {
            throw FullscreenTestFailure.incorrectNativeState
        }
    }
    let errored = try await fullscreenPayload(["AXFullScreen": NSNumber(value: true)],
                                              errors: ["AXFullScreen": .cannotComplete])
    guard errored["window_fullscreen"] == nil else {
        throw FullscreenTestFailure.incorrectNativeState
    }
}
#endif
