#if os(macOS)
//
//  AppDelegate.swift
//  AIAgentUI
//
//  Created for Personal macOS AI Agent
//  Status: Active - Application lifecycle and hotkey management
//

import Foundation
import AppKit
import SwiftUI
import ApplicationServices

/// Application delegate for handling lifecycle events, hotkeys, and system integration
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    
    // MARK: - Properties
    
    /// Reference to the floating panel controller
    private let panelController = FloatingPanelController.shared

    /// Reference to the notes panel controller
    private let notesPanelController = NotesPanelController.shared

    /// Reference to the global hotkey manager
    private let hotkeyManager = GlobalHotkeyManager.shared
    
    /// Reference to the permissions manager
    private let permissionsManager = PermissionsManager.shared

    /// Prevents duplicate toggles when multiple hotkey paths fire for one keypress
    private var lastToggleUptime: TimeInterval = 0
    private let toggleDebounceInterval: TimeInterval = 0.25

    /// ⌘K → palette while the panel is key, else the panel; fallbacks → the panel (T13).
    private lazy var hotkeyRouter = PanelHotkeyRouter(
        isPanelKey: { FloatingPanelController.shared.isKeyAndVisible },
        isSetupOpen: { OnboardingWindowController.shared.isOpen },
        togglePanel: { [weak self] in self?.togglePanel() },
        togglePalette: { AppNavigation.shared.palette.toggle() }
    )

    /// ⌘⌥N opens and closes the notes drawer while the app is active (T08 Q1).
    private var notesShortcutMonitor: Any?
    
    /// Reference to the app state
    private var appState: AppState {
        AppState.shared
    }

    private let bootstrapScriptRelativePath = "scripts/start_latest_app.sh"

    private enum PreferenceKeys {
        static let showInDock = "showInDock"
        static let enableSnapping = "enableSnapping"
        static let panelOpacity = "panelOpacity"
        static let animationsEnabled = "animationsEnabled"
    }
    
    // MARK: - Lifecycle
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A crash from a layout loop otherwise reports only "abort() called".
        CrashReasonRecorder.install()
        // Session 2: notify for background tasks' questions, approvals and results.
        InboxModel.shared.onItemsChanged = { await InboxNotifier.shared.observe($0) }
        if relaunchViaLatestBuildBootstrapIfNeeded() {
            NSApp.terminate(nil)
            return
        }

        // Configure app to be an agent (no dock icon by default)
        configureAppBehavior()

        // Re-register global hotkey when Accessibility is granted mid-session
        permissionsManager.onPermissionChange = { [weak self] permissionType, newStatus in
            guard self != nil, permissionType == .accessibility, newStatus == .authorized else { return }
            // Accessibility was just granted — enable the global NSEvent monitor
            HotKeyMonitor.shared.startMonitoring(includeGlobalMonitor: true)
        }
        
        // Set up the floating panel
        setupFloatingPanel()

        // Set up the notes panel
        setupNotesPanel()

        // Register global hotkey (Cmd+K)
        setupGlobalHotkey()

        // Redesign wiring: run events, windows, notifications, ⌘⌥N (T13)
        setupRedesignWiring()

        // Start the app (auto-start backend and connect)
        Task {
            await appState.startup()
        }

        // First run (T12): the setup window instead of the panel, and no startup permission
        // prompts (setup asks on its own step, only when the owner presses the button).
        // Existing installs with a saved key count as set up (`OnboardingGate`).
        Task { @MainActor [weak self] in
            await self?.showLaunchSurface()
        }
    }

    private func showLaunchSurface() async {
        switch await OnboardingGate.resolve() {
        case .showSetup:
            showOnboarding()
        case .showPanel, .markOnboardedAndShowPanel:
            // Check and request permissions
            checkPermissions()
            // The standard workspace is primary; the shortcut still summons the compact panel.
            AgentWindowController.shared.show(tab: .timeline, appState: appState)
        }
    }

    /// The first-run setup window (T12 Q1). Ready › Open AI Agent records `didOnboard` and
    /// shows the panel. Closing it early shows the panel without the flag, so setup returns
    /// next launch.
    private func showOnboarding() {
        OnboardingWindowController.shared.show(
            model: .live(appState: appState, folders: AppSettingsStores.shared.permissions),
            onFinish: { [weak self] in
                OnboardingGate.markOnboarded()
                guard let self else { return }
                AgentWindowController.shared.show(tab: .timeline, appState: self.appState)
            },
            onClosedEarly: { [weak self] in
                guard let self else { return }
                AgentWindowController.shared.show(tab: .timeline, appState: self.appState)
            },
            onOpenSettings: { link in
                AgentWindowController.shared.showSettings(link: link)
            }
        )
    }

    /// Connects the redesign surfaces (T13): the run event stream, the windows the views ask
    /// for, the notification delegate and the notes shortcut.
    private func setupRedesignWiring() {
        RunEventRouter.shared.attach(to: appState)

        let navigation = AppNavigation.shared
        navigation.openFullWindowHandler = { tab in AgentWindowController.shared.show(tab: tab) }
        navigation.openReceiptWindowHandler = { receipt, state in
            ReceiptWindowController.shared.show(receipt, state: state)
        }
        PlanReviewCoordinator.shared.present = { model in PlanReviewWindowController.shared.show(model) }
        PlanReviewCoordinator.shared.dismiss = { PlanReviewWindowController.shared.close() }

        AppNotificationRouter.shared.install()
        // Session 6: a chat off screen that finishes or needs you posts a notification.
        appState.installChatNotifications(ChatNotifier.shared)
        appState.installModelWarmup()

        notesShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.isNotesShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                self?.toggleNotes()
                return nil
            }
            if Self.isTerminalShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                self?.openTerminalPanel()
                return nil
            }
            return event
        }
    }

    /// ⌘⌥N exactly (no other modifier).
    nonisolated static func isNotesShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.intersection(.deviceIndependentFlagsMask) == [.command, .option]
            && UInt32(keyCode) == KeyCode.n.rawValue
    }

    /// ⌘J exactly (no other modifier): Open Terminal Panel, as the composer and palette show.
    nonisolated static func isTerminalShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.intersection(.deviceIndependentFlagsMask) == [.command]
            && UInt32(keyCode) == KeyCode.j.rawValue
    }

    /// Opens the full window on its Terminal tab (live commands and history).
    @objc func openTerminalPanel() {
        AppNavigation.shared.openFullWindow(tab: .terminal)
    }

    private func relaunchViaLatestBuildBootstrapIfNeeded() -> Bool {
        guard !InstalledBackend.isPackaged else { return false }
        let env = ProcessInfo.processInfo.environment
        let bootstrapped = env["AI_AGENT_BOOTSTRAPPED"] == "1"
        let bootstrapParentPID = env["AI_AGENT_BOOTSTRAP_PARENT_PID"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let disableReexec = env["AI_AGENT_DISABLE_BOOTSTRAP_REEXEC"] == "1"

        // Already launched via start_latest_app.sh — skip re-exec entirely.
        if bootstrapped && (disableReexec || (bootstrapParentPID?.isEmpty == false)) {
            NSLog("Bootstrap re-exec skipped: process already bootstrapped.")
            return false
        }
        // Explicitly disabled.
        if disableReexec {
            NSLog("Bootstrap re-exec skipped: AI_AGENT_DISABLE_BOOTSTRAP_REEXEC=1.")
            return false
        }
        // Running inside a test harness.
        if env["XCTestConfigurationFilePath"] != nil {
            NSLog("Bootstrap re-exec skipped: XCTest environment detected.")
            return false
        }

        guard let (projectRoot, scriptURL) = locateBootstrapScript() else {
            NSLog("Bootstrap re-exec skipped: start_latest_app.sh not found.")
            return false
        }
        NSLog("Bootstrap re-exec launching clean startup script: %@", scriptURL.path)

        // Run the startup script end-to-end so swift run triggers the same
        // full clean bootstrap flow as running scripts/start_latest_app.sh directly.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]
        process.currentDirectoryURL = projectRoot
        var childEnv = env
        childEnv["AI_AGENT_BOOTSTRAPPED"] = "1"
        childEnv["AI_AGENT_DISABLE_BOOTSTRAP_REEXEC"] = "1"
        childEnv["AI_AGENT_BOOTSTRAP_PARENT_PID"] = "\(ProcessInfo.processInfo.processIdentifier)"
        process.environment = childEnv

        do {
            try process.run()
            return true
        } catch {
            NSLog("Bootstrap relaunch failed: %@", error.localizedDescription)
            return false
        }
    }

    private func locateBootstrapScript() -> (URL, URL)? {
        let fileManager = FileManager.default

        var seeds: [URL] = []
        // Explicit override first (same variable BackendLauncher honours), then
        // the working directory. Never hard-code a checkout location: the
        // project has moved before and a stale path silently breaks bootstrap.
        if let configuredRoot = ProcessInfo.processInfo.environment["AI_AGENT_PROJECT_ROOT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredRoot.isEmpty {
            seeds.append(URL(fileURLWithPath: (configuredRoot as NSString).expandingTildeInPath))
        }
        seeds.append(URL(fileURLWithPath: fileManager.currentDirectoryPath))
        if let executableURL = Bundle.main.executableURL {
            seeds.append(executableURL.deletingLastPathComponent())
        }
        seeds.append(Bundle.main.bundleURL.deletingLastPathComponent())

        var visited = Set<String>()
        for seed in seeds {
            var probe = seed.standardizedFileURL
            for _ in 0..<10 {
                if !visited.insert(probe.path).inserted {
                    break
                }

                let scriptURL = probe.appendingPathComponent(bootstrapScriptRelativePath)
                let pyprojectURL = probe.appendingPathComponent("pyproject.toml")
                if fileManager.isExecutableFile(atPath: scriptURL.path),
                   fileManager.fileExists(atPath: pyprojectURL.path) {
                    return (probe, scriptURL)
                }

                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path {
                    break
                }
                probe = parent
            }
        }

        return nil
    }
    
    /// Checks required macOS permissions and prompts user if needed
    private func checkPermissions() {
        // Perform initial permission check
        permissionsManager.performStartupCheck()

        // Only trigger permission requests (which start background polling) when
        // the permissions modal was actually shown — i.e. critical permissions
        // (accessibility / automation) are missing.  Avoid starting polling when
        // the only "missing" permission is screen recording whose async probe
        // hasn't resolved yet; that false-negative causes the polling loop to
        // fire showPermissionsGrantedNotification() spuriously.
        if permissionsManager.showPermissionsModal {
            // Request accessibility permission (required for hotkey)
            permissionsManager.requestPermission(.accessibility)
        }

        // Proactively request Screen Recording at startup whenever it isn't
        // already authorized. `requestPermission(.screenRecording)` calls
        // CGRequestScreenCaptureAccess(), the ONLY API that registers the app in
        // System Settings → Screen & System Audio Recording (and prompts on a
        // fresh/notDetermined state). The SCShareableContent probe can't register
        // the app and collapses notDetermined→denied, so without this proactive
        // request the app never appears in the list on a fresh or reset system
        // and the user has no row to toggle. Safe when already authorized
        // (CGRequest is then a no-op and shows no prompt).
        if permissionsManager.checkPermission(.screenRecording) != .authorized {
            permissionsManager.requestPermission(.screenRecording)
        }
    }
    
    /// Session 2: background tasks run only while the app runs, so quitting with some still
    /// working asks first (QuitGuard). The count is refreshed (at most 1.5 s) before asking.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ConnectionState.shared.isConnected else { return .terminateNow }
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await InboxModel.shared.reload() }
                group.addTask { try? await Task.sleep(for: .milliseconds(1500)) }
                await group.next()
                group.cancelAll()
            }
            let quit = await QuitGuard.decideAndMark(
                running: InboxModel.shared.runningBackground, ask: QuitGuard.askWithAlert,
                mark: { _ = await InboxModel.shared.markOwnerQuit() })
            NSApp.reply(toApplicationShouldTerminate: quit)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Unregister hotkey
        hotkeyManager.unregisterHotkey()
        HotKeyMonitor.shared.stopMonitoring()
        if let notesShortcutMonitor {
            NSEvent.removeMonitor(notesShortcutMonitor)
            self.notesShortcutMonitor = nil
        }

        // Shutdown backend and disconnect
        appState.shutdown()
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The Dock reopens the primary workspace.
        if !flag {
            AgentWindowController.shared.show(tab: .timeline, appState: appState)
        }
        return true
    }
    
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    // MARK: - Configuration
    
    /// Configures app behavior (agent mode, dock visibility, etc.)
    private func configureAppBehavior() {
        // Default to dock-visible mode for reliable activation/hotkey focus semantics.
        // Users can disable this later in settings.
        let defaults = UserDefaults.standard
        let showInDock: Bool
        if defaults.object(forKey: PreferenceKeys.showInDock) == nil {
            defaults.set(true, forKey: PreferenceKeys.showInDock)
            showInDock = true
        } else {
            showInDock = defaults.bool(forKey: PreferenceKeys.showInDock)
        }

        Self.applyDockVisibility(showInDock)
    }
    
    /// Sets up the floating panel
    private func setupFloatingPanel() {
        PanelPositionManager.shared.isSnappingEnabled = Self.loadBool(
            key: PreferenceKeys.enableSnapping,
            defaultValue: true
        )
        panelController.setup(appState: appState)
        panelController.applyAppearancePreferences(
            opacity: Self.loadDouble(
                key: PreferenceKeys.panelOpacity,
                defaultValue: 0.95
            ),
            animationsEnabled: Self.loadBool(
                key: PreferenceKeys.animationsEnabled,
                defaultValue: true
            )
        )
    }
    
    /// Sets up the notes panel (hidden by default, shown on demand)
    private func setupNotesPanel() {
        notesPanelController.setup(appState: appState)
    }

    /// Sets up the global Cmd+K hotkey
    private func setupGlobalHotkey() {
        // Set up the primary Carbon callback (⌘K vs its ⌘⇧K / ⌘⌥K fallbacks)
        hotkeyManager.onPanelHotkey = { [weak self] key in
            self?.togglePanelDebounced(key)
        }
        
        // Register Carbon hotkeys first (works globally without Accessibility permission)
        let carbonRegistered = hotkeyManager.registerHotkey()
        if !carbonRegistered {
            print("Global hotkey registration via Carbon failed. Falling back to NSEvent monitors.")
        }

        // Always keep local monitor active (works when app is focused).
        // Enable global monitor only when Accessibility permission is granted.
        HotKeyMonitor.shared.onPanelHotkey = { [weak self] key in
            self?.togglePanelDebounced(key)
        }

        let accessibilityTrusted = AXIsProcessTrusted()
        HotKeyMonitor.shared.startMonitoring(includeGlobalMonitor: accessibilityTrusted)

        if !accessibilityTrusted {
            print("Accessibility permission is not granted. NSEvent global hotkey monitor is disabled.")
        }

        if !carbonRegistered && !accessibilityTrusted {
            print("No working global hotkey path available yet. Grant Accessibility in System Settings.")
        }
    }

    private func togglePanelDebounced(_ key: PanelHotkey) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleUptime >= toggleDebounceInterval else {
            return
        }
        lastToggleUptime = now
        // Posts `.panelHotkeyPressed` (T12 setup's try-it), then panel or palette.
        hotkeyRouter.handle(key)
    }
    
    // MARK: - Actions
    
    /// Toggles panel visibility
    @objc func togglePanel() {
        panelController.toggle()
    }
    
    /// Shows the panel
    @objc func showPanel() {
        panelController.show()
    }
    
    /// Hides the panel
    @objc func hidePanel() {
        panelController.hide()
    }

    /// Toggles the notes panel
    @objc func toggleNotes() {
        notesPanelController.toggle()
    }

    /// Reconnects to the backend
    @objc func reconnect() {
        Task {
            await appState.reconnect()
        }
    }
    
    /// Clears all messages
    @objc func clearMessages() {
        Task { @MainActor in
            appState.clearMessages()
        }
    }
    
    /// Quits the application
    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - Runtime Preference Application

