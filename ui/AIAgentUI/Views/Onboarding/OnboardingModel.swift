//
//  OnboardingModel.swift
//  AIAgentUI
//
//  Redesign (T12) First run 1a "Setup window, step by step": the step machine behind
//  `OnboardingView` (reference/Onboarding.logic.md, variant "a").
//
//  Rules kept here, testable without a window:
//  - Only the Gemini key is required. Steps after Connect Gemini unlock once the key has been
//    checked with Google AND saved through the app's one key path (`OnboardingKeyServicing`,
//    the same `APIKeyStore` / `APIKeyVerifier` / restart path Settings › Model uses, C13).
//  - Nothing is granted here. Folders are shown as they are today (BACKEND.md R10); Mac
//    permissions are only requested when the owner presses the row's button.
//  - Back / Continue are equal; nothing is a default button.
//

#if os(macOS)
import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - Steps

/// The rail: Welcome, Connect Gemini, Folders, Mac Permissions, How It Asks, Shortcut, Ready.
enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome, gemini, folders, mac, asks, shortcut, done

    var id: Int { rawValue }

    /// Rail label (`STEPS[].nav`).
    var nav: String {
        switch self {
        case .welcome: return "Welcome"
        case .gemini: return "Connect Gemini"
        case .folders: return "Folders"
        case .mac: return "Mac Permissions"
        case .asks: return "How It Asks"
        case .shortcut: return "Shortcut"
        case .done: return "Ready"
        }
    }

    var kicker: String {
        switch self {
        case .welcome: return "WELCOME"
        case .gemini: return "STEP 1 OF 5"
        case .folders: return "STEP 2 OF 5"
        case .mac: return "STEP 3 OF 5 · OPTIONAL"
        case .asks: return "STEP 4 OF 5"
        case .shortcut: return "STEP 5 OF 5"
        case .done: return "READY"
        }
    }

    var title: String {
        switch self {
        case .welcome: return "Good afternoon"
        case .gemini: return "Connect Gemini"
        case .folders: return "Choose the folders it can use"
        case .mac: return "Mac permissions"
        case .asks: return "How it asks"
        case .shortcut: return "Open it from anywhere"
        case .done: return "You’re set up"
        }
    }

    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
}

// MARK: - Copy (reference/Onboarding.copy.md, verbatim unless noted in handoff/status/T12.md)

enum OnboardingCopy {
    static let railFooter = "Everything here can be changed later in Settings."
    static let welcomeBody = "AI Agent does things with the files and apps on this Mac when you ask in plain words. Setup takes about two minutes."
    static let geminiBody = "AI Agent uses Google Gemini to understand requests and plan the steps. Files are only sent when a task reads them."
    /// Shown once the backend serves the folder list (BACKEND.md R10), which is also when the
    /// always-blocked list is enforced.
    static let foldersBody = "It reads and changes files only inside these. Anything else asks first. ~/Library, ~/.ssh and keychains are always off limits."
    /// STUB(T12): folder access has no IPC yet — BACKEND.md R10. The backend uses the folders it
    /// was started with and doesn't enforce an always-blocked list, so the design's body would
    /// promise more than it does (T11 FoldersPane wording, CONFLICTS C10).
    static let foldersBodyToday = "It reads and changes files only inside the folders it was started with. Commands outside them ask first."
    /// The step itself can't add a folder (read-only), so it points to where one can be added.
    static let foldersEmpty = "No folders yet. AI Agent can’t read or change files until one is added in Settings › Folders."
    static let foldersLoading = "Loading folders…"
    static let macBody = "Only needed for Computer Use and notifications. Skip them and it asks the first time a task needs one."
    static let asksBody = "Before anything that changes your Mac, a card shows exactly what will run and what it can’t undo. Nothing runs until you choose. Esc denies; Return does nothing, so you can’t approve by accident."
    static let shortcutBody = "The panel floats over every app and snaps to the edge of the screen you drag it to."
    static let asksExample = "Example. Nothing here runs."

    static let suggestions = ["Tidy my Downloads folder", "Summarize PHYS210-Syllabus.pdf", "Find screenshots older than a month"]

    // Key row
    static let keyPlaceholder = "Paste your Gemini API key"
    static let keyHint = "Get a free key at aistudio.google.com › Get API key."
    static let keyChecking = "Checking with Google…"
    static let keyRejected = "That key wasn’t accepted. Check that it was copied in full."
    static let keyConnected = "Key works. Saved to your login keychain."
    /// Settings › Model's copy for the same failure (same save path).
    static let keySaveFailed = "Could not save the key to your Keychain. Please try again."
    static let checkKeyFirst = "Check your key first"

    // Mac permissions
    static let openSystemSettings = "Open System Settings"
    static let waiting = "Waiting…"
    static let granted = "Granted"

