//
//  InlineSettingsView.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Inline settings panel shown within the main floating panel
//

import SwiftUI

/// Inline settings view displayed as a sheet within the main panel
/// This avoids focus issues with separate settings windows in agent apps
struct InlineSettingsView: View {

    @ObservedObject var appState: AppState
    @ObservedObject var connectionState: ConnectionState = .shared
    @ObservedObject var themeState: UIThemeState = .shared
    @Binding var isPresented: Bool

    @AppStorage("autoConnect") private var autoConnect = true
    @AppStorage("reconnectOnFailure") private var reconnectOnFailure = true
    @AppStorage("panelOpacity") private var panelOpacity = 0.95
    @AppStorage("animationsEnabled") private var animationsEnabled = true
    @State private var sessionTitleDraft = ""
    @State private var remoteMacEndpoint = UserDefaults.standard.string(forKey: "remote_mac_endpoint") ?? ""
    @State private var remoteMacAuthToken = UserDefaults.standard.string(forKey: "remote_mac_auth_token") ?? ""
    @State private var showAuthToken = false
    @State private var isConnectingRemote = false
    @State private var showTailscaleSetupGuide = false
    /// Loaded asynchronously in `.task` — the key lives in the Keychain, and
    /// reading it can block on an ACL prompt, so it must never be fetched
    /// synchronously from a `@State` initialiser on the render path.
    @State private var geminiAPIKey = ""
    @State private var showAPIKey = false
    @State private var selectedCategory: SettingsCategory = .agent

