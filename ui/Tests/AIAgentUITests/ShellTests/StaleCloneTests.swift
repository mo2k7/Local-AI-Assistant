import Darwin
import Foundation
import Testing
@testable import AIAgentApp

/// A workspace clone may only be reused against the baseline that knows it: a fresh baseline
/// (the backend's first for that workspace, after a restart or after its 16-workspace memory
/// dropped it) means any clone kept from before was made against an older state of the folder,
/// whose edits would land over the owner's newer files with no conflict seen. And the clone
/// folders of tasks long gone don't pile up on disk.
private func tempFolder(_ name: String) -> URL {
    let base = URL(fileURLWithPath: ClonedWorkspace.realPath(FileManager.default.temporaryDirectory.path)!)
    let url = base.appendingPathComponent("stale-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    return url
}

@Suite("Stale workspace clones")
struct StaleCloneTests {
    @Test func aFreshBaselineIsReadFromTheWire() {
        let edit = ShellWire.vmWorkspace(["id": "task-1", "refresh": [
            ["root": "/Users/o/p", "paths": [], "fresh": true],
            ["root": "/Users/o/q", "paths": ["a.txt"]],
        ]])
        #expect(edit?.fresh == ["/Users/o/p"])
        #expect(edit?.refresh["/Users/o/q"] == ["a.txt"])
        #expect(ShellWire.vmWorkspace(["id": "t", "refresh": [["root": "/x", "paths": [], "fresh": "yes"]]]) == nil)
    }

    @Test func aFreshBaselineNeverReusesAnOlderClone() throws {
        let real = tempFolder("real"), base = tempFolder("base")
        defer { [real, base].forEach { try? FileManager.default.removeItem(at: $0) } }
        try "owner v2\n".write(to: real.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        // A clone made earlier, at v1, still on disk (the app reuses a task's own clone).
        let stale = base.appendingPathComponent("task-1/0")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try "owner v1\n".write(to: stale.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let same = try ClonedWorkspace.prepared(id: "task-1", roots: [real], fresh: false, base: base)
        #expect(try String(contentsOfFile: same.clones[0].clone + "/a.txt", encoding: .utf8) == "owner v1\n")
        let fresh = try ClonedWorkspace.prepared(id: "task-1", roots: [real], fresh: true, base: base)
        #expect(try String(contentsOfFile: fresh.clones[0].clone + "/a.txt", encoding: .utf8) == "owner v2\n")
    }

    @Test func cloneFoldersOfTasksLongGoneArePruned() throws {
        let base = tempFolder("prune")
        defer { try? FileManager.default.removeItem(at: base) }
        for id in ["task-old", "task-new", "task-kept"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent("\(id)/0"),
                                                    withIntermediateDirectories: true)
        }
        let tenDaysAgo = Date().addingTimeInterval(-10 * 86_400)
        for id in ["task-old", "task-kept"] {
            try FileManager.default.setAttributes([.modificationDate: tenDaysAgo],
                                                  ofItemAtPath: base.appendingPathComponent(id).path)
        }
        let removed = ClonedWorkspace.prune(base: base, olderThan: 3 * 86_400, keeping: ["task-kept"])
        #expect(removed == ["task-old"])
        let left = try FileManager.default.contentsOfDirectory(atPath: base.path).sorted()
        #expect(left == ["task-kept", "task-new"])
    }
}
