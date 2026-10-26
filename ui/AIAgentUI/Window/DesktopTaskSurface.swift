import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The container owns workspace dimensions; only the capture panel requests a panel size.
struct DesktopTaskLayout: ViewModifier {
    enum Presentation { case compactPanel, workspace }
    let presentation: Presentation

    @ViewBuilder func body(content: Content) -> some View {
        switch presentation {
        case .workspace:
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .compactPanel:
            content.frame(
                minWidth: Theme.Size.panelMinWidth,
                idealWidth: Theme.Size.panelIdealWidth,
                maxWidth: .infinity,
                minHeight: Theme.Size.panelMinHeight,
                idealHeight: Theme.Size.panelIdealHeight,
                maxHeight: .infinity
            )
        }
    }
}

/// Read-only geometry: descendant intrinsic sizes never become a new viewport proposal.
struct DesktopWorkspaceViewport<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            content()
                .frame(width: viewport.size.width, height: viewport.size.height,
                       alignment: .topLeading)
                .clipped()
                #if DEBUG && os(macOS)
                .background(DesktopViewportGeometryProbe())
                #endif
        }
    }
}

#if DEBUG && os(macOS)
/// Geometry only; never logs session identifiers, text, paths or user content.
private struct DesktopViewportGeometryProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) { view.report() }

    final class ProbeView: NSView {
        private var lastGeometry = ""
        private var reportsRemaining = 64
        private let diagnosticsEnabled = ProcessInfo.processInfo.environment[
            "AI_AGENT_LAYOUT_DIAGNOSTICS"] == "1"
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); report() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }
        func report() {
            guard diagnosticsEnabled, reportsRemaining > 0, let window else { return }
            let geometry = "viewport=\(NSStringFromRect(convert(bounds, to: nil))) "
                + "host=\(NSStringFromRect(window.contentView?.bounds ?? .zero)) "
                + "contentLayout=\(NSStringFromRect(window.contentLayoutRect))"
            guard geometry != lastGeometry else { return }
            lastGeometry = geometry
            reportsRemaining -= 1
            NSLog("DesktopGeometry %@", geometry)
        }
    }
}
#endif

#if os(macOS)

/// Only the selected native surface instantiates the task view. The session, draft,
/// attachments and approval registry remain owned by the existing shared stores.
@MainActor
final class DesktopTaskPresentation: ObservableObject {
    enum Surface: Equatable { case panel, workspace }
    static let shared = DesktopTaskPresentation()
    @Published var surface: Surface = .workspace

    static var hasPendingApproval: Bool {
        let chat = ChatState.shared
        return TimelineLive.pendingApproval(toolCall: chat.currentToolCall,
                    isCancellationInFlight: chat.isCancellationInFlight) != nil
            || AppState.shared.pendingDestructiveToolCall != nil
    }
}

private struct NativeWorkspaceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var nativeWorkspace: Bool {
        get { self[NativeWorkspaceKey.self] }
        set { self[NativeWorkspaceKey.self] = newValue }
    }
}

struct DesktopTaskSurface: View {
    let surface: DesktopTaskPresentation.Surface
    @ObservedObject var appState: AppState
    @ObservedObject private var presentation = DesktopTaskPresentation.shared

    var body: some View {
        if presentation.surface == surface {
            if surface == .workspace {
                DesktopWorkspaceViewport {
                    MainPanelView(appState: appState, presentation: .workspace)
                }
            } else {
                MainPanelView(appState: appState, presentation: .compactPanel)
            }
        }
    }
}
#endif
