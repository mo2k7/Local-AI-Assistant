//
//  ModelSettingsPane.swift
//  AIAgentUI
//
//  Redesign (T11) Settings › Model: the model (from `models.list`), Deep Think, execution
//  mode, verbosity and the Gemini API key.
//
//  The API key path is unchanged from the old settings sheet (CONFLICTS C13): the Keychain
//  through `APIKeyStore` on macOS, checked for integrity and then live by `APIKeyVerifier`;
//  saving restarts the backend with the new key. The key is never logged or written to
//  UserDefaults on macOS.
//

import SwiftUI

struct ModelSettingsPane: View {
    @ObservedObject var appState: AppState
    let actions: SettingsActions

    /// Loaded in `.task`: reading the Keychain can block on an ACL prompt, so it is never
    /// fetched synchronously on the render path.
    @State private var geminiAPIKey = ""
    @State private var hasLoadedKey = false
    @State private var showAPIKey = false
    @State private var isEditingKey = false
    @State private var apiKeySaveStatus: APIKeySaveStatus = .idle

    enum APIKeySaveStatus: Equatable {
        case idle, saving, saved, error(String)
    }

    private var selectedModelBinding: Binding<String> {
        Binding(get: { appState.selectedModelId }, set: { appState.setSelectedModel($0) })
    }

    private var executionModeBinding: Binding<ExecutionMode> {
        Binding(get: { appState.executionMode }, set: { appState.setExecutionMode($0) })
    }

    private var deepThinkBinding: Binding<Bool> {
        Binding(get: { appState.deepThinkEnabled }, set: { appState.setDeepThinkEnabled($0) })
    }

