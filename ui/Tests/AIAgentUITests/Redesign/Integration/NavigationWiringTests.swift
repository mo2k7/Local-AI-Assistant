import AppKit
import Foundation
import SwiftUI
import Testing
import UserNotifications
@testable import AIAgentApp

@Suite("Receipt destination links")
@MainActor
struct ReceiptDestinationTests {
    @Test func opensEarlierCommandByWireIDWhenAnotherChatRanTheSameCommand() throws {
        let rawID = "shell-abcdef01-2345-6789-abcd-ef0123456789"
        let wire = IPCCommandEntry(runID: rawID, command: "pwd", commandTruncated: false, cwd: "",
                                   exitCode: 0, durationMs: 10, status: "ok", note: nil,
                                   decision: "allowed", step: 1, background: false, startedAtMs: 0)
        let record = try #require(ReceiptWireMapper.command(wire))
        let runID = try #require(record.runID)
        let workspace = WorkspaceNavigation(steering: SteeringController(sender: PreviewSteerSender()))
        workspace.focusMode = true
        let navigation = AppNavigation()
        navigation.openFullWindowHandler = { tab in
            if tab == .terminal { workspace.revealTerminal() }
        }
        navigation.openTerminal(selectingRun: runID)
        #expect(workspace.destination == .terminal && !workspace.focusMode)
        let pendingID = try #require(navigation.terminalRunID)

        let state = ShellState()
        state.runStarted(runId: rawID, sessionId: "old-chat", command: "pwd")
        state.runFinished(runId: rawID, exitCode: 0, durationMs: 10, cwd: "/old")
        state.runStarted(runId: "other", sessionId: "new-chat", command: "pwd")
        var view = TerminalPanelViewState()
        view.filter = .failed
        view.query = "other"
        view.reveal(runID: pendingID)
        let snapshot = TerminalPanelSnapshot.make(runs: state.runs, context: TerminalTaskContext(),
                                                  view: view, now: Date())
        #expect(snapshot.earlier.first?.id == rawID)
        #expect(snapshot.selected?.id == rawID && snapshot.selected?.cwd == "/old")
        #expect(snapshot.sidebar.contains { $0.id == "row." + rawID })
    }

    @Test func noteRefSwitchesToItsChatAndSelectsItsIDAmongOtherNotes() async throws {
        let ref = IPCCreatedRef(noteID: "note-b", sessionID: "older-chat", opID: nil, path: nil)
        let wire = IPCCreatedEntry(kind: "note", name: "Checklist", location: "", detail: "",
                                   atMs: 0, step: 1, ref: ref)
        let item = try #require(ReceiptWireMapper.created(wire))
        guard case let .note(id, session)? = item.ref else {
            Issue.record("Expected a note reference"); return
        }
        var chat = "latest-chat"
        var notes: [String] = []
        let route = ReceiptNoteSelection()
        let target = ReceiptNoteSelection.Target(id: id, session: try #require(session))
        await route.resolve(target, activeSession: { chat }, showChat: { chat = $0 },
                            contains: { notes.contains($0) }, refresh: { session in
                                #expect(session == "older-chat")
                                notes = ["session-pad", "note-a", "note-b"]
                                return true
                            })
        #expect(chat == "older-chat" && route.target == target && route.error == nil)
    }

    @Test func changingChatsDuringNoteLoadDoesNotSelectAnUnrelatedNote() async {
        let route = ReceiptNoteSelection()
        var chat = "old"
        await route.resolve(.init(id: "note", session: "old"), activeSession: { chat },
                            showChat: { _ in }, contains: { _ in false }, refresh: { _ in
                                chat = "new"; return true
                            })
        #expect(route.target == nil && route.error == nil)
        await route.resolve(.init(id: "removed", session: "new"), activeSession: { chat },
                            showChat: { _ in }, contains: { _ in false }, refresh: { _ in true })
        #expect(route.target == nil && route.error != nil)
    }
}

// MARK: - Edit in Settings → the rule

@Suite("T13 · Edit in Settings deep link")
@MainActor
struct EditInSettingsDeepLinkTests {

    @Test func theCardsRuleIDLandsOnWithoutAskingAtThatRule() throws {
        // The id the card hands over is the id the Without Asking list uses.
        let command = "git status --short"
        let rule = LivePermissionBackend.rule(forShellCommand: command)
        let navigation = AppNavigation()
        navigation.editInSettings(ruleID: rule.id.uuidString)

        #expect(navigation.isInlineSettingsPresented)
        let link = try #require(navigation.inlineSettingsDeepLink)
        #expect(link == .rule(rule.id))
        #expect(link.pane == .withoutAsking)
        #expect(link.scrollTarget == SettingsAnchor.rule(rule.id))

        // A subsequent entry updates the same inline destination to its exact rule.
        let nextRule = UUID()
        navigation.editInSettings(ruleID: nextRule.uuidString)
        #expect(navigation.isInlineSettingsPresented)
        #expect(navigation.inlineSettingsDeepLink == .rule(nextRule))

        // Anything that isn't a rule id goes nowhere.
        let other = AppNavigation()
        other.editInSettings(ruleID: "not-a-rule")
        #expect(!other.isInlineSettingsPresented)
        #expect(other.inlineSettingsDeepLink == nil)
    }

