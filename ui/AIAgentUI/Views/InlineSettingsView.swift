//
//  InlineSettingsView.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Settings 1a (T11) shown within the main floating panel
//

import SwiftUI

/// The Settings sheet shown inside the floating panel (an overlay, because `.sheet()` on the
/// NSPanel is invisible). Redesign (T11): it hosts Settings 1a "By setting type"
/// (`SettingsRootView`) with a Done button (Esc). The same root goes into a `Settings {}`
/// scene (T13).
struct InlineSettingsView: View {

    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool
    /// Open on a pane, a rule (scroll + pulse) or a tool. Consumed when handled.
    @Binding var deepLink: SettingsDeepLink?
    var initialPane: SettingsPane

    @AppStorage("panelOpacity") private var panelOpacity = 0.95
    @AppStorage("animationsEnabled") private var animationsEnabled = true

    init(
        appState: AppState,
        isPresented: Binding<Bool>,
        deepLink: Binding<SettingsDeepLink?> = .constant(nil),
        initialPane: SettingsPane = .general
    ) {
        self.appState = appState
        self._isPresented = isPresented
        self._deepLink = deepLink
        self.initialPane = initialPane
    }

    var body: some View {
        SettingsRootView(
            appState: appState,
            deepLink: $deepLink,
            initialPane: initialPane,
            onDone: { isPresented = false }
        )
        .frame(minWidth: 320, minHeight: 350)
        .onAppear {
            #if os(macOS)
            FloatingPanelController.shared.applyAppearancePreferences(
                opacity: panelOpacity,
                animationsEnabled: animationsEnabled
            )
            #endif
        }
    }
}

#if DEBUG
struct InlineSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        InlineSettingsView(
            appState: AppState.shared,
            isPresented: .constant(true)
        )
        .frame(width: 400, height: 600)
    }
}
#endif

// MARK: - Version row + hidden 7-tap debug-menu entry (spec §9.10)

/// Version row shown in the About section.  Tapping the row 7 times
/// within a short window unlocks the hidden Debug menu.  The debug
/// entry itself is Release-stripped via `#if DEBUG`; in Release
/// builds the unlock reveals only a "Debug tools unavailable" sheet.
struct VersionRow: View {
    @State private var tapCount: Int = 0
    @State private var lastTapAt: Date = .distantPast
    @State private var showDebugMenu: Bool = false

    /// Tap streak window — taps more than this far apart reset the
    /// counter.  2 s is comfortable without accidental triggering
    /// from repeated scrolling.
    private let tapResetInterval: TimeInterval = 2.0
    private let tapsRequired: Int = 7

    var body: some View {
        HStack {
            Text("Version")
            Spacer()
            Text(Self.versionString)
                .font(.caption.monospaced())
                .foregroundStyle(Color.textSecondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { registerTap() }
        .accessibilityIdentifier("debug.versionRow")
        .sheet(isPresented: $showDebugMenu) {
            DebugMenuPlaceholder()
        }
    }

    private func registerTap() {
        let now = Date()
        if now.timeIntervalSince(lastTapAt) > tapResetInterval {
            tapCount = 1
        } else {
            tapCount += 1
        }
        lastTapAt = now

        if tapCount >= tapsRequired {
            tapCount = 0
            showDebugMenu = true
        }
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }
}

/// Placeholder debug menu shown after the 7-tap unlock.
///
/// Release builds: stripped to an "unavailable" message so no debug
/// symbols ship in production (spec §9.9).
///
/// DEBUG builds: lists an entry for `SiriSimulatorView`.  Agent L
/// ships the concrete simulator view in `AIAgentUI/Debug/`; this
/// file only creates the menu entry.  The cross-target call is
/// written with `#if canImport(...)` guards so the menu compiles
/// even before Agent L's files land.
struct DebugMenuPlaceholder: View {
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(iOS)
        NavigationStack {
            #if DEBUG
            debugList
                .navigationTitle("Debug Menu")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
            #else
            unavailableView
                .navigationTitle("Debug Menu")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
            #endif
        }
        #else
        // macOS host: present a simple sheet body; the 7-tap entry
        // isn't wired into the macOS Settings window today.
        VStack(alignment: .leading, spacing: 12) {
            Text("Debug Menu")
                .font(.headline)
            Text("Debug tools ship only in iOS DEBUG builds.")
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(minWidth: 300, minHeight: 150)
        #endif
    }

    #if DEBUG && os(iOS)
    @ViewBuilder
    private var debugList: some View {
        List {
            Section {
                // Siri Simulator entry — Agent L ships the concrete
                // `SiriSimulatorView` in `ui/AIAgentUI/Debug/`.  Until
                // it lands we surface a placeholder link so the
                // unlock remains visible during development.
                NavigationLink("Siri Simulator") {
                    Text("SiriSimulatorView — Wave 3 Agent L\n(ui/AIAgentUI/Debug/)")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding()
                }
                .accessibilityIdentifier("debug.menu.siriSimulator")
            } header: {
                Text("Siri")
            }
        }
        .listStyle(.insetGrouped)
    }
    #endif

    #if !DEBUG && os(iOS)
    private var unavailableView: some View {
        VStack(spacing: ThemeConstants.spacingM) {
            Image(systemName: "lock.fill")
                .font(.largeTitle)
                .foregroundStyle(Color.textSecondary)
            Text("Debug tools unavailable in Release builds.")
                .font(.subheadline)
                .foregroundStyle(Color.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif
}
