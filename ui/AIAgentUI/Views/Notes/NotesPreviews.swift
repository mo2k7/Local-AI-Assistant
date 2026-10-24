//
//  NotesPreviews.swift
//  AIAgentUI
//
//  Redesign T08: every prototype state of the notes drawer (the demo switcher in
//  design/components/08 Notes Panel.dc.html, variant 1b) with
//  `RedesignFixtures.notes`, in light, dark and Reduce Motion, plus a 220-note
//  list. DEBUG only; fixtures never reach the live path (`NotesPanelView` reads
//  `AppState.notes`).
//

#if DEBUG
import SwiftUI

enum NotesDrawerPreviewState: String, CaseIterable, Identifiable {
    case study, summary, points, flash, flashAnswer, quiz, quizAnswer, quizDone, quizAllRight
    case formula, table, timeline, cheat, tag, search, noResults, empty, loading, closed, large

    var id: String { rawValue }

    /// The selected fixture note (the prototype's `demo` → `openN`).
    var selection: String? {
        switch self {
        case .study, .tag, .search, .noResults, .large: return "n1"
        case .summary: return "n3"
        case .points: return "n8"
        case .flash, .flashAnswer, .quiz, .quizAnswer, .quizDone, .quizAllRight: return "n2"
        case .formula: return "n4"
        case .table: return "n6"
        case .timeline: return "n5"
        case .cheat: return "n7"
        case .empty, .loading, .closed: return nil
        }
    }

    var deckPreset: FlashcardDeckState? {
        var deck = FlashcardDeckState(count: 8)
        switch self {
        case .flashAnswer:
            deck.step(2)
            deck.flip()
        case .quiz:
            deck.setMode(.quiz)
            deck.flip(); deck.mark(gotIt: true)
        case .quizAnswer:
            deck.setMode(.quiz)
            deck.flip(); deck.mark(gotIt: true)
            deck.flip(); deck.mark(gotIt: false)
            deck.flip()
        case .quizDone:
            deck.setMode(.quiz)
            for k in 0..<8 { deck.flip(); deck.mark(gotIt: k != 2 && k != 5) }
        case .quizAllRight:
            deck.setMode(.quiz)
            for _ in 0..<8 { deck.flip(); deck.mark(gotIt: true) }
        default:
            return nil
        }
        return deck
    }

    var notes: [NoteItem] {
        switch self {
        case .empty, .loading: return []
        case .large: return NotesPreviewData.largeList
        default: return RedesignFixtures.notes
        }
    }
}

enum NotesPreviewData {
    /// The prototype's "today": n8 reads "Today" and n1 "Yesterday".
    static let now: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 10; parts.day = 23; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    /// 220 notes: the eight fixtures repeated across course groups.
    static let largeList: [NoteItem] = {
        let groups = RedesignFixtures.noteGroups
        return (0..<220).map { i in
            var note = RedesignFixtures.notes[i % RedesignFixtures.notes.count]
            note = NoteItem(id: i < 8 ? note.id : "bulk-\(i)", title: i < 8 ? note.title : "\(note.title) · \(i / 8 + 1)",
                            kind: note.kind, group: groups[(i / 8) % groups.count], tags: note.tags,
                            pinned: i < 8 ? note.pinned : false, fromTaskID: note.fromTaskID, blocks: note.blocks,
                            updated: note.updated.addingTimeInterval(-Double(i) * 3_600 * 7))
            return note
        }
    }()
}

/// The drawer with fixture notes, state and preview-only actions.
struct NotesDrawerPreview: View {
    let state: NotesDrawerPreviewState
    @State private var notes: [NoteItem]
    @State private var selection: String?

    init(state: NotesDrawerPreviewState) {
        self.state = state
        _notes = State(initialValue: state.notes)
        _selection = State(initialValue: state.selection)
    }

    var body: some View {
        Group {
            if state == .closed {
                closed
            } else {
                drawer
                    .frame(width: NotesDrawerStyle.drawerWidth, height: 656)
            }
        }
        .environment(\.flashcardDeckPreset, state.deckPreset)
    }

