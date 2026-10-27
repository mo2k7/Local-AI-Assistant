//
//  AIAgentUIApp.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Main app entry point
//

import SwiftUI
#if os(iOS)
import AppIntents
#endif

struct GeminiModelOption: Identifiable, Hashable, Codable {
    let name: String
    let displayName: String
    let description: String
    let supportedActions: [String]
    let inputTokenLimit: Int
    let outputTokenLimit: Int
    let isPreview: Bool
    let supportsDeepThink: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case displayName = "display_name"
        case description
        case supportedActions = "supported_actions"
        case inputTokenLimit = "input_token_limit"
        case outputTokenLimit = "output_token_limit"
        case isPreview = "is_preview"
        case supportsDeepThink = "supports_deep_think"
    }

    var id: String { name }

    var resolvedDisplayName: String {
        displayName.isEmpty ? name : displayName
    }

    var resolvedDescription: String {
        if !description.isEmpty {
            return description
        }
        if supportsDeepThink {
            return "Supports native deep-think controls."
        }
        return "Live Gemini model discovered from the backend catalog."
    }

    static func placeholder(name: String) -> GeminiModelOption {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = normalizedName.isEmpty ? "Loading live Gemini catalog…" : normalizedName
        return GeminiModelOption(
            name: normalizedName,
            displayName: fallbackName,
            description: normalizedName.isEmpty
                ? "Model catalog will populate after the backend loads the live Gemini model list."
                : "Stored model selection. Connect to refresh the live Gemini catalog.",
            supportedActions: [],
            inputTokenLimit: 0,
            outputTokenLimit: 0,
            isPreview: Self.isPreviewModelIdentifier(normalizedName),
            supportsDeepThink: Self.supportsDeepThink(modelID: normalizedName)
        )
    }

    static func supportsDeepThink(modelID: String) -> Bool {
        let normalized = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.hasPrefix("gemini-") else { return false }
        let versionPart = normalized.dropFirst("gemini-".count)
        var digits = ""
        var components: [Int] = []
        for character in versionPart {
            if character.isNumber {
                digits.append(character)
                continue
            }
            if character == ".", !digits.isEmpty {
                components.append(Int(digits) ?? 0)
                digits.removeAll(keepingCapacity: true)
                continue
            }
            break
        }
        if !digits.isEmpty {
            components.append(Int(digits) ?? 0)
        }
        let major = components.indices.contains(0) ? components[0] : 0
        let minor = components.indices.contains(1) ? components[1] : 0
        if major >= 3 { return true }
        return major == 2 && minor >= 5
    }

    static func isPreviewModelIdentifier(_ modelID: String) -> Bool {
        let normalized = modelID.lowercased()
        return normalized.contains("preview") || normalized.contains("exp") || normalized.contains("experimental")
    }
}

#if os(macOS)

/// Main application entry point
@main
struct AIAgentUIApp: App {
    
    // MARK: - Properties
    
    /// App delegate for handling lifecycle events and hotkeys
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    /// Shared app state
    @StateObject private var appState = AppState.shared
    
    // MARK: - Body
    