    private var responseVerbosityBinding: Binding<ResponseVerbosity> {
        Binding(get: { appState.responseVerbosity }, set: { appState.setResponseVerbosity($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup(title: "Model") {
                SettingsFormRow(label: "Model", sub: modelDescription) {
                    SettingsMenuPicker(
                        title: "Model",
                        selection: selectedModelBinding,
                        options: appState.modelSelectionOptions,
                        tag: { $0.id },
                        label: { $0.resolvedDisplayName }
                    )
                }
                SettingsRowDivider()
                SettingsFormRow(label: "Turn on Deep Think for new tasks", sub: deepThinkDescription) {
                    Toggle("Turn on Deep Think for new tasks", isOn: deepThinkBinding)
                        .toggleStyle(SettingsSwitchStyle())
                }
                .id(SettingsAnchor.section("Turn on Deep Think for new tasks"))
                SettingsRowDivider()
                SettingsFormRow(label: "Execution mode", sub: appState.executionMode.description) {
                    SettingsMenuPicker(
                        title: "Execution mode",
                        selection: executionModeBinding,
                        options: ExecutionMode.allCases,
                        tag: { $0 },
                        label: { $0.displayName }
                    )
                }
                .id(SettingsAnchor.section("Execution mode"))
                SettingsRowDivider()
                SettingsFormRow(label: "Verbosity", sub: appState.responseVerbosity.description) {
                    SettingsMenuPicker(
                        title: "Verbosity",
                        selection: responseVerbosityBinding,
                        options: ResponseVerbosity.allCases,
                        tag: { $0 },
                        label: { $0.displayName }
                    )
                }
                .id(SettingsAnchor.section("Verbosity"))
                SettingsRowDivider()
                apiKeyRow
            }
            #if os(macOS)
            if appState.supportsBackendFeature("arch.flags") {   // Session 7 (M10): rollout switches
                OptimizationsGroup(client: appState.ipcClientForSkillsInbox)
            }
            #endif
        }
        .task { await loadStoredAPIKey() }
    }

    private var modelDescription: String {
        let model = appState.selectedModel
        return model.isPreview ? "\(model.resolvedDescription) · Preview" : model.resolvedDescription
    }

    private var deepThinkDescription: String {
        guard appState.deepThinkEnabled else { return "Use standard reasoning depth for faster responses." }
        return appState.selectedModel.supportsDeepThink
            ? "Forces deeper multi-step reasoning with extra verification."
            : "Selected model does not support strict Deep Think. Use Gemini 3 or Gemini 2.5."
    }

    // MARK: API key

    private var keyStoredSub: String {
        #if os(macOS)
        return "Stored in your login keychain"
        #else
        return "Stored in the Keychain"
        #endif
    }

    @ViewBuilder
    private var apiKeyRow: some View {
        let editorOpen = isEditingKey || (hasLoadedKey && geminiAPIKey.isEmpty)
        SettingsFormRow(label: "API key", sub: geminiAPIKey.isEmpty && hasLoadedKey
                        ? "Add a Gemini API key to connect your agent."
                        : keyStoredSub) {
            if !editorOpen {
                Button("Replace…") { isEditingKey = true }
                    .buttonStyle(SettingsRowButtonStyle())
                    .accessibilityIdentifier("settings.apiKey.replace")
            }
        }
        .id(SettingsAnchor.section("API key"))
        if editorOpen {
            apiKeyEditor
                .padding(EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
                .transition(.riseIn())
        }
    }

    private var apiKeyEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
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
                // Clear a stale validation error as soon as the owner starts correcting the key.
                .onChange(of: geminiAPIKey) { _, _ in
                    if case .error = apiKeySaveStatus { apiKeySaveStatus = .idle }
                }
                Button {
                    showAPIKey.toggle()
                } label: {
                    Icon(.eye, size: 13)
                        .foregroundStyle(showAPIKey ? Theme.accent : Theme.fg2)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showAPIKey ? "Hide API key" : "Show API key")
            }
            HStack(spacing: 8) {
                Button {
                    Task { await saveAPIKeyAndReconnect() }
                } label: {
                    Text(apiKeySaveStatus == .saving ? "Saving…" : "Save and Reconnect")
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || apiKeySaveStatus == .saving)
                .accessibilityIdentifier("settings.apiKey.save")
                if !geminiAPIKey.isEmpty {
                    Button("Remove") {
                        Task { await removeAPIKey() }
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                    .disabled(apiKeySaveStatus == .saving)
                    .accessibilityIdentifier("settings.apiKey.remove")
                }
                Spacer(minLength: 0)
            }
            if case .error(let message) = apiKeySaveStatus {
                Label {
                    Text(message)
                } icon: {
                    Icon(.alert, size: 11)
                }
                .font(SettingsFonts.sub)
                .foregroundStyle(Theme.ink(\.danger))
            }
            Text("Saving restarts the connection with this key.")
                .font(SettingsFonts.sub)
                .foregroundStyle(Theme.fg2)
        }
    }

    /// Loads the configured key into the field. On macOS this also migrates any plaintext key
    /// an older build left in UserDefaults into the Keychain and scrubs the plaintext copy.
    @MainActor
    private func loadStoredAPIKey() async {
        guard geminiAPIKey.isEmpty, !hasLoadedKey else { return }
        #if os(macOS)
        geminiAPIKey = await APIKeyStore.shared.resolve() ?? ""
        #else
        geminiAPIKey = await IOSKeychainService.shared.resolveAPIKey() ?? ""
        #endif
        hasLoadedKey = true
    }

    @MainActor
    private func saveAPIKeyAndReconnect() async {
        let trimmed = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        #if os(macOS)
        // 1. Integrity (format-agnostic): catches truncated or garbled pastes.
        if let problem = APIKeyStore.validationMessage(for: trimmed) {
            apiKeySaveStatus = .error(problem)
            return
        }
        // 2. Validity: ask Google here, at the field. Offline or an outage doesn't block
        //    saving; the backend re-checks the key when it starts.
        apiKeySaveStatus = .saving
        if case .rejected(let reason) = await APIKeyVerifier().verify(trimmed) {
            apiKeySaveStatus = .error("Google rejected this key: \(reason)")
            return
        }
        #endif

        apiKeySaveStatus = .saving

        #if os(macOS)
        // The Keychain is the only place macOS stores this key. Nothing is written to
        // UserDefaults: the backend receives it as GOOGLE_API_KEY on the child process.
        guard await APIKeyStore.shared.save(trimmed) else {
            apiKeySaveStatus = .error("Could not save the key to your Keychain. Please try again.")
            return
        }
        #else
        // Startup reads the Keychain first. Updating only UserDefaults leaves the previous
        // credential active after migration.
        guard await IOSKeychainService.shared.saveAPIKey(trimmed) else {
            apiKeySaveStatus = .error("Could not save the key securely. Please try again.")
            return
        }
        // iOS keeps a UserDefaults/App Group copy so widgets and extensions, which can't
        // read the app's Keychain items, still work.
        UserDefaults.standard.set(trimmed, forKey: "gemini_api_key")
        AppGroupStorage.shared.apiKey = trimmed
        #endif

        geminiAPIKey = trimmed
        apiKeySaveStatus = .saved
        isEditingKey = false
        // Keep existing remote pairing preferences when changing a credential.
        actions.dismiss?()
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
}
