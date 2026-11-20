import Foundation
import Testing
@testable import AIAgentApp

// Session 3, best-of-N with real edits, on Session 5's clone-and-land: a held variant's copy is
// pinned (never evicted, never re-cloned; a changed folder set refuses the run), and the copies
// the backend discards are removed by id.

@Suite("Held best-of-N workspaces")
struct HeldWorkspaceTests {
    @Test func theWireCarriesHeld() {
        let held = ShellWire.vmWorkspace(["id": "held-run-0123", "held": true, "required": true])
        #expect(held == VMEditRequest(workspaceId: "held-run-0123", refresh: [:], required: true, held: true))
        #expect(ShellWire.vmWorkspace(["id": "task-1"])?.held == false)
    }

    @Test func aHeldCopyIsReusedNeverRecloned() {
        let roots = ["/Users/me/p"], other = ["/Users/me/q"]
        typealias Plan = AgentVMRunner.WorkspacePlan
        #expect(AgentVMRunner.workspacePlan(existing: nil, roots: roots, held: true) == Plan.make(discardExisting: false))
        #expect(AgentVMRunner.workspacePlan(existing: (roots, true), roots: roots, held: true) == Plan.reuse)
        #expect(AgentVMRunner.workspacePlan(existing: (roots, false), roots: other, held: false)
                == Plan.make(discardExisting: true))   // unchanged for ordinary runs
        #expect(AgentVMRunner.workspacePlan(existing: (roots, true), roots: other, held: true) == Plan.refuse)
        #expect(AgentVMRunner.workspacePlan(existing: (roots, true), roots: other, held: false) == Plan.refuse)
        #expect(AgentVMRunner.workspacePlan(existing: (roots, false), roots: other, held: true) == Plan.refuse)
        // Session 5's fresh baseline re-clones an ordinary copy, never a held one (its edits
        // couldn't land against the new baseline): the run is refused instead.
        #expect(AgentVMRunner.workspacePlan(existing: (roots, false), roots: roots, held: false, fresh: true)
                == Plan.make(discardExisting: true))
        #expect(AgentVMRunner.workspacePlan(existing: (roots, true), roots: roots, held: true, fresh: true) == Plan.refuse)
        #expect(AgentVMRunner.workspacePlan(existing: nil, roots: roots, held: true, fresh: true)
                == Plan.make(discardExisting: false))
    }

    @Test func aHeldCopyIsNeverEvicted() {
        let now = Date()
        let entries: [(id: String, used: Date, held: Bool)] = [
            ("held-a", now.addingTimeInterval(-300), true),
            ("task-b", now.addingTimeInterval(-200), false),
            ("task-c", now.addingTimeInterval(-100), false),
        ]
        #expect(AgentVMRunner.evictionVictim(entries, max: 2) == "task-b")
        #expect(AgentVMRunner.evictionVictim(entries, max: 3) == nil)
        #expect(AgentVMRunner.evictionVictim(entries.filter(\.held) + [("held-z", now, true)], max: 1) == nil)
    }

    @Test func discardedCopiesAreRemovedByIDOnlyInsideTheBase() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("held-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("keep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("held-run-a/0"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("held-run-b"),
                                                   withDestinationURL: outside)
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: outside)
        }
        #expect(ClonedWorkspace.discardFolder(id: "held-run-a", base: base))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("held-run-a").path))
        #expect(ClonedWorkspace.discardFolder(id: "held-run-b", base: base))   // the link only
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(!ClonedWorkspace.discardFolder(id: "../escape", base: base))
        #expect(ClonedWorkspace.discardFolder(id: "held-run-gone", base: base))  // absent: done
    }

    @Test func theDiscardNoticeDecodesIDsOnly() throws {
        let payload = Data(#"{"group_id": "bestof-00112233445566778899aabbccddeeff", "workspace_ids": ["held-run-a", "../x"]}"#.utf8)
        let note = try #require(MissionNotification.decode(domain: "mission", action: "bestof_discarded",
                                                           payload: payload))
        #expect(note == .bestOfDiscarded(groupID: "bestof-00112233445566778899aabbccddeeff",
                                         workspaceIDs: ["held-run-a"]))
    }
}
