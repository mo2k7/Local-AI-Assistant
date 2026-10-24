//
//  GeneralSettingsPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › General: the panel (shortcut, edge snapping, login item, Dock,
//  opacity, animations), reading preferences, the backend connection, iOS pairing, this
//  device and About. Every control here existed in the old settings sheet or the old
//  Settings scene; only the layout is new.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif
#if canImport(ServiceManagement)
import ServiceManagement
#endif

struct GeneralSettingsPane: View {
    @ObservedObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState = .shared
    @ObservedObject var themeState: UIThemeState = .shared
    let actions: SettingsActions

    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage("reconnectOnFailure") private var reconnectOnFailure = true
    @AppStorage("panelOpacity") private var panelOpacity = 0.95
    @AppStorage("animationsEnabled") private var animationsEnabled = true
    @AppStorage("enableSnapping") private var enableSnapping = true
    @AppStorage("showInDock") private var showInDock = true
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @State private var launchSyncTarget: Bool?
    @State private var showAuthToken = false
    #if os(iOS)
    @State private var remoteMacEndpoint = UserDefaults.standard.string(forKey: "remote_mac_endpoint") ?? ""
    @State private var remoteMacAuthToken = UserDefaults.standard.string(forKey: "remote_mac_auth_token") ?? ""
    @State private var isConnectingRemote = false
    @State private var showTailscaleSetupGuide = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            panelSection
            readingSection
            connectionSection
            #if os(macOS)
            pairingSection
            #else
            remoteMacSection
            #endif
            deviceSection
            SettingsGroup(title: "About") {
                VersionRow()
                    .font(SettingsFonts.label)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 12)
                    .frame(minHeight: Theme.Size.formRow)
            }
        }
        .onAppear {
            #if os(macOS)
            FloatingPanelController.shared.applyAppearancePreferences(
                opacity: panelOpacity, animationsEnabled: animationsEnabled)
            PanelPositionManager.shared.isSnappingEnabled = enableSnapping
            syncLaunchAtLoginState()
            #endif
        }
        .onChange(of: autoConnect) { _, newValue in appState.handleAutoConnectPreferenceChanged(newValue) }
        .onChange(of: reconnectOnFailure) { _, newValue in appState.handleReconnectOnFailurePreferenceChanged(newValue) }
        #if os(macOS)
        .onChange(of: animationsEnabled) { _, newValue in
            FloatingPanelController.shared.applyAppearancePreferences(opacity: panelOpacity, animationsEnabled: newValue)
        }
        .onChange(of: panelOpacity) { _, newValue in
            FloatingPanelController.shared.applyAppearancePreferences(opacity: newValue, animationsEnabled: animationsEnabled)
        }
        .onChange(of: enableSnapping) { _, newValue in PanelPositionManager.shared.isSnappingEnabled = newValue }
        .onChange(of: showInDock) { _, newValue in AppDelegate.applyDockVisibility(newValue) }
        .onChange(of: launchAtLogin) { _, newValue in applyLaunchAtLogin(newValue) }
        #endif
    }

    // MARK: Panel

    private var panelSection: some View {
        SettingsGroup(title: "Panel") {
            #if os(macOS)
            SettingsFormRow(label: "Open AI Agent", sub: "Shows the floating panel from anywhere") {
                SettingsKeyChip(text: "⌘K")
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Snap to screen edges") {
                Toggle("Snap to screen edges", isOn: $enableSnapping).toggleStyle(SettingsSwitchStyle())
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Open at login", sub: LaunchAtLoginController.runtimeSupport().isAvailable ? nil : Self.openAtLoginUnavailable) {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .toggleStyle(SettingsSwitchStyle())
                    .disabled(!LaunchAtLoginController.runtimeSupport().isAvailable)
                    .opacity(LaunchAtLoginController.runtimeSupport().isAvailable ? 1 : 0.4)
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Show in Dock") {
                Toggle("Show in Dock", isOn: $showInDock).toggleStyle(SettingsSwitchStyle())
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Opacity", sub: "\(Int(panelOpacity * 100))%") {
                Slider(value: $panelOpacity, in: 0.5...1.0)
                    .frame(width: 160)
                    .accessibilityLabel("Panel opacity")
            }
            SettingsRowDivider()
            #endif
            SettingsFormRow(label: "Enable animations") {
                Toggle("Enable animations", isOn: $animationsEnabled).toggleStyle(SettingsSwitchStyle())
            }
        }
    }

    // MARK: Reading

    private var readingSection: some View {
        SettingsGroup(title: "Reading and Responses") {
            SettingsFormRow(label: "Format style", sub: themeState.responsePresentationStyle.description) {
                SettingsMenuPicker(
                    title: "Format style",
                    selection: $themeState.responsePresentationStyle,
                    options: ResponsePresentationStyle.allCases,
                    tag: { $0 },
                    label: { $0.displayName }
                )
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Readable Pro high contrast", sub: contrastDescription) {
                Toggle("Readable Pro high contrast", isOn: $themeState.readableProHighContrastEnabled)
                    .toggleStyle(SettingsSwitchStyle())
                    .disabled(themeState.responsePresentationStyle != .readablePro)
                    .opacity(themeState.responsePresentationStyle == .readablePro ? 1 : 0.4)
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Streaming animation", sub: themeState.streamingAnimationStyle.description) {
                SettingsMenuPicker(
                    title: "Streaming animation",
                    selection: $themeState.streamingAnimationStyle,
                    options: StreamingAnimationStyle.allCases,
                    tag: { $0 },
                    label: { $0.displayName }
                )
            }
        }
    }

    private var contrastDescription: String {
        guard themeState.responsePresentationStyle == .readablePro else {
            return "Switch to Readable Pro to apply this contrast setting."
        }
        return themeState.readableProHighContrastEnabled
            ? "Higher contrast is active for maximum readability."
            : "Standard Readable Pro contrast is active."
    }

    // MARK: Connection

    private var connectionSection: some View {
        SettingsGroup(title: "Connection") {
            SettingsFormRow(label: "Status") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(connectionState.isConnected ? Theme.success : Theme.danger)
                        .frame(width: 8, height: 8)
                    Text(connectionState.isConnected ? "Connected" : "Disconnected")
                        .font(SettingsFonts.small)
                        .foregroundStyle(Theme.fg2)
                }
                .accessibilityElement(children: .combine)
            }
            SettingsRowDivider()
            SettingsFormRow(icon: modeIcon, iconColor: connectionModeColor,
                            label: appState.connectionMode.displayName, sub: connectionModeDescription)
            SettingsRowDivider()
            SettingsFormRow(label: "Auto-connect on launch") {
                Toggle("Auto-connect on launch", isOn: $autoConnect).toggleStyle(SettingsSwitchStyle())
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Reconnect on failure") {
                Toggle("Reconnect on failure", isOn: $reconnectOnFailure).toggleStyle(SettingsSwitchStyle())
            }
            SettingsRowDivider()
            SettingsFormRow(label: "Reconnect to the backend") {
                Button("Reconnect Now") { Task { await appState.reconnect() } }
                    .buttonStyle(SettingsRowButtonStyle())
            }
        }
    }

    private var modeIcon: IconKey {
        switch appState.connectionMode {
        case .localBackend: return .ok
        case .remoteMac: return .link
        case .standalone: return .app
        case .reconnecting: return .refresh
        case .disconnected: return .alert
        }
    }

    private var connectionModeColor: Color {
        switch appState.connectionMode {
        case .localBackend: return Theme.success
        case .remoteMac: return Theme.accent
        case .standalone: return Theme.warning
        case .reconnecting: return Theme.accent
        case .disconnected: return Theme.danger
        }
    }

    private var connectionModeDescription: String {
        switch appState.connectionMode {
        case .localBackend:
            return "Connected to local Python backend with full tool access."
        case .remoteMac(let ip):
            return "Connected to Mac at \(ip) via Tailscale. Full macOS tools available."
        case .standalone:
            return "Running with native iOS tools. Connect to Mac for full capabilities."
        case .reconnecting(let n):
            return "Attempting to reconnect to Mac (\(n)/3)…"
        case .disconnected:
            return "Not connected to any backend."
        }
    }

    // MARK: Pairing (macOS shows what to copy to the iPhone)

    #if os(macOS)
    private var pairingSection: some View {
        let launcher = appState.backendLauncher
        let token = launcher.pairingAuthToken ?? launcher.authToken ?? "—"
        return SettingsGroup(
            title: "iOS Pairing (Tailscale)",
            note: launcher.tailscaleEndpointURL == nil
                ? "Install Tailscale on this Mac and sign in. The backend is bound to 0.0.0.0 and will accept Tailscale connections automatically."
                : "Use the endpoint URL and token in the iPhone app. The MagicDNS hostname is preferred because it stays stable when the Tailscale IP changes."
        ) {
            if let endpoint = launcher.tailscaleEndpointURL {
                copyRow("Endpoint URL", value: endpoint, help: "Copy endpoint URL")
                if let dns = launcher.tailscaleDNSName {
                    SettingsRowDivider()
                    copyRow("MagicDNS Hostname", value: dns, help: "Copy MagicDNS hostname")
                }
                if let ip = launcher.tailscaleIP {
                    SettingsRowDivider()
                    copyRow("Tailscale IPv4", value: ip, help: "Copy Tailscale IPv4")
                }
                SettingsRowDivider()
                SettingsFormRow(label: "Auth Token",
                                mono: showAuthToken ? token : String(repeating: "•", count: min(token.count, 24))) {
                    Button(showAuthToken ? "Hide" : "Show") { showAuthToken.toggle() }
                        .buttonStyle(SettingsRowButtonStyle())
                    Button("Copy") { Self.copy(token) }
                        .buttonStyle(SettingsRowButtonStyle())
                        .help("Copy auth token")
                }
            } else {
                SettingsFormRow(icon: .x, iconColor: Theme.fg2, label: "Tailscale Not Detected")
            }
        }
    }

    private func copyRow(_ label: String, value: String, help: String) -> some View {
        SettingsFormRow(label: label, mono: value) {
            Button("Copy") { Self.copy(value) }
                .buttonStyle(SettingsRowButtonStyle())
                .help(help)
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Login item

    /// The row is "Open at login" (Settings.copy.md:133), so its unavailable note names it the
    /// same way (the controller's own message says "Launch at login").
    static let openAtLoginUnavailable = "Unavailable in this development build. The packaged app can open at login."

    private func syncLaunchAtLoginState() {
        let resolved = LaunchAtLoginController.currentState(defaultValue: launchAtLogin)
        guard resolved != launchAtLogin else { return }
        launchSyncTarget = resolved
        launchAtLogin = resolved
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        if launchSyncTarget == enabled {
            launchSyncTarget = nil
            return
        }
        do {
            try LaunchAtLoginController.setEnabled(enabled)
            appState.lastError = nil
        } catch {
            appState.lastError = "Open at login could not be updated: \(error.localizedDescription)"
            syncLaunchAtLoginState()
        }
    }
    #endif

    // MARK: Device

    private var deviceSection: some View {
        SettingsGroup(title: "This Device") {
            SettingsFormRow(
                label: "\(appState.deviceBridgeManifest.deviceName) · \(appState.deviceBridgeManifest.platform)",
                sub: appState.deviceBridgeManifest.capabilities.map(\.displayName).joined(separator: " · ")
            )
        }
    }

    // MARK: iOS: connect to a Mac

    #if os(iOS)
    // Migrated to `Theme` / `SettingsFonts` / `Icon` (T13-QA Q-QA-colour 4): same fields,
    // checks and actions as the old iOS remote-Mac block; only the styling changed.
    private var remoteMacSection: some View {
        SettingsGroup(title: "Connect to Mac (Tailscale)") {
            VStack(alignment: .leading, spacing: 12) {
                DisclosureGroup(isExpanded: $showTailscaleSetupGuide) {
                    VStack(alignment: .leading, spacing: 12) {
                        setupStep(number: 1, icon: .arrowDown, title: "Install Tailscale on both devices",
                                  detail: "Download Tailscale from the App Store on this iPhone and from tailscale.com on your Mac. Sign in with the same account on both.")
                        setupStep(number: 2, icon: .globe, title: "Copy your Mac's Full domain",
                                  detail: "Open Tailscale on your Mac and copy the Full domain. It ends in .ts.net. Do not use the 100.x IPv4 here.")
                        setupStep(number: 3, icon: .bolt, title: "Tap Connect",
                                  detail: "Once connected, your iPhone uses your Mac's full AI backend — screen capture, file system, terminal, and all tools.")
                    }
                } label: {
                    Text("How to set up")
                        .font(SettingsFonts.label)
                        .foregroundStyle(Theme.accent)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Mac Full Domain")
                        .font(SettingsFonts.groupTitle)
                        .foregroundStyle(Theme.fg2)
                    TextField("muhammads-macbook-pro.tailxxxx.ts.net", text: $remoteMacEndpoint)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    if remoteMacEndpoint.isEmpty {
                        remoteNote("Paste the Full domain from Tailscale on your Mac. It must end in .ts.net")
                    } else if isDeprecatedRemoteMacAddress(remoteMacEndpoint) {
                        remoteNote("Use the Full domain from Tailscale on your Mac. 100.x IPs are not accepted here.",
                                   icon: .warn, color: Theme.warning)
                    } else if let endpointPreview = normalizedTailscaleEndpoint(remoteMacEndpoint) {
                        remoteNote("Will connect to \(endpointPreview)", icon: .check, color: Theme.success)
                    } else {
                        remoteNote("Enter your Mac's Full domain from Tailscale. Example: name.tailxxxx.ts.net",
                                   icon: .warn, color: Theme.warning)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Mac Pairing Token")
                        .font(SettingsFonts.groupTitle)
                        .foregroundStyle(Theme.fg2)
                    TextField("Paste token from the Mac app", text: $remoteMacAuthToken)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    if remoteMacAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        remoteNote("Copy this from the Mac app's Tailscale pairing section")
                    } else {
                        remoteNote("Token ready", icon: .check, color: Theme.success)
                    }
                }

                HStack(spacing: 12) {
                    Button(action: {
                        isConnectingRemote = true
                        UserDefaults.standard.set(remoteMacEndpoint.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "remote_mac_endpoint")
                        UserDefaults.standard.set(remoteMacAuthToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "remote_mac_auth_token")
                        Task {
                            await appState.connectToRemoteMac()
                            isConnectingRemote = false
                        }
                    }) {
                        if isConnectingRemote {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Connecting…")
                            }
                        } else {
                            HStack(spacing: 5) {
                                Icon(.bolt, size: 12, weight: .semibold)
                                Text("Connect")
                            }
                        }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                    .disabled(
                        remoteMacEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isDeprecatedRemoteMacAddress(remoteMacEndpoint)
                        || normalizedTailscaleEndpoint(remoteMacEndpoint) == nil
                        || remoteMacAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isConnectingRemote
                    )
                    if appState.connectionMode.isRemote {
                        remoteNote("Connected", icon: .ok, color: Theme.success)
                    }
                }

                if let error = appState.lastError, appState.connectionMode == .standalone {
                    remoteNote(error, icon: .warn, color: Theme.danger)
                }

                if !remoteMacEndpoint.isEmpty {
                    Button(role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: "remote_mac_endpoint")
                        UserDefaults.standard.removeObject(forKey: "remote_mac_auth_token")
                        remoteMacEndpoint = ""
                        remoteMacAuthToken = ""
                        Task { await appState.disconnectRemoteAndGoStandalone() }
                    } label: {
                        HStack(spacing: 5) {
                            Icon(.ban, size: 12, weight: .semibold)
                            Text("Disconnect & Use Standalone")
                        }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                }
            }
            .padding(12)
        }
    }

    /// A status / hint line under a field: 500 11.5, optional leading icon.
    private func remoteNote(_ text: String, icon: IconKey? = nil, color: Color = Theme.fg2) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let icon { Icon(icon, size: 11, weight: .semibold) }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(SettingsFonts.sub)
        .foregroundStyle(color)
    }

    private func setupStep(number: Int, icon: IconKey, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(SettingsFonts.sectionTitle)
                .foregroundStyle(Theme.accent)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.accent.tint(15)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Icon(icon, size: 13, weight: .semibold)
                    Text(title)
                }
                .font(SettingsFonts.sectionTitle)
                .foregroundStyle(Theme.fg1)
                Text(detail)
                    .font(SettingsFonts.sub)
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func isValidEndpointURL(_ url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://")) && URL(string: trimmed) != nil
    }

    /// The normalized remote endpoint preview if the input looks usable.
    private func normalizedTailscaleEndpoint(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isValidEndpointURL(trimmed) {
            return isDeprecatedRemoteMacAddress(trimmed) ? nil : trimmed
        }
        let normalizedHost = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
        if isValidTailscaleHostname(normalizedHost) {
            return "wss://\(normalizedHost):8765"
        }
        return nil
    }

    private func isDeprecatedRemoteMacAddress(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let host: String
        if trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
            guard let url = URL(string: trimmed), let parsedHost = url.host else { return false }
            host = parsedHost
        } else {
            host = trimmed
        }
        return TailscaleEndpoint.isTailscaleIP(host.hasSuffix(".") ? String(host.dropLast()) : host)
    }

    private func isValidTailscaleHostname(_ input: String) -> Bool {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.hasSuffix(".ts.net") else { return false }
        let labels = normalized.split(separator: ".")
        guard labels.count >= 3 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return labels.allSatisfy { label in
            guard !label.isEmpty else { return false }
            return label.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }
    #endif
}
