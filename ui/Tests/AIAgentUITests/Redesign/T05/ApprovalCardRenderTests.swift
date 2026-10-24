#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Visual self-check (handoff brief): renders the main states to PNG when
// `T05_RENDER_DIR` is set, e.g.
//   T05_RENDER_DIR="$PWD/handoff/diff/05" swift test --package-path ui --filter ApprovalCardRender
// Without the variable it only checks that every state lays out at a sane size.

@MainActor
private func render<V: View>(_ view: V, dark: Bool) -> (NSImage?, CGSize) {
    let content = view
        .padding(24)
        .background(dark ? Color(white: 0.12) : Color(red: 0.91, green: 0.92, blue: 0.94))
        .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    var image: NSImage?
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        image = renderer.nsImage
    }
    return (image, image?.size ?? .zero)
}

@MainActor
private func write(_ image: NSImage?, name: String) throws {
    guard let dir = ProcessInfo.processInfo.environment["T05_RENDER_DIR"], let image,
          let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(name).png"))
}

@Test @MainActor func approvalCardRenderStates() throws {
    let now = Date()
    let cases: [(String, ApprovalCardDemo, ApprovalCardStyle, Bool)] = [
        ("rm", .waiting, .inline, false),
        ("rm", .waiting, .inline, true),
        ("move", .waiting, .inline, false),
        ("mkdir", .waiting, .inline, false),
        ("rm", .noDeadline, .inline, false),
        ("rm", .touchID, .inline, false),
        ("rm", .last20, .inline, false),
        ("rm", .once, .inline, false),
        ("rm", .always, .inline, false),
        ("rm", .denied, .inline, false),
        ("rm", .timedOut, .inline, false),
        ("trash", .waiting, .bare, false),
        ("trash", .noDeadline, .bare, false),
        ("buy", .waiting, .floating, true),
        ("buy", .noDeadline, .floating, false),
    ]
    for (key, demo, style, dark) in cases {
        let view = ApprovalCardDemoView(key: key, demo: demo, style: style, now: now)
            .frame(width: style == .floating ? nil : ApprovalCardMetrics.prototypeWidth)
        let (image, size) = render(view, dark: dark)
        #expect(size.width > 300, "\(key)-\(demo)")
        #expect(size.height > 60, "\(key)-\(demo)")
        try write(image, name: "\(key)-\(demo.rawValue)-\(style)\(dark ? "-dark" : "")")
    }
    // Q-QA-1: the 300 × 400 minimum panel leaves the card 268 pt.
    let narrow: [(String, ApprovalCardDemo, ApprovalCardStyle)] = [
        ("rm", .noDeadline, .inline), ("rm", .last20, .inline), ("trash", .noDeadline, .bare),
    ]
    for (key, demo, style) in narrow {
        let view = ApprovalCardDemoView(key: key, demo: demo, style: style, now: now)
            .frame(width: ApprovalCardMetrics.minimumWidth)
        let (image, size) = render(view, dark: false)
        #expect(size.width == ApprovalCardMetrics.minimumWidth + 48, "\(key)-\(demo) min")
        try write(image, name: "\(key)-\(demo.rawValue)-\(style)-min")
    }
}
#endif