    @Test func theAlwaysAllowedShellCardOffersThatSameRule() {
        let command = "make clean"
        let request = ApprovalRequest(
            id: "approval-1", risk: .medium, tool: "Shell", icon: "terminal", title: "Run a command",
            sentence: "", verbatim: command, target: "", whatHappens: "", undo: .cantUndo(""),
            permission: "", why: "", askedBy: "", deadline: nil, offersAlways: true, requiresOwnerAuth: false)
        let presentation = ApprovalCardPresentation(request: request, state: .resolved(.alwaysAllow))
        #expect(presentation.settingsRuleID == LivePermissionBackend.rule(forShellCommand: command).id.uuidString)
    }

    @Test func settingsConsumesTheLinkAndPulsesTheRule() async throws {
        let rule = LivePermissionBackend.rule(forShellCommand: "npm test")
        let store = PermissionStore(backend: InMemoryPermissionBackend(rules: [rule]))
        let box = LinkBox(.rule(rule.id))
        let view = SettingsWindowView(
            appState: .shared, permissions: store,
            toolModel: ToolPermissionsModel(store: store, gate: TouchIDGateModel()),
            capabilities: .inMemory,
            deepLink: Binding(get: { box.link }, set: { box.link = $0 }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        for _ in 0..<40 where box.link != nil || store.rules.isEmpty {
            Self.pumpRunLoop(0.02)
            await Task.yield()
        }
        #expect(box.link == nil)                       // landed: Settings handled and consumed it
        #expect(store.rules.contains { $0.id == rule.id })

        // The pulse: the rule row flashes on the deep link (T11's `.flashRing`, keyed on the rule).
        let settings = try IntegrationSource.read("Views/Settings/SettingsWindowView.swift")
        #expect(settings.contains("pendingFlashRule = id"))
        #expect(settings.contains("flashCounts[id, default: 0] += 1"))
        let pane = try IntegrationSource.read("Views/Settings/WithoutAskingPane.swift")
        #expect(pane.contains(".flashRing(trigger: flashCounts[rule.id, default: 0]"))
        #expect(pane.contains(".id(SettingsAnchor.rule(rule.id))"))
        window.close()
    }

    /// Lets SwiftUI lay out and run the view's `onChange` / `task` (sync: `RunLoop.run` is
    /// unavailable from async code).
    static func pumpRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @Test func theLiveCardsAreWiredToTheDeepLink() throws {
        let content = try IntegrationSource.read("Views/MainContentAreaView.swift")
        #expect(content.contains("editInSettings: { ruleID in AppNavigation.shared.editInSettings(ruleID: ruleID) }"))
        let panel = try IntegrationSource.read("Views/MainPanelView.swift")
        #expect(panel.contains("deepLink: $navigation.inlineSettingsDeepLink"))
        let navigation = try IntegrationSource.read("Navigation/AppNavigation.swift")
        #expect(!navigation.contains("settingsWindowDeepLink"))
        #expect(!navigation.contains("openSettingsWindow"))
    }
}

@MainActor
private final class LinkBox {
    var link: SettingsDeepLink?
    init(_ link: SettingsDeepLink?) { self.link = link }
}

// MARK: - First run

@Suite("T13 · didOnboard gating")
@MainActor
struct OnboardingGateTests {

    @Test func decisionMatrix() {
        #expect(OnboardingGate.decide(didOnboard: true, hasSavedKey: false) == .showPanel)
        #expect(OnboardingGate.decide(didOnboard: true, hasSavedKey: true) == .showPanel)
        #expect(OnboardingGate.decide(didOnboard: false, hasSavedKey: false) == .showSetup)
        #expect(OnboardingGate.decide(didOnboard: false, hasSavedKey: true) == .markOnboardedAndShowPanel)
    }

    @Test func aFreshInstallShowsSetupAndRecordsNothing() async throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let decision = await OnboardingGate.resolve(defaults: defaults, hasKeychainKey: { false })
        #expect(decision == .showSetup)
        #expect(defaults.object(forKey: OnboardingGate.didOnboardKey) == nil)
    }

    @Test func anExistingInstallWithASavedKeyIsTreatedAsOnboarded() async throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(await OnboardingGate.resolve(defaults: defaults, hasKeychainKey: { true }) == .markOnboardedAndShowPanel)
        #expect(defaults.bool(forKey: OnboardingGate.didOnboardKey))
        // Next launch: plain panel, and the Keychain isn't asked again.
        var asked = false
        #expect(await OnboardingGate.resolve(defaults: defaults, hasKeychainKey: { asked = true; return false }) == .showPanel)
        #expect(!asked)
    }