    private enum SettingsCategory: String, CaseIterable, Identifiable {
        case agent = "Agent", appearance = "Appearance", connection = "Connection", privacy = "Privacy"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .agent: return "sparkles"
            case .appearance: return "paintpalette"
            case .connection: return "network"
            case .privacy: return "hand.raised"
            }
        }
        var subtitle: String {
            switch self {
            case .agent: return "API key, models, and conversations"
            case .appearance: return "Reading and display preferences"
            case .connection: return "Backend status and device pairing"
            case .privacy: return "Browsing and access permissions"
            }
        }
    }
    @State private var apiKeySaveStatus: APIKeySaveStatus = .idle
    // Privacy destinations are presented via `.sheet` on iOS because this
    // view is shown through an overlay ZStack with NO NavigationStack
    // above it — so a bare `NavigationLink` would render but do nothing.
    @State private var showGrantedFoldersSheet = false
    @State private var showGrantAutoTuneSheet = false

    private enum APIKeySaveStatus: Equatable {
        case idle, saving, saved, error(String)
    }

    private var selectedModelBinding: Binding<String> {
        Binding(
            get: { appState.selectedModelId },
            set: { appState.setSelectedModel($0) }
        )
    }

    private var selectedMemoryModeBinding: Binding<SessionMemoryMode> {
        Binding(
            get: { appState.memoryMode },
            set: { appState.setMemoryMode($0) }
        )
    }

    private var responseVerbosityBinding: Binding<ResponseVerbosity> {
        Binding(
            get: { appState.responseVerbosity },
            set: { appState.setResponseVerbosity($0) }
        )
    }

    private var executionModeBinding: Binding<ExecutionMode> {
        Binding(
            get: { appState.executionMode },
            set: { appState.setExecutionMode($0) }
        )
    }

    private var deepThinkBinding: Binding<Bool> {
        Binding(
            get: { appState.deepThinkEnabled },
            set: { appState.setDeepThinkEnabled($0) }
        )
    }

    // Styles moved to UIThemeState in $themeState

    private var browseRestrictionProfileBinding: Binding<BrowseRestrictionProfile> {
        Binding(
            get: { appState.browseRestrictionProfile },
            set: { appState.setBrowseRestrictionProfile($0) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Settings")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                    Text(selectedCategory.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { isPresented = false }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings.done")
            }
            .padding(20)

            HStack(spacing: 4) {
                ForEach(SettingsCategory.allCases) { category in
                    Button {
                        selectedCategory = category
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: category.icon)
                                .font(.system(size: 16, weight: .medium))
                            Text(category.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(selectedCategory == category ? Color.accentColor : Color.secondary)
                        .background(selectedCategory == category ? Color.accentColor.opacity(0.10) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedCategory == category ? .isSelected : [])
                    .accessibilityIdentifier("settings.category." + category.rawValue.lowercased())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            Divider()

            // Settings content
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Connection Section
                    settingsSection(title: "Connection", category: .connection) {
                        connectionStatus
                        Toggle("Auto-connect on launch", isOn: $autoConnect)
                        Toggle("Reconnect on failure", isOn: $reconnectOnFailure)
                        
                        Button("Reconnect Now") {
                            Task {
                                await appState.reconnect()
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    // Connection Mode indicator (both platforms)
                    settingsSection(title: "Connection Mode", category: .connection) {
                        HStack(spacing: 8) {
                            Image(systemName: appState.connectionMode.systemImage)
                                .font(.title3)
                                .foregroundColor(connectionModeColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appState.connectionMode.displayName)
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.textPrimary)
                                Text(connectionModeDescription)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                    }

                    #if os(macOS)
                    // macOS: show pairing info so user can copy to iOS
                    settingsSection(title: "iOS Pairing (Tailscale)", category: .connection) {
                        if let tailscaleEndpoint = appState.backendLauncher.tailscaleEndpointURL {
                            Label("Tailscale Active", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.success)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Endpoint URL")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                HStack {
                                    Text(tailscaleEndpoint)
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundColor(.textPrimary)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(tailscaleEndpoint, forType: .string)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Copy endpoint URL")
                                }
                            }

                            if let tailscaleDNSName = appState.backendLauncher.tailscaleDNSName {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("MagicDNS Hostname")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                    HStack {
                                        Text(tailscaleDNSName)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundColor(.textPrimary)
                                            .textSelection(.enabled)
                                        Spacer()
                                        Button {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(tailscaleDNSName, forType: .string)
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.caption)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Copy MagicDNS hostname")
                                    }
                                }
                            }

                            if let tailscaleIP = appState.backendLauncher.tailscaleIP {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Tailscale IPv4")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                    HStack {
                                        Text(tailscaleIP)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundColor(.textPrimary)
                                            .textSelection(.enabled)
                                        Spacer()
                                        Button {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(tailscaleIP, forType: .string)
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.caption)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Copy Tailscale IPv4")
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Auth Token")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                HStack {
                                    let token = appState.backendLauncher.pairingAuthToken ?? appState.backendLauncher.authToken ?? "—"
                                    if showAuthToken {
                                        Text(token)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundColor(.textPrimary)
                                            .textSelection(.enabled)
                                            .lineLimit(1)
                                    } else {
                                        Text(String(repeating: "•", count: min(token.count, 24)))
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundColor(.textSecondary)
                                    }
                                    Spacer()
                                    Button {
                                        showAuthToken.toggle()
                                    } label: {
                                        Image(systemName: showAuthToken ? "eye.slash" : "eye")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(token, forType: .string)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Copy auth token")
                                }
                            }

                            Text("Use the endpoint URL and token in the iPhone app. The MagicDNS hostname is preferred because it stays stable when the Tailscale IP changes.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Label("Tailscale Not Detected", systemImage: "wifi.slash")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.textSecondary)
                            Text("Install Tailscale on this Mac and sign in. The backend is bound to 0.0.0.0 and will accept Tailscale connections automatically.")
                                .font(.caption)
                                .foregroundColor(.textSecondary)
                        }
                    }
                    #endif

                    #if os(iOS)
                    settingsSection(title: "Connect to Mac (Tailscale)", category: .connection) {
                        // Setup guide toggle
                        DisclosureGroup(isExpanded: $showTailscaleSetupGuide) {
                            VStack(alignment: .leading, spacing: ThemeConstants.spacingM) {
                                setupStep(
                                    number: 1,
                                    icon: "arrow.down.app",
                                    title: "Install Tailscale on both devices",
                                    detail: "Download Tailscale from the App Store on this iPhone and from tailscale.com on your Mac. Sign in with the same account on both."
                                )

                                setupStep(
                                    number: 2,
                                    icon: "network",
                                    title: "Copy your Mac's Full domain",
                                    detail: "Open Tailscale on your Mac and copy the Full domain. It ends in .ts.net. Do not use the 100.x IPv4 here."
                                )

                                setupStep(
                                    number: 3,
                                    icon: "bolt.fill",
                                    title: "Tap Connect",
                                    detail: "Once connected, your iPhone uses your Mac's full AI backend — screen capture, file system, terminal, and all tools."
                                )
                            }
                        } label: {
                            HStack(spacing: ThemeConstants.spacingS) {
                                Image(systemName: "questionmark.circle")
                                    .foregroundColor(.primaryBlue)
                                Text("How to set up")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.primaryBlue)
                            }
                        }

                        Divider()

                        // Tailscale address field
                        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
                            HStack(spacing: ThemeConstants.spacingXS) {
                                Image(systemName: "network")
                                    .font(.caption)
                                    .foregroundColor(.textSecondary)
                                Text("Mac Full Domain")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.textSecondary)
                            }
                            TextField("muhammads-macbook-pro.tailxxxx.ts.net", text: $remoteMacEndpoint)
                                .textFieldStyle(.roundedBorder)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                                .keyboardType(.URL)
                            if remoteMacEndpoint.isEmpty {
                                Text("Paste the Full domain from Tailscale on your Mac. It must end in .ts.net")
                                    .font(.caption2)
                                    .foregroundColor(.textSecondary)
                            } else if isDeprecatedRemoteMacAddress(remoteMacEndpoint) {
                                Label("Use the Full domain from Tailscale on your Mac. 100.x IPs are not accepted here.", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundColor(.warning)
                            } else if let endpointPreview = normalizedTailscaleEndpoint(remoteMacEndpoint) {
                                Label("Will connect to \(endpointPreview)", systemImage: "checkmark")
                                    .font(.caption2)
                                    .foregroundColor(.success)
                            } else {
                                Label("Enter your Mac's Full domain from Tailscale. Example: name.tailxxxx.ts.net", systemImage: "exclamationmark.triangle")
                                    .font(.caption2)
                                    .foregroundColor(.warning)
                            }
                        }

                        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
                            HStack(spacing: ThemeConstants.spacingXS) {
                                Image(systemName: "key")
                                    .font(.caption)
                                    .foregroundColor(.textSecondary)
                                Text("Mac Pairing Token")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.textSecondary)
                            }
                            TextField("Paste token from the Mac app", text: $remoteMacAuthToken)
                                .textFieldStyle(.roundedBorder)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                            if remoteMacAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Copy this from the Mac app's Tailscale pairing section")
                                    .font(.caption2)
                                    .foregroundColor(.textSecondary)
                            } else {
                                Label("Token ready", systemImage: "checkmark")
                                    .font(.caption2)
                                    .foregroundColor(.success)
                            }
                        }

                        // Connect button + status
                        HStack(spacing: ThemeConstants.spacingM) {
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
                                    HStack(spacing: ThemeConstants.spacingS) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Connecting…")
                                    }
                                } else {
                                    Label("Connect", systemImage: "bolt.fill")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.primaryBlue)
                            .disabled(
                                remoteMacEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || isDeprecatedRemoteMacAddress(remoteMacEndpoint)
                                || normalizedTailscaleEndpoint(remoteMacEndpoint) == nil
                                || remoteMacAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || isConnectingRemote
                            )

                            if appState.connectionMode.isRemote {
                                Label("Connected", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.success)
                            }
                        }

                        // Error display
                        if let error = appState.lastError, appState.connectionMode == .standalone {
                            HStack(spacing: ThemeConstants.spacingXS) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.danger)
                                Text(error)
                                    .font(.caption)
                                    .foregroundColor(.danger)
                            }
                            .padding(ThemeConstants.spacingS)
                            .background(Color.danger.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: ThemeConstants.cornerRadiusSmall))
                        }

                        // Disconnect
                        if !remoteMacEndpoint.isEmpty {
                            Divider()
                            Button(role: .destructive) {
                                UserDefaults.standard.removeObject(forKey: "remote_mac_endpoint")
                                UserDefaults.standard.removeObject(forKey: "remote_mac_auth_token")
                                remoteMacEndpoint = ""
                                remoteMacAuthToken = ""
                                Task {
                                    await appState.disconnectRemoteAndGoStandalone()
                                }
                            } label: {
                                Label("Disconnect & Use Standalone", systemImage: "wifi.slash")
                                    .font(.caption)
                            }
                        }
                    }
                    #endif

                    settingsSection(title: "Gemini API key", category: .agent) {
                        Text("Add a Gemini API key to connect your agent.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        #if os(macOS)
                        Label(
                            "Stored in your Keychain — never written to disk in plaintext.",
                            systemImage: "lock.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        #endif
                        HStack(spacing: 10) {
                            Group {
                                if showAPIKey {
                                    TextField("Enter API key", text: $geminiAPIKey)
                                } else {
                                    SecureField("Enter API key", text: $geminiAPIKey)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .disableAutocorrection(true)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .accessibilityLabel("Gemini API key")
                            .accessibilityIdentifier("settings.apiKey")
                            // Clear a stale validation error as soon as the
                            // user starts correcting the key.
                            .onChange(of: geminiAPIKey) { _, _ in
                                if case .error = apiKeySaveStatus { apiKeySaveStatus = .idle }
                            }
                            Button {
                                showAPIKey.toggle()
                            } label: {
                                Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showAPIKey ? "Hide API key" : "Show API key")
                        }
                        HStack(spacing: 12) {
                            Button {
                                Task { await saveAPIKeyAndReconnect() }
                            } label: {
                                if apiKeySaveStatus == .saving {
                                    Label("Saving…", systemImage: "arrow.triangle.2.circlepath")
                                } else {
                                    Text("Save and reconnect")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || apiKeySaveStatus == .saving)
                            if !geminiAPIKey.isEmpty {
                                Button("Remove", role: .destructive) {
                                    Task { await removeAPIKey() }
                                }
                                .buttonStyle(.borderless)
                                .disabled(apiKeySaveStatus == .saving)
                            }
                        }
                        if case .error(let message) = apiKeySaveStatus {
                            Label(message, systemImage: "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(Color.danger)
                        }
                        Text("Saving restarts the connection with this key.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    settingsSection(title: "Device Info", category: .connection) {
                        Text("Device: \(appState.deviceBridgeManifest.deviceName) · \(appState.deviceBridgeManifest.platform)")
                            .font(.caption)
                            .foregroundColor(.textSecondary)

                        Text(appState.deviceBridgeManifest.capabilities.map(\.displayName).joined(separator: " · "))
                            .font(.caption2)
                            .foregroundColor(.textSecondary)
                    }
                    
                    // Model Section
                    settingsSection(title: "AI Model", category: .agent) {
                        Picker("Model", selection: selectedModelBinding) {
                            ForEach(appState.modelSelectionOptions) { model in
                                Text(model.resolvedDisplayName)
                                    .tag(model.id)
                            }
                        }
                        .pickerStyle(.menu)
                        
                        HStack(spacing: ThemeConstants.spacingXS) {
                            Text(appState.selectedModel.resolvedDescription)
                            if appState.selectedModel.isPreview {
                                Text("•")
                                Text("Preview")
                                    .foregroundColor(.warning)
                            }
                        }
                        .font(.caption)
                        .foregroundColor(.textSecondary)

                    }

                    settingsSection(title: "Agent behavior", category: .agent) {
                        Picker("Execution Mode", selection: executionModeBinding) {
                            ForEach(ExecutionMode.allCases) { mode in
                                Text(mode.displayName)
                                    .tag(mode)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(appState.executionMode.description)
                            .font(.caption)
                            .foregroundColor(.textSecondary)

                        Toggle("Deep Think", isOn: deepThinkBinding)

                        Text(
                            appState.deepThinkEnabled
                                ? (appState.selectedModel.supportsDeepThink
                                    ? "Forces deeper multi-step reasoning with extra verification."
                                    : "Selected model does not support strict Deep Think. Use Gemini 3 or Gemini 2.5.")
                                : "Use standard reasoning depth for faster responses."
                        )
                        .font(.caption)
                        .foregroundColor(.textSecondary)

                        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
                            Text("Verbosity")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.textSecondary)

                            Picker("Verbosity", selection: responseVerbosityBinding) {
                                ForEach(ResponseVerbosity.allCases) { verbosity in
                                    Text(verbosity.displayName)
                                        .tag(verbosity)
                                }
                            }
                            .pickerStyle(.menu)

                            Text(appState.responseVerbosity.description)
                                .font(.caption)
                                .foregroundColor(.textSecondary)
                        }
                    }

                    settingsSection(title: "Memory & sessions", category: .agent) {
                        HStack {
                            Text("Active Session")
                            Spacer()
                            Text(appState.activeSessionTitle)
                                .lineLimit(1)
                                .foregroundColor(.textSecondary)
                        }

                        Picker("Memory Mode", selection: selectedMemoryModeBinding) {
                            ForEach(SessionMemoryMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(appState.memoryMode.description)
                            .font(.caption)
                            .foregroundColor(.textSecondary)

                        HStack(spacing: ThemeConstants.spacingS) {
                            Button("New Session") {
                                Task {
                                    await appState.createNewSession()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.primaryBlue)

                            Button("Refresh") {
                                Task {
                                    await appState.refreshSessions()
                                }
                            }
                            .buttonStyle(.bordered)
                        }

                        TextField("Session name", text: $sessionTitleDraft)
                            .textFieldStyle(.roundedBorder)

                        Button("Rename Active Session") {
                            let title = sessionTitleDraft
                            Task {
                                await appState.renameActiveSession(to: title)
                                sessionTitleDraft = appState.activeSessionTitle
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(sessionTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Text("Known sessions: \(appState.sessions.count)")
                            .font(.caption2)
                            .foregroundColor(.textSecondary)
                    }
                    
                    // Privacy Section — folder grants revocation (iOS only).
                    // See spec §6.6: users see every granted folder and can
                    // revoke them individually or in bulk.
                    #if os(iOS)
                    if #available(iOS 17.0, *) {
                        settingsSection(title: "Privacy", category: .privacy) {
                            // Presented via `.sheet` (not `NavigationLink`):
                            // this view has no NavigationStack ancestor on
                            // iOS — it's an overlay ZStack — so a bare
                            // NavigationLink would be a dead control.
                            Button {
                                showGrantedFoldersSheet = true
                            } label: {
                                HStack {
                                    Image(systemName: "folder.badge.gearshape")
                                        .foregroundStyle(Color.primaryBlue)
                                    Text("Granted Folders")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.textTertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings.privacy.grantedFolders")

                            // P2.6 — Grant Cache Tuning admin surface.
                            // Surfaces `GrantUsageAnalyzer` recommendations
                            // so the user (or an admin persona) can apply
                            // adjusted expiry defaults. See
                            // `GrantAutoTuneAdminView` for layout + wiring.
                            Button {
                                showGrantAutoTuneSheet = true
                            } label: {
                                HStack {
                                    Image(systemName: "slider.horizontal.3")
                                        .foregroundStyle(Color.primaryBlue)
                                    Text("Grant Cache Tuning")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.textTertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings.privacy.grantAutoTune")
                        }
                    }
                    #endif

                    #if os(macOS)
                    settingsSection(title: "Always-allowed shell commands", category: .privacy) {
                        ShellAllowListRows(service: appState.shellAllowListService)
                        Text("Each entry matches one exact command. Revoking asks again next time.")
                            .font(.caption)
                            .foregroundColor(.textSecondary)
                    }
                    #endif

                    settingsSection(title: "Web browsing", category: .privacy) {
                        VStack(alignment: .leading, spacing: ThemeConstants.spacingS) {
                            Text("Web Browsing")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.textSecondary)

                            Picker("Web Browsing", selection: browseRestrictionProfileBinding) {
                                ForEach(BrowseRestrictionProfile.allCases) { profile in
                                    Text(profile.displayName)
                                        .tag(profile)
                                }
                            }
                            .pickerStyle(.menu)

                            Text(appState.browseRestrictionProfile.description)
                                .font(.caption)
                                .foregroundColor(.textSecondary)
                        }

                    }

                    settingsSection(title: "Reading & responses", category: .appearance) {
                        Picker("Format Style", selection: $themeState.responsePresentationStyle) {
                            ForEach(ResponsePresentationStyle.allCases) { style in
                                Text(style.displayName)
                                    .tag(style)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(themeState.responsePresentationStyle.description)
                            .font(.caption)
                            .foregroundColor(.textSecondary)

                        Toggle("Readable Pro high contrast", isOn: $themeState.readableProHighContrastEnabled)
                            .disabled(themeState.responsePresentationStyle != .readablePro)

                        Text(
                            themeState.responsePresentationStyle == .readablePro
                                ? (themeState.readableProHighContrastEnabled
                                    ? "Higher contrast is active for maximum readability."
                                    : "Standard Readable Pro contrast is active.")
                                : "Switch to Readable Pro to apply this contrast setting."
                        )
                        .font(.caption)
                        .foregroundColor(.textSecondary)

                        Picker("Streaming Animation", selection: $themeState.streamingAnimationStyle) {
                            ForEach(StreamingAnimationStyle.allCases) { style in
                                Text(style.displayName)
                                    .tag(style)
                            }
                        }
                        .pickerStyle(.menu)

                        Text(themeState.streamingAnimationStyle.description)
                            .font(.caption)
                            .foregroundColor(.textSecondary)

                    }

                    // Appearance Section
                    settingsSection(title: "Appearance", category: .appearance) {
                        Toggle("Enable animations", isOn: $animationsEnabled)
                    }

                    // About Section — version row with hidden 7-tap
                    // debug-menu unlock per spec §9.10.
                    settingsSection(title: "About", category: .appearance) {
                        VersionRow()
                    }
                }
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(20)
            }
            .id(selectedCategory)
        }
        .frame(minWidth: 320, minHeight: 350)
        .background(.regularMaterial)
        .onAppear {
            sessionTitleDraft = appState.activeSessionTitle
            #if os(macOS)
            FloatingPanelController.shared.applyAppearancePreferences(
                opacity: panelOpacity,
                animationsEnabled: animationsEnabled
            )
            #endif
        }
        .task {
            await loadStoredAPIKey()
        }
        #if os(iOS)
        // Privacy destinations are presented as sheets (this view has no
        // NavigationStack ancestor). Each destination supplies its own
        // `.navigationTitle`, so wrap it in a NavigationStack and add a
        // Done button to dismiss.
        .sheet(isPresented: $showGrantedFoldersSheet) {
            if #available(iOS 17.0, *) {
                NavigationStack {
                    GrantedFoldersSettingsView()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showGrantedFoldersSheet = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showGrantAutoTuneSheet) {
            if #available(iOS 17.0, *) {
                NavigationStack {
                    GrantAutoTuneAdminView()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showGrantAutoTuneSheet = false }
                            }
                        }
                }
            }
        }
        #endif
        .onChange(of: appState.activeSessionTitle) { _, newValue in
            sessionTitleDraft = newValue
        }
        .onChange(of: autoConnect) { _, newValue in
            appState.handleAutoConnectPreferenceChanged(newValue)
        }
        .onChange(of: reconnectOnFailure) { _, newValue in
            appState.handleReconnectOnFailurePreferenceChanged(newValue)
        }
        #if os(macOS)
        .onChange(of: animationsEnabled) { _, newValue in
            FloatingPanelController.shared.applyAppearancePreferences(
                opacity: panelOpacity,
                animationsEnabled: newValue
            )
        }
        #endif
    }

    // MARK: - Components

    private var connectionStatus: some View {
        HStack {
            Text("Status:")
            Spacer()
            HStack(spacing: ThemeConstants.spacingXS) {
                Circle()
                    .fill(connectionState.isConnected ? Color.success : Color.danger)
                    .frame(width: 8, height: 8)
                Text(connectionState.isConnected ? "Connected" : "Disconnected")
                    .foregroundColor(.textSecondary)
            }
        }
    }

    @ViewBuilder
    private func settingsSection<Content: View>(
        title: String,
        category: SettingsCategory,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if selectedCategory == category {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
            }
        }
    }

    /// Loads the currently-configured key into the field.  On macOS this also
    /// migrates any plaintext key left in UserDefaults by an older build into
    /// the Keychain and scrubs the plaintext copy.
    @MainActor
    private func loadStoredAPIKey() async {
        guard geminiAPIKey.isEmpty else { return }
        #if os(macOS)
        geminiAPIKey = await APIKeyStore.shared.resolve() ?? ""
        #else
        geminiAPIKey = await IOSKeychainService.shared.resolveAPIKey() ?? ""
        #endif
    }

    @MainActor
    private func saveAPIKeyAndReconnect() async {
        let trimmed = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        #if os(macOS)
        // 1. Integrity (format-agnostic): catches truncated/garbled pastes.
        if let problem = APIKeyStore.validationMessage(for: trimmed) {
            apiKeySaveStatus = .error(problem)
            return
        }
        // 2. Validity: ask Google, here at the field — not seconds later as a
        //    backend start-up failure. Offline/outage doesn't block saving;
        //    the backend re-checks the key when it starts.
        apiKeySaveStatus = .saving
        if case .rejected(let reason) = await APIKeyVerifier().verify(trimmed) {
            apiKeySaveStatus = .error("Google rejected this key: \(reason)")
            return
        }
        #endif

        apiKeySaveStatus = .saving

        #if os(macOS)
        // The Keychain is the only place macOS stores this key.  Nothing is
        // written to UserDefaults — the backend receives it as a GOOGLE_API_KEY
        // environment variable on the child process.
        guard await APIKeyStore.shared.save(trimmed) else {
            apiKeySaveStatus = .error("Could not save the key to your Keychain. Please try again.")
            return
        }
        #else
        // Startup reads Keychain first. Updating only UserDefaults leaves the
        // previous credential active after migration.
        guard await IOSKeychainService.shared.saveAPIKey(trimmed) else {
            apiKeySaveStatus = .error("Could not save the key securely. Please try again.")
            return
        }
        // iOS keeps a UserDefaults/App Group copy so widgets and extensions,
        // which cannot read the app's Keychain items, still work.
        UserDefaults.standard.set(trimmed, forKey: "gemini_api_key")
        AppGroupStorage.shared.apiKey = trimmed
        #endif

        geminiAPIKey = trimmed
        apiKeySaveStatus = .saved
        // Keep existing remote pairing preferences when changing a credential.
        isPresented = false
        await appState.retryStartup()
    }

    @MainActor
    private func removeAPIKey() async {
        apiKeySaveStatus = .saving
        #if os(macOS)
        guard await APIKeyStore.shared.delete() else {
            apiKeySaveStatus = .error("Could not remove the key from your Keychain. Please try again.")
            return
        }
        #else
        guard await IOSKeychainService.shared.deleteAPIKey() else {
            apiKeySaveStatus = .error("Could not remove the saved key. Please try again.")
            return
        }
        UserDefaults.standard.removeObject(forKey: "gemini_api_key")
        AppGroupStorage.shared.apiKey = nil
        #endif
        geminiAPIKey = ""
        apiKeySaveStatus = .idle
    }

    // MARK: - Connection Mode Helpers

    private var connectionModeColor: Color {
        switch appState.connectionMode {
        case .localBackend: return .success
        case .remoteMac: return .primaryBlue
        case .standalone: return .warning
        case .reconnecting: return .statusConnecting
        case .disconnected: return .danger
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

    private func isValidEndpointURL(_ url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://")) && URL(string: trimmed) != nil
    }

    // MARK: - Setup Step Helper

    private func setupStep(number: Int, icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: ThemeConstants.spacingM) {
            ZStack {
                Circle()
                    .fill(Color.primaryBlue.opacity(0.15))
                    .frame(width: 28, height: 28)
                Text("\(number)")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.primaryBlue)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: ThemeConstants.spacingXS) {
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundColor(.primaryBlue)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.textPrimary)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Returns the normalized remote endpoint preview if the input looks usable.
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
}

#if DEBUG
struct InlineSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        InlineSettingsView(
            appState: AppState.shared,
            isPresented: .constant(true)
        )
        .frame(width: 350, height: 450)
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