    // Shortcut
    static let shortcutWorks = "That works. The panel opens wherever you are."
    static let changeShortcut = "Change Shortcut…"
    /// The design says ⌥ Space; the app's panel shortcut is ⌘K (`GlobalHotkeyManager`).
    static func shortcutPrompt(_ shortcut: String) -> String { "Press \(shortcut) now to try it" }

    // Welcome rows
    static let welcomeStepsTitle = "Shows each step as it works"
    static let welcomeStepsText = "You see the plan, every command and every file it touches, and can correct it mid-task."
    static let welcomeAsksTitle = "Asks before anything risky"
    static let welcomeAsksText = "Moving files, running commands and using other apps wait for you. High-risk steps need Touch ID."
    static let welcomeReceiptTitle = "Every task ends with a receipt"
    /// CONFLICTS C9: no "any time" undo promise; the backend's undo window expires.
    static let welcomeReceiptText = "Undo a change from its receipt while its undo window is open. If it can’t be undone, it says why."
    /// A backend without receipts (older, or not connected yet): the third row states a rule
    /// that always holds (shared rule 5).
    static let welcomeStopTitle = "You can stop it any time"
    static let welcomeStopText = "Stop stays visible while a task runs, and Esc denies any request."

    // Risk rows (How It Asks)
    static let riskLowText = "Reading files, running ls or git status. Asks once; Always Allow is fine."
    static let riskMediumText = "Moving or renaming files, installing packages, using another app."
    static let riskHighText = "Trash, sudo, payments, System Settings. Always asks, with Touch ID."

    // Buttons
    static let back = "Back"
    static let getStarted = "Get Started"
    static let skipForNow = "Skip for Now"
    static let continueLabel = "Continue"
    static let openAIAgent = "Open AI Agent"

    static func readyBody(folders: Int?, permissionsGranted: Int) -> String {
        guard let folders else {
            // STUB(T12): the folder count isn't known to the app — BACKEND.md R10.
            return "Gemini is connected and \(permissionsGranted) of 3 Mac permissions are granted. Try one of these, or ask in your own words."
        }
        let noun = folders == 1 ? "folder" : "folders"
        let verb = folders == 1 ? "is" : "are"
        return "Gemini is connected, \(folders) \(noun) \(verb) allowed and \(permissionsGranted) of 3 Mac permissions are granted. Try one of these, or ask in your own words."
    }
}

// MARK: - Gemini key

/// What the key row shows (`keySt` in the logic, plus the repo's real failure kinds).
enum OnboardingKeyState: Equatable, Sendable {
    case idle
    case checking
    /// Google accepted it and the Keychain write read back intact.
    case connected
    /// Google refused it (design copy).
    case rejected
    /// The local integrity check (`APIKeyStore.validationMessage`) refused it; its message.
    case invalid(String)
    /// Google couldn't be asked; says nothing about the key. Later steps stay locked.
    case unreachable(String)
    case saveFailed

    var statusText: String? {
        switch self {
        case .idle: return nil
        case .checking: return OnboardingCopy.keyChecking
        case .connected: return OnboardingCopy.keyConnected
        case .rejected: return OnboardingCopy.keyRejected
        case .invalid(let message): return message
        case .unreachable(let message): return message
        case .saveFailed: return OnboardingCopy.keySaveFailed
        }
    }

    /// Red border, warn icon, danger ink.
    var isFailure: Bool {
        switch self {
        case .rejected, .invalid, .saveFailed: return true
        case .idle, .checking, .connected, .unreachable: return false
        }
    }
}

/// The result of one Check Key press.
enum OnboardingKeyCheck: Equatable, Sendable {
    case saved
    case invalid(String)
    case rejected
    case unreachable(String)
    case saveFailed
}

/// The app's one Gemini key path, as Settings › Model uses it (C13).
@MainActor
protocol OnboardingKeyServicing: AnyObject {
    /// The key the app would start the backend with today, if any (prefills the field).
    func storedKey() async -> String?
    /// Integrity check, then Google, then the Keychain. Never logs the key.
    func check(_ key: String) async -> OnboardingKeyCheck
    /// Restarts the backend so it picks up the saved key.
    func reconnect() async
}

// MARK: - Mac permissions

enum MacPermission: String, CaseIterable, Identifiable, Sendable {
    case accessibility, screenRecording, notifications

    var id: String { rawValue }

