#if os(macOS)
import SwiftUI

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
            MainPanelView(appState: appState)
        }
    }
}
#endif
