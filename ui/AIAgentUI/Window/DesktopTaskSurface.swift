import SwiftUI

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
            MainPanelView(appState: appState,
                presentation: surface == .workspace ? .workspace : .compactPanel)
        }
    }
}
#endif