    @Test func theLegacyPlaintextKeyCountsAsSaved() async throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("AIza-legacy-key-value-1234567890", forKey: OnboardingGate.legacyKeyDefaultsKey)
        var asked = false
        let decision = await OnboardingGate.resolve(defaults: defaults, hasKeychainKey: { asked = true; return false })
        #expect(decision == .markOnboardedAndShowPanel)
        #expect(!asked)
    }

    @Test func finishingSetupRecordsTheFlag() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        OnboardingGate.markOnboarded(defaults: defaults)
        #expect(defaults.bool(forKey: OnboardingGate.didOnboardKey))
    }

    @Test func firstRunSkipsTheStartupPermissionPrompts() throws {
        let delegate = try IntegrationSource.read("App/AppDelegate.swift")
        let launch = try #require(delegate.range(of: "private func showLaunchSurface()"))
        let body = delegate[launch.lowerBound...].prefix(600)
        let setup = try #require(body.range(of: "case .showSetup:"))
        let panel = try #require(body.range(of: "case .showPanel, .markOnboardedAndShowPanel:"))
        // checkPermissions() is only on the panel branch, after the setup branch.
        let setupBranch = body[setup.upperBound..<panel.lowerBound]
        #expect(!setupBranch.contains("checkPermissions()"))
        #expect(body[panel.upperBound...].contains("checkPermissions()"))
        // And it no longer runs unconditionally at launch.
        let didFinish = try #require(delegate.range(of: "func applicationDidFinishLaunching"))
        let startup = delegate[didFinish.lowerBound..<launch.lowerBound]
        #expect(!startup.contains("        checkPermissions()\n"))
    }

    private static func defaults() throws -> (UserDefaults, String) {
        let name = "t13.onboarding.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }
}

// MARK: - Notifications

@Suite("T13 · Receipt notification routing")
@MainActor
struct NotificationRoutingTests {

    @Test func receiptClicksAreTheRoutersAndEverythingElseIsTheGuards() {
        let guardCategory = GuardNotifier.notificationCategory
        let receipt = ReceiptNotifier.notificationCategory
        let click = UNNotificationDefaultActionIdentifier
        #expect(AppNotificationRouter.route(category: receipt, actionIdentifier: click) == .receipt)
        #expect(AppNotificationRouter.route(category: guardCategory, actionIdentifier: click) == .guardResponder)
        #expect(AppNotificationRouter.route(category: guardCategory, actionIdentifier: UNNotificationDismissActionIdentifier)
                == .guardResponder)
        #expect(AppNotificationRouter.route(category: receipt, actionIdentifier: UNNotificationDismissActionIdentifier)
                == .guardResponder)
        #expect(AppNotificationRouter.route(category: "", actionIdentifier: click) == .guardResponder)
    }

    @Test func aGuardClickReachesTheGuardResponderUntouched() async {
        let router = AppNotificationRouter()
        var opened: [String] = []
        router.openReceipt = { opened.append($0) }
        var forwarded = 0
        await router.handle(category: GuardNotifier.notificationCategory,
                            actionIdentifier: UNNotificationDefaultActionIdentifier,
                            identifier: "guard-1") { forwarded += 1 }
        #expect(forwarded == 1)
        #expect(opened.isEmpty)
    }

    @Test func aReceiptClickOpensTheReceiptAndNeverTheGuardPath() async {
        let router = AppNotificationRouter()
        var opened: [String] = []
        router.openReceipt = { opened.append($0) }
        var forwarded = 0
        let id = ReceiptNotifier.notificationCategory + "." + UUID().uuidString
        await router.handle(category: ReceiptNotifier.notificationCategory,
                            actionIdentifier: UNNotificationDefaultActionIdentifier,
                            identifier: id) { forwarded += 1 }
        #expect(opened == [id])
        #expect(forwarded == 0)
    }

    @Test func theGuardResponderItselfIsUnchanged() throws {
        // Guard handling stays in GuardNotifier.swift (not edited by T13): every delegate call
        // the router doesn't own is forwarded to it as is, and it is installed first so its own
        // later install() can't take the delegate back.
        let router = try IntegrationSource.read("App/AppNotificationRouter.swift")
        #expect(router.contains("await GuardNotificationResponder.shared.userNotificationCenter(center, willPresent: notification)"))
        #expect(router.contains("await GuardNotificationResponder.shared.userNotificationCenter(center, didReceive: response)"))
        let install = try #require(router.range(of: "func install()"))
        let body = router[install.lowerBound...].prefix(400)
        let guardInstall = try #require(body.range(of: "GuardNotificationResponder.shared.install()"))
        let delegate = try #require(body.range(of: "UNUserNotificationCenter.current().delegate = self"))
        #expect(guardInstall.lowerBound < delegate.lowerBound)
        let guardFile = try IntegrationSource.read("Services/ComputerUse/Live/GuardNotifier.swift")
        #expect(!guardFile.contains("Receipt"))
    }

    @Test func aReceiptIdentifierNamesItsReceipt() {
        let center = ReceiptCenter()
        let receipt = Self.receipt()
        center.taskFinished(receipt)
        #expect(center.receipt(forNotificationIdentifier: ReceiptNotifier.identifier(for: receipt)) == receipt)
        #expect(center.receipt(forNotificationIdentifier: "com.aiagent.computeruse.guard.x") == nil)
    }

    static func receipt() -> TaskReceipt {
        RedesignFixtures.tidyDownloadsReceipt(.succeeded)
    }
}

