import Foundation
import Testing
@testable import AIAgentApp

#if os(macOS)
/// Search, grouping and keys, against the prototype's demo data (reference/Palette.logic.md).
@Suite("T03 palette model")
@MainActor
struct PaletteModelTests {
    let idle = PaletteFixtures.catalog(busy: false)
    let busy = PaletteFixtures.catalog(busy: true)

    func kinds(_ groups: [PaletteGroup]) -> [PaletteGroupKind] { groups.map(\.kind) }

    // MARK: Grouping

    @Test func beforeTypingShowsScreenPinnedTasksFiles() {
        let model = PaletteModel(isOpen: true)
        #expect(kinds(model.groups(in: idle)) == [.screen, .pinned, .tasks, .files])
        #expect(model.groups(in: idle).first?.note == "Safari · Finder")
    }

    @Test func whileRunningCurrentTaskComesFirst() {
        let model = PaletteModel(isOpen: true)
        let groups = model.groups(in: busy)
        #expect(kinds(groups) == [.run, .screen, .pinned, .tasks, .files])
        #expect(groups.first?.label == "Current Task")
        #expect(groups.first?.note == "Clean up Downloads · 7.2s")
        #expect(groups.first?.items.map(\.title) == ["Stop Task", "Pause After This Step", "Send a Correction…"])
    }

    @Test func typingACommandPutsTheBestGroupFirstAndAskLast() {
        let model = PaletteModel(isOpen: true, query: "deep")
        let groups = model.groups(in: idle)
        #expect(groups.first?.kind == .pinned)
        #expect(groups.first?.items.first?.title == "Deep Think")
        #expect(groups.last?.kind == .ask)
        #expect(groups.last?.label == "Ask the Agent")
        #expect(groups.last?.items.first?.title == "“deep”")
    }

    @Test func exactMultiwordCommandRunsTheCommandAndLeavesAskAvailable() {
        let model = PaletteModel(isOpen: true, query: "  open   TERMINAL panel ")
        #expect(model.currentItem(in: idle)?.title == "Open Terminal Panel")
        #expect(model.groups(in: idle).last?.kind == .ask)
        model.handle(.enter, in: idle)
        #expect(model.toast?.text == "Terminal panel opened")
    }

    @Test func typingAPreviousPromptStillOffersAskFirst() {
        let model = PaletteModel(isOpen: true, query: "Clean up Downloads")
        #expect(model.groups(in: idle).first?.kind == .ask)
        #expect(model.flatItems(in: idle).contains { $0.title == "Clean up Downloads" })
    }

    @Test func typingASentencePutsAskTheAgentOnTop() {
        let model = PaletteModel(isOpen: true, query: "find my tax return from last year")
        let groups = model.groups(in: idle)
        #expect(groups.first?.kind == .ask)
        #expect(groups.first?.items.first?.subtitle == "New task · Direct")
        // "tax" still finds the file at half weight.
        #expect(groups.contains { $0.items.contains { $0.title == "tax-2025-final.pdf" } })
    }

    @Test func whileRunningASentenceBecomesACorrectionInThePrototype() {
        let model = PaletteModel(isOpen: true, query: "skip the installers please")
        let ask = model.groups(in: busy).first
        #expect(ask?.kind == .ask)
        #expect(ask?.items.first?.subtitle == "Send as a correction to the current task")
        #expect(model.placeholder(in: busy) == "Search, or type a correction…")
        #expect(model.placeholder(in: idle) == "Search actions, tasks and files, or ask…")
    }

    @Test func noMatchSaysSo() {
        let model = PaletteModel(isOpen: true, query: "zzqx")
        let groups = model.groups(in: idle)
        #expect(groups.count == 1)
        #expect(groups.first?.kind == .ask)
        #expect(groups.first?.note == "No commands match")
    }

    @Test func atMostFourMatchesPerGroup() {
        let model = PaletteModel(isOpen: true, query: "o")
        for group in model.groups(in: idle) where group.kind != .ask {
            #expect(group.items.count <= PaletteSearch.perGroupLimit)
        }
    }

    @Test func scoreFollowsThePrototype() {
        let item = PaletteItem(id: "x", group: .actions, icon: .plus, title: "New Session",
                               subtitle: "Starts empty · this one is kept", keywords: "chat start fresh")
        #expect(PaletteSearch.score(item, word: "new") == 100)
        #expect(PaletteSearch.score(item, word: "sess") == 80)
        #expect(PaletteSearch.score(item, word: "ssion") == 60)
        #expect(PaletteSearch.score(item, word: "fresh") == 45)
        #expect(PaletteSearch.score(item, word: "empty") == 25)
        #expect(PaletteSearch.score(item, word: "zebra") == 0)
    }