    var name: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .notifications: return "Notifications"
        }
    }

    /// Why it's asked for. Screen Recording differs from the design's "never stored": the
    /// screenshots go to Gemini (CLAUDE.md computer-use rules, CONFLICTS C21).
    var why: String {
        switch self {
        case .accessibility:
            return "Lets Computer Use click and type in other apps. Any key or mouse move from you pauses it."
        case .screenRecording:
            return "Lets it see the window it’s operating, only during Computer Use. Those screenshots go to Gemini."
        case .notifications:
            return "Shows task receipts and approval requests while the panel is hidden."
        }
    }

    var icon: IconKey {
        switch self {
        case .accessibility: return .pointer
        case .screenRecording: return .screen
        case .notifications: return .bell
        }
    }

    var tile: Color {
        switch self {
        case .accessibility: return Theme.statusToolCall
        case .screenRecording: return Theme.accent
        case .notifications: return Theme.danger
        }
    }
}

enum MacPermissionState: Equatable, Sendable {
    case notGranted
    /// The owner pressed Open System Settings; waiting for macOS to report the change.
    case waiting
    case granted
}

@MainActor
protocol OnboardingPermissionServicing: AnyObject {
    /// Reads the current status without prompting.
    func isGranted(_ permission: MacPermission) async -> Bool
    /// Starts the system's own flow. Called only from the owner's button press.
    func request(_ permission: MacPermission)
}

// MARK: - Capabilities

/// What the live app can honestly show. Every `false` is a backend gap.
struct OnboardingCapabilities: Equatable, Sendable {
    /// Tasks end with a receipt (the backend advertises `task.receipt`).
    var receipts: Bool

    @MainActor static var live: OnboardingCapabilities { .init(receipts: ReceiptFeatures.taskReceipt()) }
}

// MARK: - Model

@MainActor
@Observable
final class OnboardingModel {
    private(set) var step: OnboardingStep = .welcome
    private(set) var keyText = ""
    private(set) var keyState: OnboardingKeyState = .idle
    private(set) var permissions: [MacPermission: MacPermissionState] =
        Dictionary(uniqueKeysWithValues: MacPermission.allCases.map { ($0, .notGranted) })
    private(set) var triedShortcut = false
    /// The How It Asks demo card being shown.
    var demoRisk: Risk = .medium

    /// The same store Settings › Folders reads (T13 acceptance: "same PermissionStore").
    let folders: PermissionStore
    let capabilities: OnboardingCapabilities
    /// The panel shortcut as the app registers it (`GlobalHotkeyManager`: ⌘K).
    let shortcut: OnboardingShortcut

    @ObservationIgnored private let keyService: any OnboardingKeyServicing
    @ObservationIgnored private let permissionService: any OnboardingPermissionServicing
    @ObservationIgnored private let readPasteboard: @MainActor () -> String?
    @ObservationIgnored private var hasLoadedStoredKey = false

    init(keyService: any OnboardingKeyServicing,
         permissionService: any OnboardingPermissionServicing,
         folders: PermissionStore,
         capabilities: OnboardingCapabilities = .live,
         shortcut: OnboardingShortcut = .panel,
         readPasteboard: @escaping @MainActor () -> String? = { nil }) {
        self.keyService = keyService
        self.permissionService = permissionService
        self.folders = folders
        self.capabilities = capabilities
        self.shortcut = shortcut
        self.readPasteboard = readPasteboard
    }

    // MARK: Navigation

    var keyConnected: Bool { keyState == .connected }

    /// The furthest step the rail can reach: Connect Gemini until the key works.
    var furthestReachable: OnboardingStep { keyConnected ? .done : .gemini }

    func canVisit(_ target: OnboardingStep) -> Bool { target.rawValue <= furthestReachable.rawValue }

    /// Continue is held on Connect Gemini until the key works.
    var isGated: Bool { step == .gemini && !keyConnected }

    var canGoBack: Bool { step.previous != nil }

    var nextLabel: String {
        switch step {
        case .done: return OnboardingCopy.openAIAgent
        case .welcome: return OnboardingCopy.getStarted
        case .mac where grantedCount == 0: return OnboardingCopy.skipForNow
        default: return OnboardingCopy.continueLabel
        }
    }

    /// Rail click. Locked steps do nothing.
    func select(_ target: OnboardingStep) {
        guard canVisit(target) else { return }
        step = target
    }

    func back() {
        guard let previous = step.previous else { return }
        step = previous
    }

    /// Continue. Returns true when the owner finished (Open AI Agent on Ready).
    @discardableResult
    func advance() -> Bool {
        guard !isGated else { return false }
        guard let next = step.next else { return true }
        step = next
        return false
    }

    // MARK: Key

    func setKeyText(_ text: String) {
        guard keyState != .checking, text != keyText else { return }
        keyText = text
        keyState = .idle
    }

