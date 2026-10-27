import AppKit
import Foundation
import Testing

/// The only way a test puts a window on screen (Ruling 46): ordered in so AppKit lays it out,
/// draws it and lists it for Accessibility, but fully transparent, click-through, shadowless,
/// out of window cycling and never key or main, so the owner never sees or touches it while
/// any session runs the suite.
@MainActor
enum HiddenTestWindow {
    static func orderIn(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.orderFrontRegardless()
    }
}

@Suite("Ruling 46 · tests never show the owner a window")
@MainActor
struct HiddenTestWindowTests {
    @Test func anOrderedInTestWindowIsInvisibleAndUntouchable() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        HiddenTestWindow.orderIn(window)
        #expect(window.isVisible)                   // ordered in: AppKit lays it out and draws it
        #expect(window.alphaValue == 0)
        #expect(window.ignoresMouseEvents)
        #expect(!window.hasShadow)
        #expect(window.collectionBehavior.contains(.transient))
        #expect(window.collectionBehavior.contains(.ignoresCycle))
        #expect(!window.isKeyWindow)
        #expect(!window.isMainWindow)
    }

    /// Source rule: no test file orders a window in, makes one key or shows a window controller
    /// except through `HiddenTestWindow`. A window popping up over the owner's work while a
    /// session runs `swift test` is the failure this prevents.
    @Test func noTestOrdersAWindowInExceptThroughTheHiddenHelper() throws {
        let testsRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let pattern = try NSRegularExpression(pattern:
            #"\.(orderFront|orderFrontRegardless|makeKeyAndOrderFront|orderWindow|makeKey|makeMain|showWindow)\s*\("#)
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: testsRoot, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift", url.lastPathComponent != "HiddenTestWindow.swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("//") { continue }
                if pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    offenders.append("\(url.path.replacingOccurrences(of: testsRoot.path + "/", with: "")):\(index + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "Use HiddenTestWindow.orderIn(_:) instead: \(offenders)")
    }
}