    @Test func defaultLimitsCapAGroupBeforeTyping() {
        var catalog = idle
        catalog.defaultLimits = [.tasks: 2]
        let model = PaletteModel(isOpen: true)
        #expect(model.groups(in: catalog).first { $0.kind == .tasks }?.items.count == 2)
        model.setQuery("run tests")
        #expect(model.flatItems(in: catalog).contains { $0.title == "Run tests in ~/Code/ledger" })
    }

    // MARK: Sub-lists

    @Test func subListShowsTheMenuWithACrumb() {
        let model = PaletteModel(isOpen: true, selection: 1, stack: ["think"])
        let groups = model.groups(in: idle)
        #expect(groups.count == 1)
        #expect(groups.first?.items.map(\.title) == ["Low", "Standard", "High"])
        #expect(model.crumb(in: idle) == "Thinking Level")
        #expect(model.placeholder(in: idle) == "Filter thinking level…")
        #expect(model.escapeLabel(in: idle) == "esc Back")
        #expect(model.currentItem(in: idle)?.title == "Standard")
        #expect(model.currentItem(in: idle)?.isCurrent == true)
    }

    @Test func drillingInSelectsTheCurrentOption() {
        let model = PaletteModel(isOpen: true, query: "thinking")
        let item = model.flatItems(in: idle).first { $0.title == "Thinking Level" }!
        model.run(item, alt: false, in: idle)
        #expect(model.stack == ["think"])
        #expect(model.query.isEmpty)
        #expect(model.currentItem(in: idle)?.title == "Standard")
        #expect(model.isOpen)
    }

    @Test func backRestoresSearchAndItsOriginalRowAfterCatalogChanges() throws {
        var catalog = idle
        let model = PaletteModel(isOpen: true, query: "switch")
        let source = try #require(model.flatItems(in: catalog).first { $0.drill == "mode" })
        model.run(source, alt: false, in: catalog)
        #expect(model.scrollRequest == 1)
        model.setQuery("plan")
        #expect(model.scrollRequest == 2)

        // A newly available sibling pushes the source row down while the menu is open.
        let sibling = PaletteItem(id: "appearance", group: source.group, icon: .plus, title: "Switch Appearance")
        catalog.items.insert(sibling, at: 0)
        model.handle(.escape, in: catalog)
        #expect(model.stack.isEmpty)
        #expect(model.query == "switch")
        #expect(model.currentItem(in: catalog)?.id == source.id)
        #expect(model.selection > 0)
        #expect(model.scrollRequest == 3)
        #expect(model.focusRequest == 2)
    }

    @Test func removedLiveMenuCanGoBackWithoutRunningAnUnrelatedCommand() throws {
        var catalog = idle
        let model = PaletteModel(isOpen: true, query: "thinking")
        let source = try #require(model.flatItems(in: catalog).first { $0.drill == "think" })
        model.run(source, alt: false, in: catalog)
        catalog.menus["think"] = nil
        #expect(model.crumb(in: catalog) == "Thinking Level")
        #expect(model.currentItem(in: catalog) == nil)
        model.handle(.enter, in: catalog)
        #expect(model.isOpen && model.toast == nil)
        model.handle(.escape, in: catalog)
        #expect(model.query == "thinking" && model.currentItem(in: catalog)?.id == source.id)
    }

    @Test func clearQueryKeepsTheMenuOpenAndRefocusesItsField() {
        let model = PaletteModel(isOpen: true, stack: ["mode"])
        model.setQuery("absent")
        #expect(model.flatItems(in: idle).isEmpty)
        let scroll = model.scrollRequest
        model.clearQuery()
        #expect(model.isOpen && model.stack == ["mode"])
        #expect(model.query.isEmpty && model.selection == 0)
        #expect(!model.flatItems(in: idle).isEmpty)
        #expect(model.scrollRequest == scroll + 1 && model.focusRequest == 1)
    }

    @Test func rightArrowDrillsIn() {
        let model = PaletteModel(isOpen: true, query: "switch mode")
        #expect(model.currentItem(in: idle)?.drill == "mode")
        #expect(model.handle(.rightAtEnd, in: idle))
        #expect(model.stack == ["mode"])
        #expect(model.currentItem(in: idle)?.title == "Direct")
        // → on a row without a sub-list is the field's.
        let other = PaletteModel(isOpen: true, query: "new session")
        #expect(!other.handle(.rightAtEnd, in: idle))
    }

    @Test func subListFilters() {
        let model = PaletteModel(isOpen: true, stack: ["mode"])
        model.setQuery("plan")
        #expect(model.flatItems(in: idle).map(\.title) == ["Plan"])
    }

    // MARK: Keys

    @Test func arrowsWrapAndAskTheListToScroll() {
        let model = PaletteModel(isOpen: true)
        let count = model.flatItems(in: idle).count
        let before = model.scrollRequest
        model.handle(.up, in: idle)
        #expect(model.selection == count - 1)
        model.handle(.down, in: idle)
        #expect(model.selection == 0)
        #expect(model.scrollRequest == before + 2)
    }

