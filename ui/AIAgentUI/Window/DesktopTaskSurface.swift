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
                .background(DesktopViewportGeometryProbe(targetSize: viewport.size))
                #endif
        }
    }
}

#if DEBUG && os(macOS)
/// Geometry only; never logs session identifiers, text, paths or user content.
private struct DesktopViewportGeometryProbe: NSViewRepresentable {
    let targetSize: CGSize
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {
        view.targetSize = targetSize
        view.hasAnimation = context.transaction.animation == nil ? 0 : 1
        view.animationsDisabled = context.transaction.disablesAnimations ? 1 : 0
        // Keep only bounded numeric parameters from SwiftUI's animation description.
        // No arbitrary description text or user content enters the diagnostic.
        let description = String(describing: context.transaction.animation).prefix(512)
        view.transactionAnimationNumbers = description
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.+-eE").inverted)
            .compactMap(Double.init).prefix(16).map { String($0) }.joined(separator: ",")
        view.report()
    }

    final class ProbeView: NSView {
        var targetSize: CGSize = .zero
        var hasAnimation = 0
        var animationsDisabled = 0
        var transactionAnimationNumbers = ""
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
                + "contentLayout=\(NSStringFromRect(window.contentLayoutRect)) "
                + "target=\(NSStringFromSize(targetSize)) animation=\(hasAnimation) "
                + "disabled=\(animationsDisabled) animationNumbers=[\(transactionAnimationNumbers)]"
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
            || chat.pendingDestructiveToolCall != nil
    }

    /// The active chat's decision stays on its owning task surface. Run-specific cards
    /// are delivered to RunStore and continue to use the board and Inbox.
    func showsRunWorkspace(available: Bool) -> Bool {
        available && (surface == .panel || !Self.hasPendingApproval)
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