    var body: some Scene {
        MenuBarExtra("AI Agent", systemImage: "brain") {
            MenuBarView()
                .environmentObject(appState)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    AgentWindowController.shared.showSettings(appState: appState)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // Window › Run Board: the menu bar item's ⌘⇧B only works while that menu is open
            // (and the icon can sit behind the notch), so the app's own menu carries it too.
            CommandGroup(after: .windowArrangement) {
                Button("Run Board") { RunBoardWindowController.shared.show() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            // Session 2: the Inbox and the Skills library.
            CommandGroup(after: .windowList) {
                Button("Inbox") { BackgroundWindows.shared.showInbox() }
                    .keyboardShortcut(BackgroundEntryPoints.inboxKey, modifiers: BackgroundEntryPoints.menuModifiers)
                Button("Skills") { BackgroundWindows.shared.showSkills() }
                    .keyboardShortcut(BackgroundEntryPoints.skillsKey, modifiers: BackgroundEntryPoints.menuModifiers)
            }
        }
    }
}

// MARK: - Shared settings models

/// The permission view model shared by settings consumers and first-run setup. A view model over
/// backend IPC (C4): it keeps nothing of its own.
@MainActor
final class AppSettingsStores {
    static let shared = AppSettingsStores()

    let permissions: PermissionStore
    let toolModel: ToolPermissionsModel

    init(appState: AppState = .shared) {
        let store = PermissionStore(backend: LivePermissionBackend(shell: appState.shellAllowListService))
        permissions = store
        toolModel = ToolPermissionsModel(store: store, gate: TouchIDGateModel())
    }
}

// MARK: - Menu Bar View

/// Menu bar dropdown content
struct MenuBarView: View {
    
    @EnvironmentObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState = .shared
    @ObservedObject var inbox: InboxModel = .shared
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Status row
            HStack {
                Circle()
                    .fill(connectionState.isConnected ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(connectionState.isConnected ? "Connected" : "Disconnected")
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            
            Divider()
            
            // Actions
            Button(action: { AgentWindowController.shared.show(tab: .timeline) }) {
                Label("Open Workspace", systemImage: "macwindow")
            }
            Button(action: { RunBoardWindowController.shared.show() }) {
                Label("Run Board", systemImage: IconKey.list.systemName)
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            // Session 2: the Inbox (what needs you) and the Skills library.
            Button(action: { BackgroundWindows.shared.showInbox() }) {
                Label(BackgroundEntryPoints.inboxTitle(openCount: inbox.openCount),
                      systemImage: BackgroundEntryPoints.inboxSymbol(openCount: inbox.openCount))
            }
            Button(action: { BackgroundWindows.shared.showSkills() }) {
                Label("Skills", systemImage: "book")
            }
            Button(action: { FloatingPanelController.shared.toggle() }) {
                Label(
                    appState.isPanelVisible ? "Hide Panel" : "Show Panel",
                    systemImage: appState.isPanelVisible ? "eye.slash" : "eye"
                )
            }
            // ⌘K opens the command palette while the panel is in front (`PanelHotkeyRouter`);
            // ⌘⇧K always shows or hides the panel, so that is the key this item names.
            .keyboardShortcut("k", modifiers: [.command, .shift])
            
            Button(action: { Task { await appState.reconnect() } }) {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
            .disabled(connectionState.isConnected)
            
            Divider()
            
            Button(action: { NSApplication.shared.terminate(nil) }) {
                Label("Quit AI Agent", systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .frame(width: 200)
    }
}

#else

@main
struct AIAgentUIApp: App {
    @StateObject private var appState = AppState.shared

    /// Wire the iOS `UIApplicationDelegate` so silent-notification
    /// wake-ups from the Siri intent extension arrive at
    /// `IOSAppDelegate.application(_:didReceiveRemoteNotification:…)`.
    /// See `AppDelegate.swift` (iOS section) and spec §4.4.
    #if os(iOS)
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) private var iosAppDelegate
    #endif

    /// Onboarding trigger — set to `true` once the user has an API key
    /// (or skips API-key setup) so we know the user is past the
    /// initial setup step.  Written from the API-key flow in
    /// `InlineSettingsView`; read here to decide whether to present
    /// the folder-access onboarding sheet.
    @AppStorage("aiagent.apiKeyConfigured") private var apiKeyConfigured: Bool = false
    @AppStorage("aiagent.onboarded.folders") private var foldersOnboarded: Bool = false

    init() {
        AgentShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            MainPanelView(appState: appState)
                .background(Color.panelBackground.ignoresSafeArea())
                .task {
                    // Step 1: Start the app engine
                    await appState.startup()

                    // Step 2: Only after startup, setup the floating search overlay
                    // This ensures the window scene is ready
                    try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
                    if let windowScene = UIApplication.shared.connectedScenes
                        .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
                        ?? UIApplication.shared.connectedScenes.first as? UIWindowScene {
                        FloatingSearchController.shared.setup(windowScene: windowScene)
                    }

                    // Best-effort: infer `apiKeyConfigured` from the
                    // UserDefaults-stored key so the onboarding sheet
                    // still fires for users who set up their key
                    // before the flag existed.
                    if !apiKeyConfigured {
                        if let storedKey = UserDefaults.standard.string(forKey: "gemini_api_key"),
                           !storedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            apiKeyConfigured = true
                        }
                    }
                }
                // Handle aiagent:// deep links from widgets, Spotlight, Shortcuts
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                // Listen for LaunchAgentSearchIntent notifications
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("com.aiagent.expandSearch"))) { notification in
                    let query = notification.userInfo?["query"] as? String
                    openFloatingSearch(query: query)
                }
                // Siri tip for discoverability
                .overlay(alignment: .bottom) {
                    if !appState.hasShownSiriTip {
                        siriTipBanner
                            .padding(.bottom, 100)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                // Folder-access onboarding: one-shot sheet shown on the
                // first foreground after the user configures an API
                // key.  Never re-appears once `foldersOnboarded` flips,
                // regardless of how the wizard was dismissed (finish
                // or skip both set the flag via `onFinish`).
                .sheet(isPresented: shouldShowOnboardingBinding) {
                    if #available(iOS 17.0, *) {
                        FolderAccessOnboardingView {
                            foldersOnboarded = true
                        }
                        .interactiveDismissDisabled(false)
                    }
                }
        }
    }

    /// `Binding<Bool>` for the onboarding sheet — the sheet is
    /// presented iff an API key is configured AND we haven't yet
    /// finished folder onboarding.  Setter flips `foldersOnboarded`
    /// on dismiss so SwiftUI's "swipe down to dismiss" gesture
    /// doesn't re-trigger the sheet.
    private var shouldShowOnboardingBinding: Binding<Bool> {
        Binding(
            get: { apiKeyConfigured && !foldersOnboarded },
            set: { newValue in
                if !newValue { foldersOnboarded = true }
            }
        )
    }

    /// Siri tip banner prompting users to try "Hey Siri, search with AI Agent".
    private var siriTipBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text("Try saying:")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("\"Hey Siri, search with AI Agent\"")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            Spacer()

            Button {
                withAnimation { appState.hasShownSiriTip = true }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 20)
    }

    /// Route `aiagent://search?q=...` deep links to the floating search bar.
    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "aiagent" else { return }

        switch url.host {
        case "search":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value
            openFloatingSearch(query: query)
        case "grant-folder-access":
            // Siri snippet requested folder access — open search with a prompt
            openFloatingSearch(query: "Grant folder access")
        case "open":
            // Siri snippet wants to open a specific file
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value
            openFloatingSearch(query: path.map { "Open \($0)" })
        default:
            openFloatingSearch(query: nil)
        }
    }

    /// Expand the floating search bar, optionally pre-filling a query.
    private func openFloatingSearch(query: String?) {
        let searchState = FloatingSearchState.shared
        FloatingSearchController.shared.retrySetupIfNeeded()

        if let query, !query.isEmpty {
            searchState.clearResult()
            searchState.query = query
        }

        FloatingSearchController.shared.expandSearch()
    }
}

#endif
