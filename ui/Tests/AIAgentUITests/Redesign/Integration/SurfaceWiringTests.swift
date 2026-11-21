import AppKit
import Foundation
import Testing
@testable import AIAgentApp

/// T13: the smaller wiring rows (window buttons, ⌘⌥N, composer focus, terminal stream,
/// the viewer's prompt path, receipts) and the stub inventory.
@Suite("T13 · Surface wiring")
@MainActor
struct SurfaceWiringTests {

    // MARK: Window buttons (T02 Q2)

    @Test func trafficLightsSitCentredInTheFiftyTwoPointHeader() {
        let container = TrafficLightLayout.containerFrame(
            windowSize: CGSize(width: 400, height: 600), current: CGRect(x: 0, y: 572, width: 400, height: 28))
        #expect(container == CGRect(x: 0, y: 548, width: 400, height: 52))
        let button = CGSize(width: 14, height: 16)
        for index in 0..<3 {
            let origin = TrafficLightLayout.buttonOrigin(index: index, buttonSize: button, containerHeight: 52)
            #expect(origin.x == 14 + CGFloat(index) * 20)
            #expect(origin.y == 18)            // centre at 26 pt from the top of the header
        }
        // The last button ends inside the header's 56 pt reserve (14 inset + 56 = 70).
        #expect(TrafficLightLayout.buttonOrigin(index: 2, buttonSize: button, containerHeight: 52).x + button.width <= 70)
    }

    @Test func thePanelExposesItsWindowForTheNotesDrawer() throws {
        let notes = try IntegrationSource.read("Window/NotesPanelController.swift")
        #expect(notes.contains("FloatingPanelController.shared.window"))
        #expect(!notes.contains("$0 is FloatingPanel && $0.isVisible"))
    }

    // MARK: ⌘⌥N (T08 Q1)

    @Test func commandOptionNTogglesTheNotesDrawer() {
        let n = UInt16(KeyCode.n.rawValue)
        #expect(AppDelegate.isNotesShortcut(keyCode: n, modifiers: [.command, .option]))
        #expect(!AppDelegate.isNotesShortcut(keyCode: n, modifiers: [.command, .shift]))
        #expect(!AppDelegate.isNotesShortcut(keyCode: n, modifiers: [.command, .option, .shift]))
        #expect(!AppDelegate.isNotesShortcut(keyCode: UInt16(KeyCode.k.rawValue), modifiers: [.command, .option]))
    }

    // MARK: Composer focus (T08 Q5)

    @Test func aFocusRequestCarriesTheCaretAndIsNewEachTime() {
        let chat = ChatState.shared
        let text = chat.currentInput
        chat.requestComposerFocus(caretUTF16Offset: 12)
        let first = chat.composerFocusRequest
        #expect(first?.caretUTF16Offset == 12)
        chat.requestComposerFocus(caretUTF16Offset: 12)
        #expect(chat.composerFocusRequest != first)        // same caret, still a new request
        #expect(chat.currentInput == text)                  // focus only: the text is untouched
    }

