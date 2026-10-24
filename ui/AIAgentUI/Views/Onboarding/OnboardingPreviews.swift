//
//  OnboardingPreviews.swift
//  AIAgentUI
//
//  Redesign (T12): every state of the setup window reachable in the prototype (plus the repo's
//  own states: Google unreachable, folders unavailable / empty), each in light, dark and
//  Reduce Motion. DEBUG only; the in-memory services here are never reachable from
//  `OnboardingModel.live()`.
//

#if os(macOS) && DEBUG
import SwiftUI

// MARK: - In-memory services (previews and render tests)

@MainActor
final class PreviewOnboardingKeyService: OnboardingKeyServicing {
    var stored: String?
    private(set) var reconnects = 0

    init(stored: String? = nil) { self.stored = stored }

    func storedKey() async -> String? { stored }

    /// Like the prototype: a shortened key fails after 0.9 s.
    func check(_ key: String) async -> OnboardingKeyCheck {
        try? await Task.sleep(for: .milliseconds(900))
        return key.count >= 30 ? .saved : .rejected
    }

    func reconnect() async { reconnects += 1 }
}

@MainActor
final class PreviewOnboardingPermissionService: OnboardingPermissionServicing {
    var granted: Set<MacPermission>

    init(granted: Set<MacPermission> = []) { self.granted = granted }

    func isGranted(_ permission: MacPermission) async -> Bool { granted.contains(permission) }

    /// Like the prototype: macOS "grants" 1.4 s after Open System Settings.
    func request(_ permission: MacPermission) {
        Task {
            try? await Task.sleep(for: .milliseconds(1400))
            granted.insert(permission)
        }
    }
}

// MARK: - States

enum OnboardingPreviewState: String, CaseIterable, Identifiable {
    case welcome
    case geminiEmpty = "gemini-empty"
    case geminiFilled = "gemini-filled"
    case geminiChecking = "gemini-checking"
    case geminiRejected = "gemini-rejected"
    case geminiUnreachable = "gemini-unreachable"
    case geminiConnected = "gemini-connected"
    case foldersUnavailable = "folders-unavailable"
    case foldersEmpty = "folders-empty"
    case foldersLoaded = "folders-loaded"
    case macNone = "mac-none"
    case macWaiting = "mac-waiting"
    case macGranted = "mac-granted"
    case asksLow = "asks-low"
    case asksMedium = "asks-medium"
    case asksHigh = "asks-high"
    case shortcut
    case shortcutTried = "shortcut-tried"
    case done
    case doneWithFolders = "done-folders"

    var id: String { rawValue }

    static let sampleKey = "example-gemini-key-not-real-0000"

    enum FolderSource { case unavailable, empty, fixtures }

    private var folderSource: FolderSource {
        switch self {
        case .foldersEmpty: return .empty
        case .foldersLoaded, .doneWithFolders: return .fixtures
        default: return .unavailable
        }
    }

    private var grantedPermissions: Set<MacPermission> {
        switch self {
        case .macGranted: return [.accessibility, .screenRecording]
        case .done, .doneWithFolders: return [.accessibility]
        default: return []
        }
    }

    @MainActor
    func makeModel() -> OnboardingModel {
        let backend: InMemoryPermissionBackend
        switch folderSource {
        case .unavailable:
            backend = InMemoryPermissionBackend()
            backend.failure = .unavailable(LivePermissionBackend.unavailableMessage)
        case .empty:
            backend = InMemoryPermissionBackend()
        case .fixtures:
            backend = InMemoryPermissionBackend(folders: Array(RedesignFixtures.folders.prefix(3)))
        }
        let granted = grantedPermissions
        let model = OnboardingModel(
            keyService: PreviewOnboardingKeyService(),
            permissionService: PreviewOnboardingPermissionService(granted: granted),
            folders: PermissionStore(backend: backend),
            capabilities: OnboardingCapabilities(receipts: false),
            readPasteboard: { Self.sampleKey }
        )
        let states = Dictionary(uniqueKeysWithValues: granted.map { ($0, MacPermissionState.granted) })
        switch self {
        case .welcome:
            model.applyPreviewState(step: .welcome)
        case .geminiEmpty:
            model.applyPreviewState(step: .gemini)
        case .geminiFilled:
            model.applyPreviewState(step: .gemini, keyText: Self.sampleKey)
        case .geminiChecking:
            model.applyPreviewState(step: .gemini, keyText: Self.sampleKey, keyState: .checking)
        case .geminiRejected:
            model.applyPreviewState(step: .gemini, keyText: "example-gem", keyState: .rejected)
        case .geminiUnreachable:
            model.applyPreviewState(step: .gemini, keyText: Self.sampleKey,
                                    keyState: .unreachable("Couldn't reach Google to check the key (The Internet connection appears to be offline.)."))
        case .geminiConnected:
            model.applyPreviewState(step: .gemini, keyText: Self.sampleKey, keyState: .connected)
        case .foldersUnavailable, .foldersEmpty, .foldersLoaded:
            model.applyPreviewState(step: .folders, keyText: Self.sampleKey, keyState: .connected)
        case .macNone:
            model.applyPreviewState(step: .mac, keyText: Self.sampleKey, keyState: .connected)
        case .macWaiting:
            model.applyPreviewState(step: .mac, keyText: Self.sampleKey, keyState: .connected,
                                    permissions: [.accessibility: .waiting])
        case .macGranted:
            model.applyPreviewState(step: .mac, keyText: Self.sampleKey, keyState: .connected, permissions: states)
        case .asksLow:
            model.applyPreviewState(step: .asks, keyText: Self.sampleKey, keyState: .connected, demoRisk: .low)
        case .asksMedium:
            model.applyPreviewState(step: .asks, keyText: Self.sampleKey, keyState: .connected, demoRisk: .medium)
        case .asksHigh:
            model.applyPreviewState(step: .asks, keyText: Self.sampleKey, keyState: .connected, demoRisk: .high)
        case .shortcut:
            model.applyPreviewState(step: .shortcut, keyText: Self.sampleKey, keyState: .connected)
        case .shortcutTried:
            model.applyPreviewState(step: .shortcut, keyText: Self.sampleKey, keyState: .connected, triedShortcut: true)
        case .done, .doneWithFolders:
            model.applyPreviewState(step: .done, keyText: Self.sampleKey, keyState: .connected, permissions: states)
        }
        return model
    }
}