    @Test func escapeGoesBackThenClearsThenCloses() {
        let model = PaletteModel(isOpen: true, query: "", stack: ["think"])
        model.setQuery("hi")
        model.handle(.escape, in: idle)
        #expect(model.stack.isEmpty && model.isOpen)
        model.setQuery("deep")
        model.handle(.escape, in: idle)
        #expect(model.query.isEmpty && model.isOpen)
        model.handle(.escape, in: idle)
        #expect(!model.isOpen)
    }

    @Test func backspaceOnAnEmptyFieldGoesBack() {
        let model = PaletteModel(isOpen: true, stack: ["model"])
        #expect(model.handle(.backspaceOnEmpty, in: idle))
        #expect(model.stack.isEmpty)
        #expect(!model.handle(.backspaceOnEmpty, in: idle))
    }

    @Test func returnRunsAndCommandReturnRunsTheSecondAction() {
        let model = PaletteModel(isOpen: true, query: "clean up")
        model.handle(.enter, in: idle)
        #expect(!model.isOpen)
        #expect(model.toast?.text == "Opened receipt · Clean up Downloads")

        model.open()
        model.setQuery("clean up")
        model.handle(.commandEnter, in: idle)
        #expect(model.toast?.text == "New task: Clean up Downloads")
    }

    @Test func openResetsAndToggleCloses() {
        let model = PaletteModel(isOpen: false, query: "x", selection: 3, stack: ["mode"])
        let focus = model.focusRequest
        model.toggle()
        #expect(model.isOpen && model.query.isEmpty && model.selection == 0 && model.stack.isEmpty)
        #expect(model.focusRequest == focus + 1)
        model.toggle()
        #expect(!model.isOpen)
    }

    @Test func unavailableItemsNeverRun() {
        var catalog = idle
        catalog.items = [PaletteItem(id: "u", group: .pinned, icon: .pause, title: "Pause After This Step",
                                     alt: PaletteAlt(label: "Alt") { _ in .toast("ran") },
                                     run: nil, unavailableReason: "Not available yet")]
        let model = PaletteModel(isOpen: true)
        model.handle(.enter, in: catalog)
        model.handle(.commandEnter, in: catalog)
        #expect(model.isOpen)
        #expect(model.toast == nil)
    }

    @Test func pendingAskIgnoresDuplicateSubmitAndKeepsFailedTextForRetry() throws {
        let model = PaletteModel(isOpen: true, query: "find the report")
        var completions: [@MainActor (Bool, String?) -> Void] = []
        let ask = PaletteItem(id: "ask", group: .ask, icon: .brain, title: "Ask", run: { context in
            completions.append(context.finishAsk)
            return .stayOpen
        })
        model.run(ask, alt: false, in: idle)
        model.run(ask, alt: false, in: idle)
        #expect(model.isAwaitingAsk && model.isOpen && completions.count == 1)
        let firstReply = try #require(completions.first)
        firstReply(false, "Couldn’t send")
        #expect(model.isOpen && model.query == "find the report" && !model.isAwaitingAsk)
        #expect(model.toast?.isFailure == true)
        model.run(ask, alt: false, in: idle)
        #expect(completions.count == 2)
        let secondReply = try #require(completions.last)
        secondReply(true, "Sent")
        #expect(!model.isOpen && model.toast?.text == "Sent" && model.toast?.isFailure == false)
    }

    @Test func lateCompletionsLeaveANewerInteractionAlone() throws {
        let model = PaletteModel(isOpen: true, query: "first words")
        var askContext: PaletteActionContext?
        let ask = PaletteItem(id: "ask", group: .ask, icon: .brain, title: "Ask", run: { context in
            askContext = context
            return .stayOpen
        })
        model.run(ask, alt: false, in: idle)
        model.setQuery("different words")
        let oldAsk = try #require(askContext)
        oldAsk.finishAsk(true, "Sent")
        #expect(model.query == "different words" && model.isOpen && model.toast == nil)

        var noteContext: PaletteActionContext?
        let note = PaletteItem(id: "note", group: .pinned, icon: .note, title: "Save", run: { context in
            noteContext = context
            return .close
        })
        model.run(note, alt: false, in: idle)
        model.open()
        model.setQuery("next search")
        let oldNote = try #require(noteContext)
        oldNote.showToast("Saved")
        #expect(model.isOpen && model.query == "next search" && model.toast == nil)
    }

    @Test func toastDismissesOnlyItself() {
        let model = PaletteModel(isOpen: true)
        model.flash("One")
        let first = model.toast!.id
        model.flash("Two")
        model.dismissToast(first)
        #expect(model.toast?.text == "Two")
        model.dismissToast(model.toast!.id)
        #expect(model.toast == nil)
    }
}
#endif