    private var drawer: some View {
        NotesDrawerView(
            notes: notes,
            groups: RedesignFixtures.noteGroups,
            selection: $selection,
            isLoading: state == .loading,
            now: NotesPreviewData.now,
            actions: actions,
            initialQuery: state == .search ? "carnot" : (state == .noResults ? "quantum" : ""),
            initialTag: state == .tag ? "midterm" : nil
        )
    }

    /// The tab on the panel's edge beside a stand-in for the floating panel.
    private var closed: some View {
        HStack(alignment: .center, spacing: 0) {
            NotesDrawerHandle(count: RedesignFixtures.notes.count, side: .leading) {}
            Color.clear
                .frame(width: 420, height: 680)
                .glassShell(radius: Theme.Radius.panel, depth: .base)
        }
    }

    private var actions: NotesDrawerActions {
        var actions = NotesDrawerActions()
        actions.setPinned = { note, pinned in
            guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return }
            notes[index].pinned = pinned
        }
        actions.ask = { _ in }
        actions.sourceLabel = { note in note.fromTaskID.flatMap { RedesignFixtures.noteSourceTasks[$0] } }
        actions.openSource = { note in
            note.fromTaskID.flatMap { RedesignFixtures.noteSourceTasks[$0] }.map { "Opens the receipt for “\($0)”" }
        }
        actions.newNote = {}
        actions.exportMarkdown = {}
        actions.exportPlainText = {}
        actions.edit = { _ in }
        actions.showHistory = { _ in }
        actions.delete = { note in notes.removeAll { $0.id == note.id } }
        return actions
    }
}

private struct NotesPreviewGallery: View {
    let states: [NotesDrawerPreviewState]

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVGrid(columns: [GridItem(.fixed(640)), GridItem(.fixed(640))], spacing: 24) {
                ForEach(states) { state in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.rawValue)
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.fg2)
                        NotesDrawerPreview(state: state)
                    }
                }
            }
            .padding(24)
        }
        .redesignPreviewCanvas()
    }
}

#Preview("Notes · Study Guide · Light") {
    NotesDrawerPreview(state: .study).padding(24).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Notes · Study Guide · Dark") {
    NotesDrawerPreview(state: .study).padding(24).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Notes · Study Guide · Reduce Motion") {
    NotesDrawerPreview(state: .study).padding(24).redesignPreviewCanvas().forceReducedMotion()
}
#Preview("Notes · Flashcards · Light") {
    NotesDrawerPreview(state: .flash).padding(24).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Notes · Flashcards · Dark") {
    NotesDrawerPreview(state: .flash).padding(24).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Notes · Flashcards · Reduce Motion") {
    NotesDrawerPreview(state: .flash).padding(24).redesignPreviewCanvas().forceReducedMotion()
}
#Preview("Notes · Quiz · Light") {
    NotesDrawerPreview(state: .quizAnswer).padding(24).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Notes · Quiz · Dark") {
    NotesDrawerPreview(state: .quizAnswer).padding(24).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Notes · 220 Notes · Light") {
    NotesDrawerPreview(state: .large).padding(24).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Notes · 220 Notes · Dark") {
    NotesDrawerPreview(state: .large).padding(24).redesignPreviewCanvas().preferredColorScheme(.dark)
}
#Preview("Notes · Closed · Light") {
    NotesDrawerPreview(state: .closed).padding(24).redesignPreviewCanvas().preferredColorScheme(.light)
}
#Preview("Notes · All States · Light") {
    NotesPreviewGallery(states: NotesDrawerPreviewState.allCases).preferredColorScheme(.light)
}
#Preview("Notes · All States · Dark") {
    NotesPreviewGallery(states: NotesDrawerPreviewState.allCases).preferredColorScheme(.dark)
}
#Preview("Notes · All States · Reduce Motion") {
    NotesPreviewGallery(states: NotesDrawerPreviewState.allCases).forceReducedMotion()
}
#endif
