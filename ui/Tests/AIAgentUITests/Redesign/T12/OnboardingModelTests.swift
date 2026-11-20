#if os(macOS)
import AppKit
import Foundation
import Security
import SwiftUI
import Testing
@testable import AIAgentApp

// Assertions avoid `#expect(x == true/false)` (they pass vacuously with the pinned
// swift-testing); bare Bools and enum comparisons only.

// MARK: - Fakes

@MainActor
private final class FakeKeyService: OnboardingKeyServicing {
    var result: OnboardingKeyCheck
    var stored: String?
    private(set) var checked: [String] = []
    private(set) var reconnects = 0
    private(set) var storedReads = 0

    init(result: OnboardingKeyCheck = .saved, stored: String? = nil) {
        self.result = result
        self.stored = stored
    }

    func storedKey() async -> String? { storedReads += 1; return stored }
    func check(_ key: String) async -> OnboardingKeyCheck { checked.append(key); return result }
    func reconnect() async { reconnects += 1 }
}

@MainActor
private final class FakePermissionService: OnboardingPermissionServicing {
    var granted: Set<MacPermission> = []
    private(set) var requested: [MacPermission] = []

    func isGranted(_ permission: MacPermission) async -> Bool { granted.contains(permission) }
    func request(_ permission: MacPermission) { requested.append(permission) }
}

@MainActor
private func makeModel(key: FakeKeyService = FakeKeyService(),
                       permissions: FakePermissionService = FakePermissionService(),
                       folders: [FolderAccess]? = nil,
                       pasteboard: String? = nil) -> OnboardingModel {
    let backend = InMemoryPermissionBackend(folders: folders ?? [])
    if folders == nil { backend.failure = .unavailable(LivePermissionBackend.unavailableMessage) }
    return OnboardingModel(keyService: key, permissionService: permissions,
                           folders: PermissionStore(backend: backend),
                           readPasteboard: { pasteboard })
}

private let goodKey = "example-gemini-key-not-real-0000"

