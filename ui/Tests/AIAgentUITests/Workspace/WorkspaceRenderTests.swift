#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

/// Light, dark and Reduce Motion renders of the workspace views (static snapshot path:
/// ImageRenderer can't draw scroll views). PNGs only when WORKSPACE_RENDER_DIR is set.
enum WorkspaceRenderMode: String, CaseIterable, Sendable {
    case light, dark, reduceMotion
    var scheme: ColorScheme { self == .dark ? .dark : .light }
}

@MainActor
enum WorkspaceRender {
    static func image<V: View>(_ view: V, mode: WorkspaceRenderMode, name: String) -> CGImage? {
        let content = ZStack {
            Color(nsColor: .windowBackgroundColor)
            view
        }
            .fixedSize()
            .environment(\.staticSnapshotRendering, true)
            .environment(\.workspaceNowMs, RunFixtures.baseMs + 9 * 60_000)
            .environment(\.colorScheme, mode.scheme)
            .forceReducedMotion(mode == .reduceMotion)
        var image: CGImage?
        NSAppearance(named: mode == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            image = renderer.cgImage
        }
        if let dir = ProcessInfo.processInfo.environment["WORKSPACE_RENDER_DIR"], let image,
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(mode.rawValue).png"))
        }
        return image
    }

    static func meanLuminance(_ image: CGImage) -> Double {
        let rep = NSBitmapImageRep(cgImage: image)
        var total = 0.0, count = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.5 else { continue }
                total += 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                count += 1
            }
        }
        return count == 0 ? 0 : total / Double(count)
    }

    /// Renders in all three modes; returns light and dark for a luminance check.
    static func allModes<V: View>(_ view: @autoclosure () -> V, name: String) -> (light: CGImage?, dark: CGImage?, reduce: CGImage?) {
        (image(view(), mode: .light, name: name), image(view(), mode: .dark, name: name),
         image(view(), mode: .reduceMotion, name: name))
    }
}

@Suite("Workspace renders")
@MainActor
struct WorkspaceRenderTests {
    @Test func cardRendersInLightDarkReduceMotion() throws {
        let store = RunFixtures.demoStore()
        let entry = try #require(store.entry("run-demo-1"))
        let shots = WorkspaceRender.allModes(
            AgentRunCard(entry: entry, number: 1, isTarget: true, isSelected: true,
                        onSelect: {}, onSteer: {}, onStop: {}).frame(width: 240),
            name: "card")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(shots.reduce != nil)
        #expect(light.width == 240)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }

    @Test func boardRendersFourColumnsWithDemo() throws {
        let store = RunFixtures.demoStore()
        let navigation = WorkspaceNavigation(steering: SteeringController(sender: PreviewSteerSender()))
        let board = WorkspaceBoardView(index: BoardIndex(store: store), store: store, workspaceID: "ledger-app",
                                 navigation: navigation, onStop: { _ in })
            .frame(width: 960, height: 620)
        let shots = WorkspaceRender.allModes(board, name: "board")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(light.width == 960 && light.height == 620)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}
#endif