extension AppDelegate {
    static func applyDockVisibility(_ showInDock: Bool) {
        // Defer the policy change to the next run-loop turn so the window
        // server has finished initialising this process.  Calling
        // setActivationPolicy too early triggers the harmless but noisy
        // "Task policy set failed: 4 ((os/kern) invalid argument)" log.
        DispatchQueue.main.async {
            let targetPolicy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
            if NSApp.activationPolicy() != targetPolicy {
                _ = NSApp.setActivationPolicy(targetPolicy)
            }
            if showInDock && !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private static func loadBool(key: String, defaultValue: Bool) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    private static func loadDouble(key: String, defaultValue: Double) -> Double {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.double(forKey: key)
    }
}

// MARK: - Menu Actions

extension AppDelegate {
    
    /// Creates the application menu
    func createApplicationMenu() -> NSMenu {
        let menu = NSMenu()
        
        // Toggle panel
        let toggleItem = NSMenuItem(
            title: "Toggle Panel",
            action: #selector(togglePanel),
            keyEquivalent: "k"
        )
        toggleItem.keyEquivalentModifierMask = .command
        menu.addItem(toggleItem)
        
        menu.addItem(.separator())
        
        // Reconnect
        let reconnectItem = NSMenuItem(
            title: "Reconnect",
            action: #selector(reconnect),
            keyEquivalent: "r"
        )
        reconnectItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(reconnectItem)
        
        // Toggle notes panel
        let notesItem = NSMenuItem(
            title: "Toggle Notes",
            action: #selector(toggleNotes),
            keyEquivalent: "n"
        )
        notesItem.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(notesItem)

        // Terminal panel (full window, Terminal tab)
        let terminalItem = NSMenuItem(
            title: "Open Terminal Panel",
            action: #selector(openTerminalPanel),
            keyEquivalent: "j"
        )
        terminalItem.keyEquivalentModifierMask = [.command]
        menu.addItem(terminalItem)

        // Clear messages
        let clearItem = NSMenuItem(
            title: "Clear Messages",
            action: #selector(clearMessages),
            keyEquivalent: ""
        )
        menu.addItem(clearItem)
        
        menu.addItem(.separator())
        
        // Permissions
        let permissionsItem = NSMenuItem(
            title: "Permissions...",
            action: #selector(showPermissions),
            keyEquivalent: ""
        )
        menu.addItem(permissionsItem)
        
        // Preferences
        let prefsItem = NSMenuItem(
            title: "Settings...",
            action: #selector(showPreferences),
            keyEquivalent: ","
        )
        prefsItem.keyEquivalentModifierMask = .command
        menu.addItem(prefsItem)
        
        menu.addItem(.separator())
        
        // Quit
        let quitItem = NSMenuItem(
            title: "Quit AI Agent",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = .command
        menu.addItem(quitItem)
        
        return menu
    }
    
    @objc func showPreferences() {
        AgentWindowController.shared.showSettings(appState: appState)
    }

    @objc func showPermissions() {
        // Set the flag to show the permissions modal
        permissionsManager.showPermissionsModal = true
    }
}

// MARK: - Status Item (Menu Bar Icon)

extension AppDelegate {
    
    /// Creates and configures the status bar item
    func setupStatusBarItem() -> NSStatusItem {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "brain", accessibilityDescription: "AI Agent")
            button.image?.isTemplate = true
        }
        
        statusItem.menu = createStatusBarMenu()
        
        return statusItem
    }
    
    /// Creates the status bar menu
    private func createStatusBarMenu() -> NSMenu {
        let menu = NSMenu()
        
        // Connection status
        let statusItem = NSMenuItem(title: "Disconnected", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        
        menu.addItem(.separator())
        
        // Toggle panel
        let toggleItem = NSMenuItem(
            title: "Show/Hide Panel",
            action: #selector(togglePanel),
            keyEquivalent: "k"
        )
        toggleItem.keyEquivalentModifierMask = .command
        menu.addItem(toggleItem)
        
        // Reconnect
        let reconnectItem = NSMenuItem(
            title: "Reconnect",
            action: #selector(reconnect),
            keyEquivalent: ""
        )
        menu.addItem(reconnectItem)
        
        menu.addItem(.separator())
        
        // Settings
        let settingsItem = NSMenuItem(
            title: "Settings...",
            action: #selector(showPreferences),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = .command
        menu.addItem(settingsItem)
        
        menu.addItem(.separator())
        
        // Quit
        let quitItem = NSMenuItem(
            title: "Quit",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = .command
        menu.addItem(quitItem)
        
        return menu
    }
    
    /// Updates the status bar item to reflect current connection status
    func updateStatusBarItem(_ statusItem: NSStatusItem) {
        Task { @MainActor in
            guard let menu = statusItem.menu,
                  let statusMenuItem = menu.items.first else { return }
            
            if appState.isConnected {
                statusMenuItem.title = "Connected"
            } else {
                statusMenuItem.title = "Disconnected"
            }
        }
    }
}
#endif

// MARK: - iOS AppDelegate (Siri handoff silent-notification handler)

#if os(iOS)

import Foundation
import UIKit
import AIAgentCore

extension Notification.Name {
    /// Posted when the main app receives a `continuation_marker_id`
    /// silent notification and successfully reads the marker.  Views
    /// observing this can surface "Agent resumed from background"
    /// state.  `userInfo["sessionID"]` carries the session UUID as a
    /// String, `userInfo["markerID"]` carries the marker UUID.
    static let agentResumedFromHandoff = Notification.Name(
        "aiagent.agentResumedFromHandoff"
    )
}

/// iOS application delegate.
///
/// Primary responsibilities on iOS:
/// - Bridge the silent `content-available` notification from the
///   Siri intent extension (`continuation_marker_id` payload) into
///   `HandoffCoordinator.shared.receiveMarker` so the main app can
///   resume a long-running agent task.
///
/// The SwiftUI iOS entry point (`AIAgentUIApp`) attaches this class
/// with `@UIApplicationDelegateAdaptor`.
@MainActor
final class IOSAppDelegate: NSObject, UIApplicationDelegate {

    // MARK: - Launch

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Request notification authorization lazily — the silent
        // `content-available` channel still works without an alert
        // permission, but the completion notification posted after a
        // handoff finishes needs alert entitlement.
        return true
    }

    // MARK: - Remote notification handoff

    /// Silent-notification entry point.  The Siri intent extension
    /// posts a `UNNotificationRequest` with
    /// `content.contentAvailable = 1` and
    /// `userInfo["continuation_marker_id"] = <uuid>` to wake the
    /// main-app process.  We read the marker, hand it off to a future
    /// `SiriAgentEngine.resume` path (Wave 5 wiring), and notify the
    /// UI via `Notification.Name.agentResumedFromHandoff`.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard
            let markerIDString = userInfo["continuation_marker_id"] as? String,
            let markerID = UUID(uuidString: markerIDString)
        else {
            completionHandler(.noData)
            return
        }

        Task {
            do {
                let marker = try await HandoffCoordinator.shared.receiveMarker(markerID: markerID)
                // Post a notification so observing views (SiriAgentView,
                // Live Activity bridges) can react.  The actual engine
                // reconstruction happens in Wave 5 when
                // `SiriAgentEngine` is wired into the main app — until
                // then the main app shows a "Agent resumed" UI hint.
                NotificationCenter.default.post(
                    name: .agentResumedFromHandoff,
                    object: nil,
                    userInfo: [
                        "sessionID": marker.sessionID.uuidString,
                        "markerID": marker.id.uuidString,
                    ]
                )
                completionHandler(.newData)
            } catch {
                completionHandler(.failed)
            }
        }
    }
}

#endif