@MainActor
private func connect(_ model: OnboardingModel) async {
    model.setKeyText(goodKey)
    await model.checkKey()
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<200 where !condition() {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// ui/AIAgentUI/Views/Onboarding/<name>
private func onboardingSource(_ name: String) throws -> String {
    var url = URL(fileURLWithPath: #filePath)   // ui/Tests/AIAgentUITests/Redesign/T12/<file>
    for _ in 0..<5 { url.deleteLastPathComponent() }
    url.appendPathComponent("AIAgentUI/Views/Onboarding/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

/// The source without `//` comment lines (doc comments name things the code must not do).
private func onboardingCode(_ name: String) throws -> String {
    try onboardingSource(name)
        .split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

private let onboardingFiles = ["OnboardingModel.swift", "OnboardingServices.swift", "OnboardingView.swift",
                               "SetupRows.swift", "OnboardingPreviews.swift"]

// MARK: - Steps and gating

@Suite("T12 Onboarding model")
@MainActor
struct OnboardingModelTests {
    @Test func railOrderAndCopyMatchTheDesign() {
        #expect(OnboardingStep.allCases.map(\.nav) ==
                ["Welcome", "Connect Gemini", "Folders", "Mac Permissions", "How It Asks", "Shortcut", "Ready"])
        #expect(OnboardingStep.allCases.map(\.kicker) ==
                ["WELCOME", "STEP 1 OF 5", "STEP 2 OF 5", "STEP 3 OF 5 · OPTIONAL", "STEP 4 OF 5", "STEP 5 OF 5", "READY"])
    }

    @Test func laterStepsStayLockedUntilTheKeyWorks() {
        let model = makeModel()
        #expect(model.step == .welcome)
        #expect(model.canVisit(.gemini))
        #expect(!model.canVisit(.folders))
        model.select(.done)
        #expect(model.step == .welcome)

        model.advance()
        #expect(model.step == .gemini)
        #expect(model.isGated)
        let finished = model.advance()
        #expect(!finished)
        #expect(model.step == .gemini)
        model.select(.mac)
        #expect(model.step == .gemini)
    }

    @Test func aWorkingKeyUnlocksEveryStepAndRestartsTheBackend() async {
        let key = FakeKeyService(result: .saved)
        let model = makeModel(key: key)
        model.select(.gemini)
        await connect(model)
        #expect(key.checked == [goodKey])
        #expect(model.keyState == .connected)
        #expect(model.keyStatusText == "Key works. Saved to your login keychain.")
        #expect(!model.isGated)
        #expect(OnboardingStep.allCases.allSatisfy { model.canVisit($0) })
        await waitUntil { key.reconnects == 1 }
        #expect(key.reconnects == 1)
    }

    @Test func aRejectedOrUncheckedKeyKeepsSetupLocked() async {
        for result in [OnboardingKeyCheck.rejected, .unreachable("Couldn't reach Google."),
                       .invalid("That key is too short — it may have been cut off when copying."), .saveFailed] {
            let key = FakeKeyService(result: result)
            let model = makeModel(key: key)
            model.select(.gemini)
            await connect(model)
            #expect(!model.keyConnected)
            #expect(model.isGated)
            #expect(!model.canVisit(.folders))
            #expect(key.reconnects == 0)
        }
    }

    @Test func failureCopy() async {
        let model = makeModel(key: FakeKeyService(result: .rejected))
        await connect(model)
        #expect(model.keyStatusText == "That key wasn’t accepted. Check that it was copied in full.")
        #expect(model.keyState.isFailure)

        let invalid = makeModel(key: FakeKeyService(result: .invalid("Enter a key.")))
        await connect(invalid)
        #expect(invalid.keyStatusText == "Enter a key.")

        let offline = makeModel(key: FakeKeyService(result: .unreachable("Couldn't reach Google.")))
        await connect(offline)
        #expect(offline.keyStatusText == "Couldn't reach Google.")
        #expect(!offline.keyState.isFailure)
    }

    @Test func hintShowsOnlyWhileTheFieldIsEmpty() {
        let model = makeModel()
        #expect(model.keyStatusText == "Get a free key at aistudio.google.com › Get API key.")
        model.setKeyText("abc")
        #expect(model.keyStatusText == nil)
        #expect(model.canCheckKey)
        model.setKeyText("")
        #expect(!model.canCheckKey)
    }

    @Test func editingAWorkingKeyLocksTheLaterStepsAgain() async {
        let model = makeModel()
        await connect(model)
        #expect(model.keyConnected)
        model.setKeyText(goodKey + "x")
        #expect(model.keyState == .idle)
        #expect(!model.canVisit(.folders))
    }

    @Test func pasteFillsTheFieldFromThePasteboardOnly() {
        let model = makeModel(pasteboard: "  \(goodKey)\n")
        model.paste()
        #expect(model.keyText == goodKey)
        let empty = makeModel(pasteboard: nil)
        empty.paste()
        #expect(empty.keyText.isEmpty)
    }

    @Test func theStoredKeyIsReadOnceToPrefill() async {
        let key = FakeKeyService(stored: goodKey)
        let model = makeModel(key: key)
        await model.loadStoredKey()
        await model.loadStoredKey()
        #expect(model.keyText == goodKey)
        #expect(key.storedReads == 1)
        // Prefilling never marks the key as working: Check Key still has to run.
        #expect(model.keyState == .idle)
        #expect(!model.keyConnected)
    }

    @Test func buttonLabels() async {
        let permissions = FakePermissionService()
        let model = makeModel(permissions: permissions)
        #expect(model.nextLabel == "Get Started")
        #expect(!model.canGoBack)
        await connect(model)
        model.select(.gemini)
        #expect(model.nextLabel == "Continue")
        model.select(.mac)
        #expect(model.nextLabel == "Skip for Now")
        permissions.granted = [.notifications]
        await model.refreshPermissions()
        #expect(model.nextLabel == "Continue")
        model.select(.done)
        #expect(model.nextLabel == "Open AI Agent")
        #expect(model.advance())
        #expect(model.step == .done)
        model.back()
        #expect(model.step == .shortcut)
    }

    // MARK: Mac permissions

    @Test func nothingIsRequestedUntilTheOwnerPressesTheButton() async {
        let permissions = FakePermissionService()
        let model = makeModel(permissions: permissions)
        await connect(model)
        model.select(.mac)
        await model.refreshPermissions()
        await model.ownerReturned()
        #expect(permissions.requested.isEmpty)

        model.requestPermission(.notifications)
        #expect(permissions.requested == [.notifications])
        #expect(model.state(of: .notifications) == .waiting)
        // A second press while waiting doesn't ask again.
        model.requestPermission(.notifications)
        #expect(permissions.requested == [.notifications])
    }

    @Test func waitingTurnsGrantedWhenMacOSReportsIt() async {
        let permissions = FakePermissionService()
        let model = makeModel(permissions: permissions)
        model.requestPermission(.accessibility)
        await model.refreshPermissions()
        #expect(model.state(of: .accessibility) == .waiting)
        permissions.granted = [.accessibility]
        await model.refreshPermissions()
        #expect(model.state(of: .accessibility) == .granted)
        #expect(model.grantedCount == 1)
    }

    @Test func comingBackWithoutGrantingGivesTheButtonBack() async {
        let permissions = FakePermissionService()
        let model = makeModel(permissions: permissions)
        model.requestPermission(.screenRecording)
        await model.ownerReturned()
        #expect(model.state(of: .screenRecording) == .notGranted)
    }

    @Test func alreadyGrantedPermissionsShowGranted() async {
        let permissions = FakePermissionService()
        permissions.granted = [.accessibility, .screenRecording]
        let model = makeModel(permissions: permissions)
        await model.refreshPermissions()
        #expect(model.state(of: .accessibility) == .granted)
        #expect(model.state(of: .notifications) == .notGranted)
        #expect(permissions.requested.isEmpty)
    }

    // MARK: Shortcut

    @Test func tryItListensForTheRealPanelHotkeyOnly() {
        #expect(OnboardingShortcut.panel.label == "⌘K")
        #expect(OnboardingShortcut.panel.caps == ["⌘", "K"])
        let k = UInt16(KeyCode.k.rawValue)
        #expect(OnboardingShortcut.matchesPanelHotkey(keyCode: k, modifiers: .command))
        #expect(OnboardingShortcut.matchesPanelHotkey(keyCode: k, modifiers: [.command, .shift]))
        #expect(OnboardingShortcut.matchesPanelHotkey(keyCode: k, modifiers: [.command, .option]))
        #expect(!OnboardingShortcut.matchesPanelHotkey(keyCode: k, modifiers: []))
        #expect(!OnboardingShortcut.matchesPanelHotkey(keyCode: k, modifiers: [.command, .control]))
        // The design's ⌥ Space is not the app's shortcut.
        #expect(!OnboardingShortcut.matchesPanelHotkey(keyCode: UInt16(KeyCode.space.rawValue), modifiers: .option))
        #expect(OnboardingCopy.shortcutPrompt(OnboardingShortcut.panel.label) == "Press ⌘K now to try it")
    }

    @Test func theShortcutCountsOnlyOnTheShortcutStep() async {
        let model = makeModel()
        model.shortcutPressed()
        #expect(!model.triedShortcut)
        await connect(model)
        model.select(.shortcut)
        model.shortcutPressed()
        #expect(model.triedShortcut)
    }

    // MARK: Folders and Ready (BACKEND.md R10)

    @Test func foldersAreShownHonestlyWhenTheBackendHasNoFolderList() async {
        let model = makeModel(folders: nil)
        await model.folders.reloadFolders()
        #expect(model.folders.folders.isEmpty)
        #expect(model.body(for: .folders) == OnboardingCopy.foldersBodyToday)
        #expect(!model.body(for: .folders).contains("off limits"))
        #expect(model.readyBody == "Gemini is connected and 0 of 3 Mac permissions are granted. Try one of these, or ask in your own words.")
    }

    @Test func readyCountsWhatTheStoreReports() async {
        let one = makeModel(folders: [FolderAccess(path: "~/Downloads", mode: .readOnly)])
        await one.folders.reloadFolders()
        #expect(one.readyBody == "Gemini is connected, 1 folder is allowed and 0 of 3 Mac permissions are granted. Try one of these, or ask in your own words.")
        #expect(one.body(for: .folders) == OnboardingCopy.foldersBody)

        let permissions = FakePermissionService()
        permissions.granted = [.accessibility, .notifications]
        let two = makeModel(permissions: permissions, folders: Array(RedesignFixtures.folders.prefix(2)))
        await two.folders.reloadFolders()
        await two.refreshPermissions()
        #expect(two.readyBody == "Gemini is connected, 2 folders are allowed and 2 of 3 Mac permissions are granted. Try one of these, or ask in your own words.")
    }

    @Test func setupNeverAddsAFolder() async {
        let backend = InMemoryPermissionBackend(folders: [])
        let model = OnboardingModel(keyService: FakeKeyService(), permissionService: FakePermissionService(),
                                    folders: PermissionStore(backend: backend))
        await connect(model)
        for step in OnboardingStep.allCases { model.select(step) }
        await model.folders.reloadFolders()
        #expect(backend.calls == ["loadFolders"])
        #expect(backend.folders.isEmpty)
    }

    // MARK: Live wiring

    @Test func theLiveModelHasNoFixtures() async {
        let model = OnboardingModel.live()
        #expect(model.capabilities == .live)
        #expect(!model.capabilities.receipts)
        #expect(model.shortcut == .panel)
        await model.folders.reloadFolders()
        #expect(model.folders.foldersState == .unavailable(LivePermissionBackend.unavailableMessage))
        #expect(model.step == .welcome)
        #expect(model.keyText.isEmpty)
    }

    @Test func previewServicesAreDebugOnlyAndNotUsedByTheLiveFactory() throws {
        let services = try onboardingCode("OnboardingServices.swift")
        #expect(!services.contains("Preview"))
        #expect(!services.contains("RedesignFixtures"))
        #expect(!services.contains("InMemory"))
        let previews = try onboardingSource("OnboardingPreviews.swift")
        #expect(previews.contains("#if os(macOS) && DEBUG"))
    }
}

// MARK: - Key path (C13)

private actor RequestCounter {
    var count = 0
    func bump() { count += 1 }
}

private struct StubLoader: HTTPDataLoading {
    let counter = RequestCounter()
    let status: Int
    let fail: Bool

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        await counter.bump()
        if fail { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(#"{"error":{"message":"API key not valid."}}"#.utf8), response)
    }
}

@Suite("T12 Onboarding key path")
@MainActor
struct OnboardingKeyPathTests {
    private func service(status: Int = 200, fail: Bool = false, keychain: InMemoryKeychain,
                         restarts: @escaping @MainActor () -> Void = {}) -> (LiveOnboardingKeyService, StubLoader) {
        let loader = StubLoader(status: status, fail: fail)
        let store = APIKeyStore(keychain: keychain)
        return (LiveOnboardingKeyService(store: store, verifier: APIKeyVerifier(loader: loader),
                                         restart: { restarts() }), loader)
    }

    @Test func aGoodKeyIsSavedAsTheAppsOneKeychainItem() async {
        let keychain = InMemoryKeychain()
        let (service, loader) = service(keychain: keychain)
        let result = await service.check(goodKey)
        #expect(result == .saved)
        #expect(await loader.counter.count == 1)
        #expect(keychain.itemCount == 1)
        let item = keychain.storedItems[0]
        #expect(item[kSecAttrService as String] as? String == "com.aiagent.credentials")
        #expect(item[kSecAttrAccount as String] as? String == "gemini-api-key")
        #expect(item[kSecValueData as String] as? Data == Data(goodKey.utf8))
    }

    @Test func checkingAgainReplacesTheSameItem() async {
        let keychain = InMemoryKeychain()
        let (service, _) = service(keychain: keychain)
        _ = await service.check(goodKey)
        _ = await service.check(goodKey + "B")
        #expect(keychain.itemCount == 1)
    }

    @Test func aRejectedKeyIsNeverSaved() async {
        let keychain = InMemoryKeychain()
        let (service, _) = service(status: 400, keychain: keychain)
        #expect(await service.check(goodKey) == .rejected)
        #expect(keychain.itemCount == 0)
        #expect(!keychain.calls.contains { $0.operation == .add || $0.operation == .update })
    }

    @Test func anUnreachableGoogleSavesNothingAndKeepsSetupLocked() async {
        let keychain = InMemoryKeychain()
        let (service, _) = service(fail: true, keychain: keychain)
        guard case .unreachable = await service.check(goodKey) else {
            Issue.record("expected .unreachable")
            return
        }
        #expect(keychain.itemCount == 0)
    }

    @Test func aMalformedKeyNeverReachesGoogle() async {
        let keychain = InMemoryKeychain()
        let (service, loader) = service(keychain: keychain)
        #expect(await service.check("short") == .invalid(APIKeyStore.validationMessage(for: "short")!))
        #expect(await loader.counter.count == 0)
        #expect(keychain.itemCount == 0)
    }

    @Test func aFailedKeychainWriteIsReported() async {
        let keychain = InMemoryKeychain()
        keychain.force(.update, status: errSecItemNotFound)
        keychain.force(.add, status: errSecAuthFailed)
        let (service, _) = service(keychain: keychain)
        #expect(await service.check(goodKey) == .saveFailed)
    }

    @Test func reconnectRestartsTheBackend() async {
        var restarts = 0
        let (service, _) = service(keychain: InMemoryKeychain(), restarts: { restarts += 1 })
        await service.reconnect()
        #expect(restarts == 1)
    }

    @Test func theKeyIsNeverLoggedOrStoredElsewhere() throws {
        for name in onboardingFiles {
            let source = try onboardingCode(name)
            #expect(!source.contains("UserDefaults"), "\(name)")
            #expect(!source.contains("SecItemAdd"), "\(name)")
            #expect(!source.contains("kSecClass"), "\(name)")
            #expect(!source.contains("print("), "\(name)")
            #expect(!source.contains("Logger("), "\(name)")
            #expect(!source.contains("@AppStorage"), "\(name)")
        }
        let services = try onboardingSource("OnboardingServices.swift")
        #expect(services.contains("APIKeyStore.validationMessage(for: key)"))
        #expect(services.contains("verifier.verify(key)"))
        #expect(services.contains("store.save(key)"))
        #expect(services.contains("appState.retryStartup()"))
    }
}

// MARK: - Shared rules

@Suite("T12 Onboarding shared rules")
@MainActor
struct OnboardingSharedRuleTests {
    @Test func backAndContinueAreEqualAndReturnDoesNothing() throws {
        let view = try onboardingSource("OnboardingView.swift")
        #expect(view.contains("EqualButtonRow("))
        #expect(view.contains("role: .deny, isEnabled: model.canGoBack"))
        for name in onboardingFiles {
            let source = try onboardingCode(name)
            #expect(!source.contains(".defaultAction"), "\(name)")
            #expect(!source.contains("keyboardShortcut(.return"), "\(name)")
            #expect(!source.contains(".onSubmit"), "\(name)")
        }
        // Esc goes Back (the row's deny item); Continue is never bound to a key.
        let back = EqualButtonRow.Item(id: "back", title: "Back", role: .deny) {}
        let next = EqualButtonRow.Item(id: "next", title: "Continue") {}
        #expect(EqualButtonRow.keyBinding(for: back, in: [back, next], escapeTriggersDeny: true) == .cancelAction)
        #expect(EqualButtonRow.keyBinding(for: next, in: [back, next], escapeTriggersDeny: true) == nil)
    }

    @Test func theAsksDemoCanNeverAnswerOrTakeEsc() throws {
        let view = try onboardingSource("OnboardingView.swift")
        #expect(view.contains(".allowsHitTesting(false)"))
        #expect(view.contains("allowsKeyboardActivation: false, escapeTriggersDeny: false"))
        // Always Allow only where the example request offers it (C17).
        for risk in Risk.allCases {
            let request = OnboardingAsksDemo.request(for: risk)
            let titles = OnboardingAsksDemo.decisions(for: request).map(\.title)
            #expect(titles.contains("Always Allow") == request.offersAlways)
            #expect(titles.prefix(2) == ["Deny", "Allow Once"])
            for item in OnboardingAsksDemo.decisions(for: request) {
                #expect(EqualButtonRow.keyBinding(for: item, in: OnboardingAsksDemo.decisions(for: request),
                                                  escapeTriggersDeny: false) == nil)
            }
        }
        // High risk asks for owner auth in the example too.
        #expect(OnboardingAsksDemo.request(for: .high).requiresOwnerAuth)
        #expect(OnboardingAsksDemo.request(for: .high).deadline == nil)
    }

    @Test func riskIsColourLabelAndIcon() {
        #expect(Risk.allCases.map(SetupRiskRow.label(for:)) == ["LOW", "MEDIUM", "HIGH"])
        #expect(Risk.allCases.map { SetupRiskRow.icon(for: $0) } == [.shield, .warn, .fp])
        #expect(SetupRiskRow.text(for: .high) == "Trash, sudo, payments, System Settings. Always asks, with Touch ID.")
    }

    @Test func copyKeepsTheRepoPromises() {
        // C9: no "any time" undo; R5: the receipt row shows only when the backend has receipts.
        #expect(!OnboardingCopy.welcomeReceiptText.contains("any time"))
        #expect(!OnboardingCapabilities.live.receipts)  // tests run without a backend
        // C21: screenshots go to Gemini; the design's "never stored" is not claimed.
        #expect(!MacPermission.screenRecording.why.contains("never stored"))
        #expect(MacPermission.allCases.map(\.name) == ["Accessibility", "Screen Recording", "Notifications"])
    }

    @Test func stubsNameTheirBackendItems() throws {
        let model = try onboardingSource("OnboardingModel.swift")
        #expect(model.contains("STUB(T12): folder access has no IPC yet — BACKEND.md R10"))
        // R5 is live: the receipt row follows the backend's `task.receipt` (ReceiptFeatures).
        #expect(!model.contains("BACKEND.md R5"))
        #expect(model.contains("ReceiptFeatures.taskReceipt()"))
    }
}
#endif