    func paste() {
        guard keyState != .checking, let text = readPasteboard() else { return }
        setKeyText(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var canCheckKey: Bool {
        !keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && keyState != .checking
    }

    /// The hint shows while the field is empty; otherwise the state's own line.
    var keyStatusText: String? {
        if keyState == .idle { return keyText.isEmpty ? OnboardingCopy.keyHint : nil }
        return keyState.statusText
    }

    /// Prefills the field with the key the app already has (Keychain, migrated legacy copy or
    /// environment), as Settings › Model does. Read once, when Connect Gemini first shows.
    func loadStoredKey() async {
        guard !hasLoadedStoredKey else { return }
        hasLoadedStoredKey = true
        guard keyText.isEmpty, let stored = await keyService.storedKey(), keyText.isEmpty else { return }
        keyText = stored
    }

    func checkKey() async {
        let key = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, keyState != .checking else { return }
        keyState = .checking
        let result = await keyService.check(key)
        switch result {
        case .saved:
            keyText = key
            keyState = .connected
            // Settings › Model restarts the backend after a save; so does setup.
            Task { await keyService.reconnect() }
        case .invalid(let message): keyState = .invalid(message)
        case .rejected: keyState = .rejected
        case .unreachable(let message): keyState = .unreachable(message)
        case .saveFailed: keyState = .saveFailed
        }
    }

    // MARK: Mac permissions

    var grantedCount: Int { permissions.values.filter { $0 == .granted }.count }

    func state(of permission: MacPermission) -> MacPermissionState { permissions[permission] ?? .notGranted }

    /// Open System Settings. Only from the owner's press; nothing is requested otherwise.
    func requestPermission(_ permission: MacPermission) {
        guard state(of: permission) == .notGranted else { return }
        permissions[permission] = .waiting
        permissionService.request(permission)
    }

    /// Polled while Mac Permissions is visible. Waiting rows stay waiting until macOS reports
    /// the grant (or the owner comes back without granting, see `ownerReturned`).
    func refreshPermissions() async {
        for permission in MacPermission.allCases {
            let granted = await permissionService.isGranted(permission)
            let current = state(of: permission)
            if granted {
                permissions[permission] = .granted
            } else if current == .granted {
                permissions[permission] = .notGranted
            }
        }
    }

    /// The app became active again (the owner came back from System Settings). A row still
    /// not granted gets its button back.
    func ownerReturned() async {
        await refreshPermissions()
        for permission in MacPermission.allCases where state(of: permission) == .waiting {
            permissions[permission] = .notGranted
        }
    }

    // MARK: Shortcut

    /// The real panel shortcut was pressed while Shortcut was showing.
    func shortcutPressed() {
        guard step == .shortcut else { return }
        triedShortcut = true
    }

    // MARK: Ready

    var readyBody: String {
        let folderCount: Int? = folders.foldersState == .loaded ? folders.folders.count : nil
        return OnboardingCopy.readyBody(folders: folderCount, permissionsGranted: grantedCount)
    }

    var foldersBody: String {
        folders.foldersState == .loaded ? OnboardingCopy.foldersBody : OnboardingCopy.foldersBodyToday
    }

    #if DEBUG
    /// Previews and render tests only: jump straight to a prototype state.
    func applyPreviewState(step: OnboardingStep,
                           keyText: String = "",
                           keyState: OnboardingKeyState = .idle,
                           permissions: [MacPermission: MacPermissionState] = [:],
                           triedShortcut: Bool = false,
                           demoRisk: Risk = .medium) {
        self.step = step
        self.keyText = keyText
        self.keyState = keyState
        for permission in MacPermission.allCases {
            self.permissions[permission] = permissions[permission] ?? .notGranted
        }
        self.triedShortcut = triedShortcut
        self.demoRisk = demoRisk
        hasLoadedStoredKey = true
    }
    #endif

    func body(for step: OnboardingStep) -> String {
        switch step {
        case .welcome: return OnboardingCopy.welcomeBody
        case .gemini: return OnboardingCopy.geminiBody
        case .folders: return foldersBody
        case .mac: return OnboardingCopy.macBody
        case .asks: return OnboardingCopy.asksBody
        case .shortcut: return OnboardingCopy.shortcutBody
        case .done: return readyBody
        }
    }
}

// MARK: - Shortcut

/// The panel shortcut as keycaps, and the key events that count as it.
struct OnboardingShortcut: Equatable, Sendable {
    /// Keycaps, left to right ("⌘", "K").
    let caps: [String]
    /// The label used in copy ("⌘K").
    let label: String

    /// `GlobalHotkeyManager.registerHotkey()` binds ⌘K (with ⌘⇧K and ⌘⌥K as fallbacks for apps
    /// that consume ⌘K). The design's ⌥ Space isn't bound anywhere (handoff/status/T12.md).
    static let panel = OnboardingShortcut(caps: ["⌘", "K"], label: "⌘K")

    /// Mirrors `HotKeyMonitor.handleKeyEvent`: the same three combinations open the panel.
    static func matchesPanelHotkey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        guard keyCode == UInt16(KeyCode.k.rawValue) else { return false }
        return flags == .command || flags == [.command, .shift] || flags == [.command, .option]
    }
}
#endif
