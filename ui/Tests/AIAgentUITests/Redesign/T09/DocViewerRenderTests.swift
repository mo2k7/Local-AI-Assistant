#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Visual self-check (handoff brief): renders every prototype state to PNG when
// `T09_RENDER_DIR` is set, e.g.
//   T09_RENDER_DIR="$PWD/handoff/diff/09" swift test --package-path ui --filter DocViewerRender
// Without the variable it only checks that every state lays out at the prototype size.
// `docViewerStaticRender` swaps PDFView / ScrollView for drawable stand-ins.

@MainActor
private func render<V: View>(_ view: V, dark: Bool) -> NSImage? {
    let content = view
        .environment(\.docViewerStaticRender, true)
        .padding(24)
        .background(dark ? Color(white: 0.12) : Color(red: 0.91, green: 0.92, blue: 0.94))
        .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    var image: NSImage?
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        image = renderer.nsImage
    }
    return image
}

@MainActor
private func write(_ image: NSImage?, name: String) throws {
    guard let dir = ProcessInfo.processInfo.environment["T09_RENDER_DIR"], let image,
          let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(name).png"))
}

@Test @MainActor func documentViewerRenderStates() throws {
    let cases: [(DocViewerDemo, Bool)] = [
        (.start, false), (.start, true),
        (.answer, false), (.answer, true),
        (.select, false),
        (.quote, false),
        (.edit, false), (.edit, true),
        (.saved, false),
        (.discarded, false),
        (.reading, false),
        (.streaming, false),
        (.notFound, false),
        (.live, false), (.live, true),
    ]
    for (demo, dark) in cases {
        let image = render(DocViewerFixtureView(demo: demo), dark: dark)
        #expect((image?.size.width ?? 0) >= 1100, "\(demo)")
        #expect((image?.size.height ?? 0) >= 720, "\(demo)")
        try write(image, name: "\(demo.rawValue)\(dark ? "-dark" : "")")
    }
}
#endif
