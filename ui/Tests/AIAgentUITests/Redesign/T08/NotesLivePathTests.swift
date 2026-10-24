import Foundation
import Testing
@testable import AIAgentApp

/// The live drawer reads `AppState.notes` only, keeps the old features wired to
/// the existing IPC, and shows stubs as absent rather than faked.
@Suite("T08 live path")
struct NotesLivePathTests {
    static let uiRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // T08
        .deletingLastPathComponent()   // Redesign
        .deletingLastPathComponent()   // AIAgentUITests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ui
        .appendingPathComponent("AIAgentUI")

    static let livePaths = [
        "Views/NotesPanelView.swift",
        "Views/Notes/NotesDrawerView.swift",
        "Views/Notes/NotesDrawerModel.swift",
        "Views/Notes/NotesDrawerStyle.swift",
        "Views/Notes/NoteBlockViews.swift",
        "Views/Notes/NoteSheets.swift",
        "Views/Notes/NotesDrawerHandle.swift",
        "Views/Components/FlashcardView.swift",
        "Window/NotesPanelController.swift",
    ]

    static func source(_ path: String) throws -> String {
        try String(contentsOf: uiRoot.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func noFixtureIsReachableFromTheLiveDrawer() throws {
        for path in Self.livePaths {
            let text = try Self.source(path)
            #expect(!text.contains("#if DEBUG"), "\(path) has DEBUG-only code; fixtures belong in NotesPreviews.swift")
            for name in ["RedesignFixtures", "NotesPreviewData", "NotesDrawerPreview", "InMemory"] {
                #expect(!text.contains(name), "\(path) references \(name)")
            }
        }
        let previews = try Self.source("Views/Notes/NotesPreviews.swift")
        #expect(previews.hasPrefix("//") && previews.contains("\n#if DEBUG\n") && previews.hasSuffix("#endif\n"))
    }

    @Test func everyOldFeatureStaysWiredToTheExistingIPC() throws {
        let live = try Self.source("Views/NotesPanelView.swift")
        for call in ["appState.loadNotes()", "appState.createNote(", "appState.updateNote(noteId: note.id, isPinned:",
                     "appState.updateNote(noteId: noteId, content:", "appState.deleteNote(", "appState.fetchNoteVersions(",
                     "NSSavePanel()", "onChange(of: appState.notes)",
                     "onChange(of: appState.activeSessionId)"] {
            #expect(live.contains(call), "NotesPanelView lost \(call)")
        }
    }

    /// C29: Ask fills the composer and never sends. No notes file may send a prompt.
    @Test func askNeverSendsAPrompt() throws {
        for path in Self.livePaths + ["Views/Notes/NotesPreviews.swift"] {
            let text = try Self.source(path)
            for sender in ["sendPrompt", "submitPlanClarificationResponse", "ipcClient.send(", ".send(prompt:"] {
                #expect(!text.contains(sender), "\(path) contains \(sender)")
            }
        }
        let live = try Self.source("Views/NotesPanelView.swift")
        #expect(live.contains("NoteAskPrompt.composerDraft(existing: appState.currentInput"))
        #expect(live.contains("appState.currentInput = draft.text"))
        // T13 (T08 Q5): focus goes through ChatState's request, read by the composer; the
        // request carries a caret position only, never text.
        #expect(live.contains("ChatState.shared.requestComposerFocus(caretUTF16Offset: draft.caretUTF16Offset)"))
        #expect(!live.contains("NotesComposerFocus"))
        let chat = try Self.source("State/ChatState.swift")
        let request = try #require(chat.range(of: "struct ComposerFocusRequest"))
        #expect(!chat[request.lowerBound...].contains("String"))   // no text in the request
    }

    @Test func dragReorderIsAMarkedStubNotAFakeWrite() throws {
        let drawer = try Self.source("Views/Notes/NotesDrawerView.swift")
        #expect(drawer.contains("STUB(T08): drag to reorder or regroup"))
        #expect(!drawer.contains(".onDrag"))
        #expect(!drawer.contains(".onMove"))
        let live = try Self.source("Views/NotesPanelView.swift")
        #expect(!live.contains("tab_order"))
    }

    @MainActor @Test func stubbedActionsDefaultToHidden() {
        let actions = NotesDrawerActions()
        let note = RedesignFixtures.notes[0]
        #expect(actions.sourceLabel(note) == nil)   // no From link without real data
        #expect(actions.setPinned == nil)
        #expect(actions.ask == nil)
        #expect(actions.askUnavailableReason == nil)
    }

    @Test func liveMappingNeverInventsGroupsOrSources() {
        let note = Note(id: "x", title: "T", content: "<!-- note-type:timeline -->\n- Oct 30: Due",
                        workspaceKind: "tab", isDefaultTab: false, tabOrder: 0, isPinned: false,
                        source: "agent", createdAt: Date(), updatedAt: Date())
        let item = NoteItemMapper.item(from: note)
        #expect(item.group == NoteItemMapper.liveGroup)
        #expect(item.fromTaskID == nil)
    }
}
