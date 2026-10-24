#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

// Renders Settings 1a (T11) for visual review into handoff/diff/11/app-<state>.png
// (set AIAGENT_UI_RENDER_DIFF=1; otherwise into a temp folder).
// Rendered off screen only (Ruling 46): never ordered in, transparent, click-through,
// no shadow, never key, and always closed.

@MainActor
private func renderPNG<V: View>(_ root: V, size: CGSize, dark: Bool = false) async throws -> Data {
    let view = NSHostingView(rootView: root
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light))
    view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.hasShadow = false
    window.collectionBehavior = [.transient, .ignoresCycle]
    defer { window.orderOut(nil); window.close() }
    window.contentView = view
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

/// `handoff/diff/11/` when AIAGENT_UI_RENDER_DIFF=1 (the visual check), otherwise a temp folder
/// so a normal `swift test` never changes tracked files.
private let diffDirectory: URL = {
    guard ProcessInfo.processInfo.environment["AIAGENT_UI_RENDER_DIFF"] == "1" else {
        return FileManager.default.temporaryDirectory.appendingPathComponent("ai-agent-settings-diff", isDirectory: true)
    }
    var url = URL(fileURLWithPath: #filePath)   // ui/Tests/AIAgentUITests/<file>
    for _ in 0..<4 { url.deleteLastPathComponent() }   // → repo
    return url.appendingPathComponent("handoff/diff/11", isDirectory: true)
}()

@MainActor
private func write(_ data: Data, _ name: String) throws {
    try FileManager.default.createDirectory(at: diffDirectory, withIntermediateDirectories: true)
    try data.write(to: diffDirectory.appendingPathComponent("app-\(name).png"))
}

@MainActor
private final class ApprovingAuthenticator: ApprovalOwnerAuthenticating {
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func cancel() {}
}

@MainActor
private func window(_ pane: SettingsPane, store: PermissionStore, capabilities: SettingsCapabilities = .inMemory,
                    deepLink: SettingsDeepLink? = nil) -> SettingsWindowView {
    SettingsWindowView(
        appState: .shared,
        permissions: store,
        toolModel: ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: ApprovingAuthenticator())),
        capabilities: capabilities,
        deepLink: .constant(deepLink),
        initialPane: pane
    )
}

@MainActor
private func loadedStore() async -> PermissionStore {
    let store = RedesignFixtures.permissionStore()
    await store.refresh()
    return store
}

@MainActor
private final class EmptyShell: ShellAllowListing {
    func shellAllowList() async throws -> [String] { ["git status --short", "swift test"] }
    func shellAllowRemove(_ command: String) async throws {}
}

@MainActor
private func liveStore() async -> PermissionStore {
    let store = PermissionStore(backend: LivePermissionBackend(shell: EmptyShell()))
    await store.refresh()
    return store
}

private let windowSize = CGSize(width: 980, height: 660)

@Test @MainActor
func renderSettingsForReview() async throws {
    // The panel overlay entry point still renders (live store, General pane).
    let inline = InlineSettingsView(appState: .shared, isPresented: .constant(true))
    let inlineData = try await renderPNG(inline, size: CGSize(width: 400, height: 600))
    try inlineData.write(to: URL(fileURLWithPath: "/tmp/ai-agent-settings-light.png"))
    try write(inlineData, "inline-compact")

    let store = await loadedStore()
    try write(try await renderPNG(window(.toolPermissions, store: store), size: windowSize), "tool-permissions")
    try write(try await renderPNG(window(.toolPermissions, store: store), size: windowSize, dark: true), "tool-permissions-dark")
    try write(try await renderPNG(window(.withoutAsking, store: store), size: windowSize), "without-asking")
    try write(try await renderPNG(window(.folders, store: store), size: windowSize), "folders")
    try write(try await renderPNG(window(.privacy, store: store), size: windowSize), "privacy")
    try write(try await renderPNG(window(.general, store: store), size: windowSize), "general")
    // The Model pane is not rendered here: it reads the API key from the Keychain on appear,
    // and tests must not touch production Keychain entries.

    let live = await liveStore()
    try write(try await renderPNG(window(.toolPermissions, store: live, capabilities: .live), size: windowSize), "live-tool-permissions")
    try write(try await renderPNG(window(.withoutAsking, store: live, capabilities: .live), size: windowSize), "live-without-asking")
    try write(try await renderPNG(window(.folders, store: live, capabilities: .live), size: windowSize), "live-folders")

    let editing = ScrollView {
        WithoutAskingPane(store: store, capabilities: .inMemory, actions: .preview,
                          now: RedesignFixtures.today(12, 0), calendar: RedesignFixtures.calendar,
                          editing: RedesignFixtures.alwaysAllowRules[1].id)
            .frame(maxWidth: 620)
            .padding(EdgeInsets(top: 18, leading: 26, bottom: 30, trailing: 26))
    }
    .background(Theme.panelBackground)
    try write(try await renderPNG(editing, size: CGSize(width: 760, height: 660)), "without-asking-editing")

    let link = window(.general, store: store, deepLink: .rule(RedesignFixtures.alwaysAllowRules[1].id))
    try write(try await renderPNG(link, size: windowSize), "deep-link-rule")

    let sheet = window(.toolPermissions, store: store)
        .redesignSheet(isPresented: true) {
            Sheet(
                icon: .fp, tone: Theme.danger, title: "Touch ID Required",
                body: "Change “Commands with sudo” in Shell from Never to Ask First. AI Agent will still ask with Touch ID each time.",
                footnote: "Or press Touch ID on your keyboard",
                cancel: .init("Cancel") {}, confirm: .init("Use Touch ID", icon: .fp) {})
        }
    try write(try await renderPNG(sheet, size: windowSize), "touch-id-sheet")
}
#endif