// MARK: - Preview window

/// The setup window as the prototype draws it: radius 12, hairline, base-depth shadow, on the
/// desk gradient.
struct OnboardingPreviewWindow: View {
    let state: OnboardingPreviewState

    var body: some View {
        OnboardingView(model: state.makeModel(), onFinish: {}, onOpenSettings: { _ in })
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.window, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.window, style: .continuous)
                .strokeBorder(Theme.glassStroke, lineWidth: Theme.Size.hairline))
            .themeShadow(.base)
            .padding(40)
            .redesignPreviewCanvas()
    }
}

/// Light, dark and Reduce Motion (light) for one state.
private struct OnboardingPreviewTriptych: View {
    let state: OnboardingPreviewState

    var body: some View {
        VStack(spacing: 0) {
            OnboardingPreviewWindow(state: state)
                .environment(\.colorScheme, .light)
            OnboardingPreviewWindow(state: state)
                .environment(\.colorScheme, .dark)
            OnboardingPreviewWindow(state: state)
                .environment(\.colorScheme, .light)
                .forceReducedMotion()
        }
        .frame(width: 800)
    }
}

#Preview("Welcome") { OnboardingPreviewTriptych(state: .welcome) }
#Preview("Gemini · empty") { OnboardingPreviewTriptych(state: .geminiEmpty) }
#Preview("Gemini · filled") { OnboardingPreviewTriptych(state: .geminiFilled) }
#Preview("Gemini · checking") { OnboardingPreviewTriptych(state: .geminiChecking) }
#Preview("Gemini · rejected") { OnboardingPreviewTriptych(state: .geminiRejected) }
#Preview("Gemini · unreachable") { OnboardingPreviewTriptych(state: .geminiUnreachable) }
#Preview("Gemini · connected") { OnboardingPreviewTriptych(state: .geminiConnected) }
#Preview("Folders · unavailable (live)") { OnboardingPreviewTriptych(state: .foldersUnavailable) }
#Preview("Folders · empty") { OnboardingPreviewTriptych(state: .foldersEmpty) }
#Preview("Folders · loaded") { OnboardingPreviewTriptych(state: .foldersLoaded) }
#Preview("Mac · none (Skip for Now)") { OnboardingPreviewTriptych(state: .macNone) }
#Preview("Mac · waiting") { OnboardingPreviewTriptych(state: .macWaiting) }
#Preview("Mac · granted") { OnboardingPreviewTriptych(state: .macGranted) }
#Preview("How It Asks · low") { OnboardingPreviewTriptych(state: .asksLow) }
#Preview("How It Asks · medium") { OnboardingPreviewTriptych(state: .asksMedium) }
#Preview("How It Asks · high") { OnboardingPreviewTriptych(state: .asksHigh) }
#Preview("Shortcut") { OnboardingPreviewTriptych(state: .shortcut) }
#Preview("Shortcut · tried") { OnboardingPreviewTriptych(state: .shortcutTried) }
#Preview("Ready") { OnboardingPreviewTriptych(state: .done) }
#Preview("Ready · folders") { OnboardingPreviewTriptych(state: .doneWithFolders) }
#endif
