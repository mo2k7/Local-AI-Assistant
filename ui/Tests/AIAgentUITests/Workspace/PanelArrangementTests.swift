import Testing
@testable import AIAgentApp

@Suite("Layout seam and panel arrangement")
@MainActor
struct PanelArrangementTests {
    @Test func fallbackTableMatchesSessionThree() {
        let t = LocalLayoutProvider.table
        #expect(t["chat"] == ["timeline"])
        #expect(t["code"] == ["timeline", "terminal", "diff"])
        #expect(t["research"] == ["timeline", "sources", "notes"])
        #expect(t["document"] == ["document", "timeline"])
        #expect(t["data"] == ["table", "chart", "timeline"])
        #expect(t["computer"] == ["screen", "checklist", "timeline"])
    }

    @Test func slotIDsAreStablePerRunAndKind() {
        let p = LocalLayoutProvider()
        p.observe(runID: "run-1", toolNames: ["shell"])
        let code = p.layout(for: "run-1")
        p.observe(runID: "run-1", toolNames: ["shell", "browse_web", "browse_web", "browse_web"])
        let research = p.layout(for: "run-1")
        #expect(code.slots.map(\.id).contains("run-1.timeline"))
        #expect(research.slots.first { $0.kind == "timeline" }?.id == "run-1.timeline")
    }

    @Test func firstSlotIsPrimary() {
        let p = LocalLayoutProvider()
        p.observe(runID: "r", toolNames: ["read_document"])
        let slots = p.layout(for: "r").slots
        #expect(slots.map(\.kind) == ["document", "timeline"])
        #expect(slots.map(\.isPrimary) == [true, false])
    }

    @Test func inferIntentFromTools() {
        #expect(LocalLayoutProvider.inferIntent(toolNames: []) == "chat")
        #expect(LocalLayoutProvider.inferIntent(toolNames: ["shell", "files"]) == "code")
        #expect(LocalLayoutProvider.inferIntent(toolNames: ["browse_web", "browse_web", "shell"]) == "research")
        #expect(LocalLayoutProvider.inferIntent(toolNames: ["read_document"]) == "document")
        #expect(LocalLayoutProvider.inferIntent(toolNames: ["computer_use"]) == "computer")
        #expect(LocalLayoutProvider.inferIntent(toolNames: ["csv_table"]) == "data")
    }

    @Test func pinnedLayoutIgnoresNewTools() {
        let p = LocalLayoutProvider()
        p.observe(runID: "r", toolNames: ["shell"])
        p.pin("r")
        p.observe(runID: "r", toolNames: ["shell", "browse_web", "browse_web", "browse_web"])
        #expect(p.layout(for: "r").intent == "code")
        #expect(p.layout(for: "r").pinned)
        p.unpin("r")
        p.observe(runID: "r", toolNames: ["shell", "browse_web", "browse_web", "browse_web"])
        #expect(p.layout(for: "r").intent == "research")
    }

    @Test func undoRestoresPreviousIntentAndHoldsIt() {
        let p = LocalLayoutProvider()
        p.observe(runID: "r", toolNames: ["shell"])
        p.observe(runID: "r", toolNames: ["browse_web", "browse_web"])
        #expect(p.layout(for: "r").canUndo)
        p.undo("r")
        #expect(p.layout(for: "r").intent == "code")
        #expect(p.layout(for: "r").reason == "undone")
        p.observe(runID: "r", toolNames: ["browse_web", "browse_web", "browse_web"])
        #expect(p.layout(for: "r").intent == "code")
    }

    @Test func undoWithNoHistoryIsNoop() {
        let p = LocalLayoutProvider()
        p.observe(runID: "r", toolNames: ["shell"])
        p.undo("r")
        #expect(p.layout(for: "r").intent == "code")
        #expect(!p.layout(for: "r").canUndo)
    }

    @Test func unknownRunIsChat() {
        #expect(LocalLayoutProvider().layout(for: "nope").intent == "chat")
    }

    @Test func narrowStacksWideSplitsPrimary() {
        let slots = [PanelSlot(id: "r.timeline", kind: "timeline", isPrimary: true),
                     PanelSlot(id: "r.terminal", kind: "terminal", isPrimary: false),
                     PanelSlot(id: "r.diff", kind: "diff", isPrimary: false)]
        #expect(PanelArrangement.columns(slots, narrow: true).map { $0.map(\.kind) } == [["timeline", "terminal", "diff"]])
        #expect(PanelArrangement.columns(slots, narrow: false).map { $0.map(\.kind) } == [["timeline"], ["terminal", "diff"]])
        #expect(PanelArrangement.columns(Array(slots.prefix(1)), narrow: false).map { $0.map(\.kind) } == [["timeline"]])
    }
}
