#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Visual self-check (handoff brief): renders the main states to PNG when `T04_RENDER_DIR` is
// set, e.g.
//   T04_RENDER_DIR="$PWD/handoff/diff/04" swift test --package-path ui --filter PlanReviewRender
// Without the variable it only checks that every state lays out at the window size.

@MainActor
private func render<V: View>(_ view: V, dark: Bool) -> NSImage? {
    let content = view
        .environment(\.planReviewStaticLayout, true)
        .frame(width: PlanReviewMetrics.windowWidth, height: PlanReviewMetrics.windowHeight)
        .padding(24)
        .background(dark ? Color(white: 0.12) : Color(red: 0.91, green: 0.92, blue: 0.94))
        .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 1.5
    var image: NSImage?
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        image = renderer.nsImage
    }
    return image
}

@MainActor
private func write(_ image: NSImage?, name: String) throws {
    guard let dir = ProcessInfo.processInfo.environment["T04_RENDER_DIR"], let image,
          let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("app-\(name).png"))
}

@Test @MainActor func planReviewRenderStates() async throws {
    let cases: [(PlanReviewFixtures.State, Bool)] = [
        (.waiting, false), (.waiting, true), (.pending, false), (.pending, true), (.auth, false),
        (.applying, false), (.done, false), (.failed, false), (.declined, true), (.tree, false),
        (.tree, true), (.trashFilter, false), (.noMatch, false), (.medium, false), (.differs, false),
        (.why, false), (.large, false), (.largeTree, false),
    ]
    for (state, dark) in cases {
        let model = PlanReviewFixtures.model(state)
        await model.loadDiskInfo().value
        let view = PlanReviewView(model: model, showsWindowControls: true)
        let image = render(view, dark: dark)
        #expect((image?.size.width ?? 0) >= PlanReviewMetrics.windowWidth, "\(state)")
        try write(image, name: "\(state.rawValue)\(dark ? "-dark" : "")")
    }
}
#endif
