#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Desktop window layout", .serialized)
@MainActor
struct DesktopWindowLayoutTests {
    init() { _ = NSApplication.shared }
    @Test func nativeWindowKeepsContentBelowTitlebar() {
        let window = RedesignWindow.make(title: "Layout test",
            size: CGSize(width: 900, height: 600), minSize: CGSize(width: 720, height: 480),
            nativeChrome: true, content: Color.clear)
        defer { window.close() }
        #expect((window.contentViewController as? NSHostingController<Color>)?.sizingOptions == [])
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == .visible)
        #expect(!window.titlebarAppearsTransparent)
        #expect(!window.isMovableByWindowBackground)
        #expect(window.contentLayoutRect.height < window.frame.height)
        #expect(window.contentView?.bounds.size == CGSize(width: 900, height: 600))
    }

    @Test func existingWindowsKeepTheirFullSizeChrome() {
        let window = RedesignWindow.make(title: "Layout test",
            size: CGSize(width: 900, height: 600), minSize: CGSize(width: 720, height: 480),
            content: Color.clear)
        defer { window.close() }
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
    }

    @Test func viewportDoesNotGrowWhenChildIntrinsicSizeChanges() {
        let bounds = NSView()
        func root(_ width: CGFloat) -> some View {
            DesktopWorkspaceViewport {
                Color.clear.frame(width: width, height: 4000)
            }
            .background(LayoutBoundsProbe(view: bounds))
        }
        let host = NSHostingView(rootView: root(100))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        for width: CGFloat in [100, 4000, 120, 8000] {
            host.rootView = root(width)
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.size == CGSize(width: 640, height: 360))
            #expect(bounds.frame.size == CGSize(width: 640, height: 360))
        }
    }

    @Test func workspaceAcceptsContainerProposalWithoutCompactMinimum() {
        let workspace = NSHostingView(rootView: Color.clear.modifier(
            DesktopTaskLayout(presentation: .workspace)))
        let compact = NSHostingView(rootView: Color.clear.modifier(
            DesktopTaskLayout(presentation: .compactPanel)))
        #expect(workspace.fittingSize.width < Theme.Size.panelMinWidth)
        #expect(workspace.fittingSize.height < Theme.Size.panelMinHeight)
        #expect(compact.fittingSize.width >= Theme.Size.panelMinWidth)
        #expect(compact.fittingSize.height >= Theme.Size.panelMinHeight)
    }
}
private struct LayoutBoundsProbe: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
