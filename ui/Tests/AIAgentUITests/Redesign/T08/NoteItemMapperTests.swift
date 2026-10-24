import Foundation
import Testing
@testable import AIAgentApp

/// Live `Note` (backend `notes.*`) → `NoteItem` / `NoteBlock`.
@Suite("T08 live note mapping")
struct NoteItemMapperTests {
    static let now = NotesDrawerModelTests.day(2026, 10, 22)

    static func note(_ content: String, title: String = "", id: String = "abcd1234-0000",
                     kind: String = "tab", pinned: Bool = false) -> Note {
        Note(id: id, title: title, content: content, workspaceKind: kind, isDefaultTab: kind == "session_pad",
             tabOrder: 0, isPinned: pinned, source: "agent", createdAt: now, updatedAt: now)
    }

    static func blocks(_ markdown: String, _ kind: NoteKind) -> [NoteBlock] {
        NoteBlockMapper.blocks(markdown: markdown, kind: kind, now: now, calendar: NotesDrawerModelTests.calendar)
    }

    @Test func kindTagsAndTitleComeFromTheExistingParsing() {
        let content = "<!-- tags:midterm,thermo -->\n<!-- note-type:study_guide -->\n## Thermo guide\nBody text."
        let item = NoteItemMapper.item(from: Self.note(content, title: "Thermo guide", pinned: true), now: Self.now)
        #expect(item.kind == "study")
        #expect(item.tags == ["midterm", "thermo"])
        #expect(item.title == "Thermo guide")
        #expect(item.pinned)
        #expect(item.blocks == [.paragraph("Body text.")])   // the "## title" line is not repeated
    }

    @Test func groupsAndSourceAreHonestStubs() {
        let item = NoteItemMapper.item(from: Self.note("Hello"), now: Self.now)
        #expect(item.group == "Notes")        // STUB(T08) R11: no group field yet
        #expect(item.fromTaskID == nil)       // no from_task_id: the From link stays hidden
        #expect(item.kind == "note")
    }

    @Test func sessionPadKeepsItsDisplayTitle() {
        let item = NoteItemMapper.item(from: Self.note("Agent notes", kind: "session_pad"), now: Self.now)
        #expect(item.title == "Session Notes")
    }

    @Test func genericMarkdownMapsToTheContractCases() {
        let md = """
        # Heading
        A paragraph with **bold**.

        - one
        - two

        1. first
        2. second

        > Watch out

        - [ ] open
        - [x] done

        | | A | B |
        |---|---|---|
        | Row | 1 | 2 |

        ```
        let x = 1
        ```

        ![Chart](/tmp/chart.png)
        """
        let blocks = Self.blocks(md, .summary)
        #expect(blocks == [
            .heading("Heading"),
            .paragraph("A paragraph with **bold**."),
            .bullets(["one", "two"]),
            .bullets(["1. first", "2. second"]),
            .quote("Watch out", source: ""),
            .checklist([NoteChecklistItem(text: "open", done: false), NoteChecklistItem(text: "done", done: true)]),
            .table([["", "A", "B"], ["Row", "1", "2"]]),
            .paragraph("```\nlet x = 1\n```"),
            .paragraph("![Chart](/tmp/chart.png)"),
        ])
    }

    @Test func flashcardNotesBecomeADeck() {
        let md = "**Q:** What is 2+2?\n**A:** 4\n---\n**Q:** Capital of France?\n**A:** Paris"
        #expect(Self.blocks(md, .flash) == [.flashcards([
            NoteFlashcard(front: "What is 2+2?", back: "4"),
            NoteFlashcard(front: "Capital of France?", back: "Paris"),
        ])])
    }

    @Test func formulaTablesAndBulletsBecomeFormulaRows() {
        let table = "| Name | Formula | Note |\n|---|---|---|\n| First law | `ΔU = Q − W` | W by the system |"
        #expect(Self.blocks(table, .formula) == [.keyValue([["First law", "ΔU = Q − W", "W by the system"]])])
        let bullets = "- **Ideal gas**: `PV = nRT`\n- Carnot limit — η = 1 − Tc / Th"
        #expect(Self.blocks(bullets, .formula)
                == [.keyValue([["Ideal gas", "PV = nRT", ""], ["Carnot limit", "η = 1 − Tc / Th", ""]])])
    }

    @Test func cheatSheetCommandsBecomeKeyValueRows() {
        let md = "- `git status -s` — Short status\n- `git add -p`: Stage hunks"
        #expect(Self.blocks(md, .cheat) == [.keyValue([["git status -s", "Short status"], ["git add -p", "Stage hunks"]])])
        // Not every item is a command: stays a list.
        #expect(Self.blocks("- `git status`\n- plain words", .cheat) == [.bullets(["`git status`", "plain words"])])
    }

    @Test func timelineBulletsGetPastNextAndKeyFromTheirDates() {
        let md = "- **Oct 7** — Lab 02 report due\n- Oct 30: Last day to resubmit\n- Nov 4 — **Midterm 1**\n- Nov 18 — Lab 04"
        #expect(Self.blocks(md, .timeline) == [.keyValue([
            ["Oct 7", "Lab 02 report due", "past"],
            ["Oct 30", "Last day to resubmit", "next"],
            ["Nov 4", "Midterm 1", "key"],
            ["Nov 18", "Lab 04", ""],
        ])])
    }

    @Test func studyGuidesWithQuestionPairsKeepTheDeck() {
        let md = "Intro\n\n---\n**Q:** One?\n**A:** 1\n---\n**Q:** Two?\n**A:** 2"
        let blocks = Self.blocks(md, .study)
        guard case .flashcards(let cards)? = blocks.last else {
            Issue.record("expected a deck at the end"); return
        }
        #expect(cards.count == 2)
    }

    @Test func cacheReusesUnchangedNotes() async {
        await MainActor.run {
            let cache = NoteItemCache()
            let a = Self.note("First", id: "a")
            let b = Self.note("Second", id: "b")
            let first = cache.items(for: [a, b], now: Self.now)
            var changed = b
            changed.content = "Second, edited"
            let second = cache.items(for: [a, changed], now: Self.now)
            #expect(first[0] == second[0])
            #expect(second[1].blocks == [.paragraph("Second, edited")])
        }
    }
}
