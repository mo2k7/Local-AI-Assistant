import Foundation
import Testing
@testable import AIAgentApp

/// Owner authenticator double: answers with `result`, counts prompts, never touches LAContext.
@MainActor
final class T11FakeAuthenticator: ApprovalOwnerAuthenticating {
    var result: Bool
    private(set) var prompts: [String] = []

    init(result: Bool) { self.result = result }

    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        prompts.append(reason)
        completion(result)
    }

    func cancel() {}
}

@MainActor
final class T11FakeShell: ShellAllowListing {
    var commands: [String]
    private(set) var removed: [String] = []

    init(_ commands: [String] = []) { self.commands = commands }

    func shellAllowList() async throws -> [String] { commands }

    func shellAllowRemove(_ command: String) async throws {
        removed.append(command)
        commands.removeAll { $0 == command }
    }
}

@Suite("T11 Tool Permissions rules")
@MainActor
struct ToolPermissionsModelTests {
    private func make(auth: Bool = true, levels: [ToolAction.ID: PermissionLevel]? = nil) async
        -> (ToolPermissionsModel, InMemoryPermissionBackend, T11FakeAuthenticator) {
        let backend = RedesignFixtures.permissionBackend()
        if let levels { backend.levels = levels }
        let store = PermissionStore(backend: backend, homeDirectory: URL(fileURLWithPath: "/Users/mo"))
        await store.refresh()
        let authenticator = T11FakeAuthenticator(result: auth)
        let model = ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: authenticator))
        return (model, backend, authenticator)
    }

    private func action(_ id: String) -> ToolAction { ToolActionCatalog.action(id: id)! }

    private func setLevelCalls(_ backend: InMemoryPermissionBackend) -> [String] {
        backend.calls.filter { $0.hasPrefix("setLevel") }
    }

    // MARK: High risk and floor (C14)

    @Test func highRiskIsNeverOfferedAllow() async {
        let (model, backend, auth) = await make()
        for item in ToolActionCatalog.all where item.isHighRisk {
            #expect(!model.isOffered(.allow, for: item))
            #expect(model.disabledReason(.allow, for: item) == "High-risk actions always ask with Touch ID")
        }
        #expect(await model.choose(.allow, for: action("shell.sudo")) == .blocked)
        #expect(setLevelCalls(backend).isEmpty)
        #expect(auth.prompts.isEmpty)
        #expect(model.pendingAuth == nil)
    }

    @Test func nothingIsOfferedAboveTheBackendFloor() async {
        let (model, backend, _) = await make()
        // files.change always has a host card: Allow isn't offered.
        #expect(!model.isOffered(.allow, for: action("files.change")))
        #expect(await model.choose(.allow, for: action("files.change")) == .blocked)
        // files.perm is locked at Never (trash-only invariant).
        #expect(!model.isOffered(.askFirst, for: action("files.perm")))
        #expect(model.isOffered(.never, for: action("files.perm")))
        #expect(setLevelCalls(backend).isEmpty)
    }

    @Test func floorTableCoversTheWholeCatalogueAndHighRiskStaysAtAskFirstOrBelow() {
        for item in ToolActionCatalog.all {
            #expect(ToolPermissionsModel.backendFloor[item.id] != nil, "missing floor for \(item.id)")
            if item.isHighRisk {
                #expect(ToolPermissionsModel.maxLevel(for: item) != .allow)
            }
        }
    }

    // MARK: Tightening is instant

    @Test func tighteningAppliesAtOnceWithoutTouchID() async {
        let (model, backend, auth) = await make()
        let outcome = await model.choose(.never, for: action("shell.in"))
        #expect(outcome == .applied)
        #expect(model.pendingAuth == nil)
        #expect(auth.prompts.isEmpty)
        #expect(setLevelCalls(backend) == ["setLevel shell.in never auth=false"])
        #expect(model.level(for: action("shell.in")) == .never)
    }

    // MARK: Loosening goes through the Touch ID sheet, then owner auth

    @Test func looseningRaisesTheSheetAndChangesNothingYet() async {
        var levels = RedesignFixtures.defaultLevels
        levels["shell.sudo"] = .never
        let (model, backend, auth) = await make(levels: levels)
        let outcome = await model.choose(.askFirst, for: action("shell.sudo"))
        #expect(outcome == .needsTouchID)
        #expect(model.pendingAuth == .level("shell.sudo", from: .never, to: .askFirst))
        #expect(auth.prompts.isEmpty)
        #expect(setLevelCalls(backend).isEmpty)
        #expect(model.level(for: action("shell.sudo")) == .never)
        #expect(model.sheetBody(for: model.pendingAuth!)
                == "Change “Commands with sudo” in Shell from Never to Ask First. AI Agent will still ask with Touch ID each time.")
    }

    @Test func failedOwnerAuthChangesNothing() async {
        var levels = RedesignFixtures.defaultLevels
        levels["shell.sudo"] = .never
        let (model, backend, auth) = await make(auth: false, levels: levels)
        _ = await model.choose(.askFirst, for: action("shell.sudo"))
        #expect(await model.confirmPendingAuth() == .notAuthenticated)
        #expect(auth.prompts == [ToolPermissionsModel.authReason])
        #expect(setLevelCalls(backend).isEmpty)
        #expect(model.level(for: action("shell.sudo")) == .never)
        #expect(model.pendingAuth == nil)
    }

    @Test func successfulOwnerAuthLoosensWithTheFlag() async {
        var levels = RedesignFixtures.defaultLevels
        levels["shell.sudo"] = .never
        let (model, backend, auth) = await make(levels: levels)
        _ = await model.choose(.askFirst, for: action("shell.sudo"))
        #expect(await model.confirmPendingAuth() == .applied)
        #expect(auth.prompts.count == 1)
        #expect(setLevelCalls(backend) == ["setLevel shell.sudo askFirst auth=true"])
        #expect(model.level(for: action("shell.sudo")) == .askFirst)
    }

    @Test func cancellingTheSheetDropsThePendingChange() async {
        var levels = RedesignFixtures.defaultLevels
        levels["notes.del"] = .never
        let (model, backend, auth) = await make(levels: levels)
        #expect(await model.choose(.askFirst, for: action("notes.del")) == .needsTouchID)
        model.cancelPendingAuth()
        #expect(model.pendingAuth == nil)
        #expect(await model.confirmPendingAuth() == .unchanged)
        #expect(auth.prompts.isEmpty)
        #expect(setLevelCalls(backend).isEmpty)
    }

    // MARK: Reset per tool

    @Test func resetShowsOnlyWhenChangedAndTighteningResetIsInstant() async {
        let (model, backend, auth) = await make()
        #expect(!model.isChanged(.notes))
        #expect(await model.requestReset(.notes) == .unchanged)

        // notes.del default Ask First; Allow (looser) → reset tightens: no Touch ID.
        var levels = RedesignFixtures.defaultLevels
        levels["notes.del"] = .allow
        let (changed, changedBackend, changedAuth) = await make(levels: levels)
        #expect(changed.isChanged(.notes))
        #expect(!changed.resetLoosens(.notes))
        #expect(await changed.requestReset(.notes) == .applied)
        #expect(changedAuth.prompts.isEmpty)
        #expect(setLevelCalls(changedBackend) == ["setLevel notes.del askFirst auth=false"])
        #expect(!changed.isChanged(.notes))
        _ = (backend, auth)
    }

    @Test func resetThatLoosensNeedsTouchID() async {
        var levels = RedesignFixtures.defaultLevels
        levels["shell.sudo"] = .never
        let (model, backend, auth) = await make(levels: levels)
        #expect(model.resetLoosens(.shell))
        #expect(await model.requestReset(.shell) == .needsTouchID)
        #expect(model.pendingAuth == .reset(.shell))
        #expect(setLevelCalls(backend).isEmpty)
        #expect(await model.confirmPendingAuth() == .applied)
        #expect(auth.prompts.count == 1)
        #expect(setLevelCalls(backend) == ["setLevel shell.sudo askFirst auth=true"])
    }

    // MARK: Risk is colour + label + icon

    @Test func highRiskRowsCarryALabelAndAnIcon() async {
        let (model, _, _) = await make()
        #expect(model.badge(for: action("files.perm")) == .highRisk)       // Never
        #expect(model.badge(for: action("files.trash")) == .touchID)       // Ask First
        #expect(model.badge(for: action("files.read")) == nil)
        #expect(SettingsRiskBadge.highRisk.icon == .shield)
        #expect(SettingsRiskBadge.touchID.icon == .fp)
    }

    // MARK: Live: honest unavailable state (BACKEND.md R2)

    @Test func liveBackendShowsTheCatalogueAsUnavailable() async {
        let store = PermissionStore(backend: LivePermissionBackend(shell: T11FakeShell()))
        await store.refresh()
        let auth = T11FakeAuthenticator(result: true)
        let model = ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: auth))
        #expect(!model.isAvailable)
        #expect(model.unavailableMessage == ToolPermissionsModel.unavailableText)
        #expect(model.tools == Tool.allCases)
        #expect(ToolActionCatalog.all.allSatisfy { model.level(for: $0) == nil })   // no fake levels
        #expect(await model.choose(.never, for: action("shell.in")) == .blocked)
        #expect(await model.requestReset(.shell) == .unchanged)
        #expect(auth.prompts.isEmpty)
    }
}
