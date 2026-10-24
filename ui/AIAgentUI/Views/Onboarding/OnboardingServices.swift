//
//  OnboardingServices.swift
//  AIAgentUI
//
//  Redesign (T12): the live services behind the setup window. Each one calls code the app
//  already has; nothing here is a second path.
//
//  - Gemini key: `APIKeyStore.validationMessage` → `APIKeyVerifier.verify` → `APIKeyStore.save`
//    → `AppState.retryStartup()`, the order Settings › Model uses (CONFLICTS C13). One Keychain
//    item (`com.aiagent.credentials` / `gemini-api-key`); the key is never logged, written to
//    UserDefaults or kept anywhere else.
//  - Mac permissions: read with `AXIsProcessTrusted()`, the ScreenCaptureKit probe (`PermissionsManager.probeScreenRecordingPermissionStatus`) and the
//    notification settings (none of them prompt). Requests go through `PermissionsManager` (which
//    registers the app in System Settings' list) and `GuardNotifier.liveRequestAuthorization`,
//    and only when the owner presses the row's button. Signing and entitlements are untouched.
//

#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UserNotifications

// MARK: - Gemini key

@MainActor
final class LiveOnboardingKeyService: OnboardingKeyServicing {
    private let store: APIKeyStore
    private let verifier: APIKeyVerifier
    private let restart: @MainActor () async -> Void

    init(store: APIKeyStore = .shared,
         verifier: APIKeyVerifier = APIKeyVerifier(),
         restart: @escaping @MainActor () async -> Void) {
        self.store = store
        self.verifier = verifier
        self.restart = restart
    }

    func storedKey() async -> String? {
        await store.resolve()
    }

    func check(_ key: String) async -> OnboardingKeyCheck {
        // 1. Integrity (format-agnostic): catches truncated or garbled pastes.
        if let problem = APIKeyStore.validationMessage(for: key) {
            return .invalid(problem)
        }
        // 2. Validity: ask Google. Setup needs a key that works, so an unreachable Google keeps
        //    the later steps locked (Settings saves anyway; the backend re-checks at start).
        switch await verifier.verify(key) {
        case .valid: break
        case .rejected: return .rejected
        case .unverifiable(let message): return .unreachable(message)
        }
        // 3. The Keychain is the only place macOS stores this key.
        guard await store.save(key) else { return .saveFailed }
        return .saved
    }

    func reconnect() async {
        await restart()
    }
}

// MARK: - Mac permissions

@MainActor
final class LiveOnboardingPermissionService: OnboardingPermissionServicing {
    func isGranted(_ permission: MacPermission) async -> Bool {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted()
        case .screenRecording:
            return await PermissionsManager.probeScreenRecordingPermissionStatus() == .authorized
        case .notifications:
            return await ReceiptNotifier.liveIsAuthorized()
        }
    }

    func request(_ permission: MacPermission) {
        switch permission {
        case .accessibility:
            // Same calls as PermissionsView's Grant / Fix in Settings: the request adds the app
            // to the list (and shows macOS's prompt), then the pane opens.
            PermissionsManager.shared.requestPermission(.accessibility)
            PermissionsManager.shared.openSystemSettings(for: .accessibility)
        case .screenRecording:
            // CGRequestScreenCaptureAccess (inside requestPermission) is the only API that
            // registers the app under Screen & System Audio Recording.
            PermissionsManager.shared.requestPermission(.screenRecording)
            PermissionsManager.shared.openSystemSettings(for: .screenRecording)
        case .notifications:
            Task { await Self.requestNotifications() }
        }
    }

    /// macOS asks once; after a denial only System Settings can change it.
    private static func requestNotifications() async {
        // `UNUserNotificationCenter.current()` traps outside an app bundle (SwiftPM runs).
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            GuardNotifier.liveRequestAuthorization()
        case .denied:
            let id = Bundle.main.bundleIdentifier ?? ""
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }
}

// MARK: - Panel shortcut signal

extension Notification.Name {
    /// Posted when the global panel hotkey fires (`PanelHotkeyRouter.handle`, from
    /// `AppDelegate.togglePanelDebounced`; T13 for T12 Q2). The Carbon hotkey consumes ⌘K before the app sees the key event, so setup can't hear it
    /// on its own once the hotkey is registered.
    static let panelHotkeyPressed = Notification.Name("com.aiagent.panelHotkeyPressed")
}

// MARK: - Live model

extension OnboardingModel {
    /// The production model: the app's key path, `PermissionsManager`, and Settings' live
    /// `PermissionStore` backend. No fixture is reachable from here.
    static func live(appState: AppState = .shared,
                     folders: PermissionStore? = nil) -> OnboardingModel {
        OnboardingModel(
            keyService: LiveOnboardingKeyService(restart: { await appState.retryStartup() }),
            permissionService: LiveOnboardingPermissionService(),
            folders: folders ?? PermissionStore(backend: LivePermissionBackend(shell: appState.shellAllowListService)),
            capabilities: .live,
            shortcut: .panel,
            readPasteboard: { NSPasteboard.general.string(forType: .string) }
        )
    }
}
#endif