    @Test func theComposerReadsTheRequest() throws {
        let input = try IntegrationSource.read("Views/MainInputAreaView.swift")
        #expect(input.contains("externalFocusRequest: chatState.composerFocusRequest"))
        let field = try IntegrationSource.read("Views/Composer/ComposerTextView.swift")
        #expect(field.contains("let caret = caretUTF16Offset"))
        #expect(!FileManager.default.fileExists(
            atPath: IntegrationSource.uiRoot.appendingPathComponent("Views/Notes/NotesComposerFocus.swift").path))
    }

    // MARK: Terminal (T06)

    @Test func theTerminalTabHearsStreamingOutputWithTheDrawerClosed() {
        let state = ShellState()
        state.isDrawerOpen = false
        state.addOutputObserver()
        #expect(state.outputObservers == 1)
        state.removeOutputObserver()
        state.removeOutputObserver()
        #expect(state.outputObservers == 0)
    }

    @Test func aRunningCommandShowsTheFolderShellRunNamed() {
        let state = ShellState()
        state.runStarted(runId: "run-1", sessionId: "s", command: "make", cwd: "/Users/me/Code/app")
        let running = TerminalCommandItem(run: state.runs[0])
        #expect(running.cwd == "/Users/me/Code/app")
        // A relative or empty folder is never shown.
        state.runStarted(runId: "run-2", sessionId: "s", command: "ls", cwd: "relative/path")
        #expect(TerminalCommandItem(run: state.runs[1]).cwd.isEmpty)
        // Once it ends, the folder is shell.done's (also what Open in Terminal uses, C23).
        state.runFinished(runId: "run-1", exitCode: 0, durationMs: 10, cwd: "/Users/me/Code/app/build")
        #expect(TerminalCommandItem(run: state.runs[0]).cwd == "/Users/me/Code/app/build")
        state.runFinished(runId: "run-2", exitCode: 0, durationMs: 10, cwd: "")
        #expect(TerminalCommandItem(run: state.runs[1]).cwd.isEmpty)
    }

    @Test func theDrawerOpensTheTerminalTab() throws {
        let content = try IntegrationSource.read("Views/MainContentAreaView.swift")
        #expect(content.contains(".environment(\\.openTerminalPanel, { AppNavigation.shared.openFullWindow(tab: .terminal) })"))
    }

    // The composer's quick action and /terminal, and the palette's row, promise "Live commands
    // and history". Setting the drawer flag shows nothing until the shell has activity (the
    // drawer renders only then), so every one of them must open the full window's Terminal tab.
    @Test func everyOpenTerminalPanelActionOpensTheTerminalTab() throws {
        for file in ["Views/MainInputAreaView.swift", "Views/Palette/PaletteLiveHost.swift"] {
            let source = try IntegrationSource.read(file)
            #expect(source.contains("openTerminal: { AppNavigation.shared.openFullWindow(tab: .terminal) }"), "\(file)")
            #expect(!source.contains("isDrawerOpen = true"), "\(file)")
        }
    }

    // The menus show ⌘J for Open Terminal Panel, so ⌘J must really be bound (exactly ⌘J).
    @Test func commandJIsTheTerminalShortcut() {
        let j = UInt16(KeyCode.j.rawValue)
        #expect(AppDelegate.isTerminalShortcut(keyCode: j, modifiers: [.command]))
        #expect(!AppDelegate.isTerminalShortcut(keyCode: j, modifiers: [.command, .shift]))
        #expect(!AppDelegate.isTerminalShortcut(keyCode: j, modifiers: [.command, .option]))
        #expect(!AppDelegate.isTerminalShortcut(keyCode: j, modifiers: []))
        #expect(!AppDelegate.isTerminalShortcut(keyCode: UInt16(KeyCode.k.rawValue), modifiers: [.command]))
    }

    // MARK: Document viewer prompt (T09 Q1)

    @Test func theViewerSendsThroughTheSamePromptPath() throws {
        let state = try IntegrationSource.read("State/AppState.swift")
        #expect(state.contains("await submitPrompt(currentInput, inputPaths: droppedFilePaths, fromComposer: true)"))
        #expect(state.contains("return await submitPrompt(text, inputPaths: paths, fromComposer: false)"))
        // Only the composer's own send clears or refills the composer.
        #expect(state.contains("if fromComposer, currentInput == prompt { currentInput = \"\" }"))
        #expect(state.contains("if fromComposer, currentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {"))
        let session = try IntegrationSource.read("Views/DocumentViewer/DocumentChatSession.swift")
        #expect(session.contains("appState.sendPrompt(\n            text: prompt,"))
        // The viewer's text still comes only from T09's delimited composer (C30).
        #expect(session.contains("DocPrompt.compose(question: trimmed, quote: quote,"))
    }

    // MARK: Receipts (T10)

    @Test func aFinishedTaskEndsItsRunWithItsReceipt() {
        let center = ReceiptCenter()
        let run = UUID()
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        center.noteTaskStarted(taskID: receipt.id, runRowID: run)
        RunEventRouter(registry: IntegrationFixtures.registry(), plans: PlanReviewCoordinator(), receipts: center)
            .handle(.finished(receipt))
        #expect(center.receipt(forRun: run) == receipt)
        #expect(center.receipt(forRun: UUID()) == nil)
        #expect(center.receipt(forRun: nil) == nil)
    }

    @Test func receiptActionsUseTheAppsPathsAndNeverStartARun() {
        let center = ReceiptCenter()
        let receipt = RedesignFixtures.tidyDownloadsReceipt(.failed)
        let panel = center.actions(for: receipt, placement: .timelineEnd)
        #expect(panel.openWindow != nil)
        #expect(panel.openInTerminal != nil)
        #expect(panel.shareExport != nil)
        #expect(panel.selectWindowTab == nil)
        let window = center.actions(for: receipt, placement: .window)
        #expect(window.openWindow == nil)
        #expect(window.selectWindowTab != nil)
        #expect(window.selectHistoryItem != nil)      // opens that task's receipt (`task.receipt`)
    }

    @Test func exportsGoThroughASavePanel() throws {
        let center = try IntegrationSource.read("Navigation/ReceiptCenter.swift")
        #expect(center.contains("NSSavePanel()"))
        #expect(!center.contains("documentDirectory"))
        #expect(!center.contains("\"~/Documents\""))
        // Undo stays the backend's (C9).
        #expect(center.contains("Journal(undoBackend: LiveUndoBackend("))
        let app = try IntegrationSource.read("State/AppState.swift")
        #expect(app.contains("ipcClient.supportsReceiptUndo ? ipcClient : nil"))
    }

    // MARK: Settings (T11)

    @Test func settingsUsesTheInlineHostAndTheOldTabsAreGone() throws {
        let app = try IntegrationSource.read("App/AIAgentUIApp.swift")
        #expect(app.range(of: #"(?m)^\s*Settings\s*\{"#, options: .regularExpression) == nil)
        #expect(!app.contains("struct SettingsSceneView"))
        let panel = try IntegrationSource.read("Views/MainPanelView.swift")
        #expect(panel.contains("InlineSettingsView("))
        #expect(panel.contains("deepLink: $navigation.inlineSettingsDeepLink"))
        for old in ["struct SettingsView", "struct GeneralSettingsView", "struct ConnectionSettingsView",
                    "struct AppearanceSettingsView", "private enum LaunchAtLoginController"] {
            #expect(!app.contains(old), "\(old)")
        }
        let general = try IntegrationSource.read("Views/Settings/GeneralSettingsPane.swift")
        #expect(!general.contains("enum LoginItemSetting"))
        #expect(general.contains("LaunchAtLoginController.setEnabled(enabled)"))
        // Setup still uses the live permissions store.
        let delegate = try IntegrationSource.read("App/AppDelegate.swift")
        #expect(delegate.contains("model: .live(appState: appState, folders: AppSettingsStores.shared.permissions)"))
        #expect(app.contains("LivePermissionBackend(shell: appState.shellAllowListService)"))
    }

    // MARK: Stubs

    /// Every remaining stub waits on the backend and names its BACKEND.md item.
    @Test func everyRemainingStubIsBackendBlocked() throws {
        var offenders: [String] = []
        for path in IntegrationSource.allSwiftFiles() {
            let lines = try IntegrationSource.read(path).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("STUB(") {
                // The R-item may sit on the stub's own line or the comment line after it.
                let window = ([line] + lines.dropFirst(index + 1).prefix(1)).joined(separator: " ")
                if window.range(of: #"R\d+"#, options: .regularExpression) == nil {
                    offenders.append("\(path):\(index + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "stubs with no BACKEND R-item: \(offenders)")
    }
}