// MARK: - ⌘K

@Suite("T13 · ⌘K opens the palette")
@MainActor
struct PaletteShortcutTests {

    @Test func commandKOpensAndClosesThePaletteWhileThePanelIsKey() {
        let palette = PaletteModel()
        let center = NotificationCenter()
        var panelToggles = 0
        var posts = 0
        let token = center.addObserver(forName: .panelHotkeyPressed, object: nil, queue: nil) { _ in posts += 1 }
        defer { center.removeObserver(token) }
        var panelIsKey = true
        let router = PanelHotkeyRouter(
            isPanelKey: { panelIsKey }, isSetupOpen: { false },
            togglePanel: { panelToggles += 1 }, togglePalette: { palette.toggle() },
            notificationCenter: center)

        #expect(router.handle(.primary) == .togglePalette)
        #expect(palette.isOpen)
        #expect(router.handle(.primary) == .togglePalette)
        #expect(!palette.isOpen)
        #expect(panelToggles == 0)

        // ⌘⇧K / ⌘⌥K always show or hide the panel.
        #expect(router.handle(.fallback) == .togglePanel)
        #expect(panelToggles == 1)

        // Panel not in front: ⌘K brings the panel, as before.
        panelIsKey = false
        #expect(router.handle(.primary) == .togglePanel)
        #expect(panelToggles == 2)
        #expect(!palette.isOpen)
        #expect(posts == 4)                  // every hotkey press tells setup's try-it
    }

    @Test func duringSetupTheShortcutOnlyTellsSetup() {
        let center = NotificationCenter()
        var posts = 0
        let token = center.addObserver(forName: .panelHotkeyPressed, object: nil, queue: nil) { _ in posts += 1 }
        defer { center.removeObserver(token) }
        var acted = false
        let router = PanelHotkeyRouter(
            isPanelKey: { true }, isSetupOpen: { true },
            togglePanel: { acted = true }, togglePalette: { acted = true }, notificationCenter: center)
        #expect(router.handle(.primary) == PanelHotkeyRouter.Action.none)
        #expect(router.handle(.fallback) == PanelHotkeyRouter.Action.none)
        #expect(!acted)
        #expect(posts == 2)
    }

    @Test func theMenuBarItemNamesTheKeyThatAlwaysTogglesThePanel() throws {
        let app = try IntegrationSource.read("App/AIAgentUIApp.swift")
        #expect(app.contains(".keyboardShortcut(\"k\", modifiers: [.command, .shift])"))
        #expect(!app.contains(".keyboardShortcut(\"k\", modifiers: .command)"))
        // The palette isn't bound with a SwiftUI shortcut (the Carbon hotkey consumes ⌘K, and
        // with the local monitor it would toggle twice).
        let panel = try IntegrationSource.read("Views/MainPanelView.swift")
        #expect(!panel.contains("keyboardShortcut(\"k\""))
        #expect(panel.contains("PaletteLiveHost("))
        #expect(panel.contains("|| navigation.palette.isOpen)"))   // Esc never also stops a run
        let delegate = try IntegrationSource.read("App/AppDelegate.swift")
        #expect(delegate.contains("togglePalette: { AppNavigation.shared.palette.toggle() }"))
    }

    @Test func theWelcomeHintOpensThePalette() throws {
        let content = try IntegrationSource.read("Views/MainContentAreaView.swift")
        #expect(content.contains("onOpenPalette: { AppNavigation.shared.palette.open() }"))
        let welcome = try IntegrationSource.read("Views/Components/WelcomeView.swift")
        #expect(!welcome.contains("STUB(T03)"))
        #expect(TimelineCopy.more == "More")
    }
}
