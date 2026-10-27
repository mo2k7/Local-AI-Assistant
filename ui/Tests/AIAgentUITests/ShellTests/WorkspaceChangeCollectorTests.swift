import CoreServices
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

private struct Pair {
    let real: URL
    let clone: URL

    init() throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("wcc-\(UUID().uuidString)")
        real = top.appendingPathComponent("real")
        clone = top.appendingPathComponent("clone")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        for name in ["keep", "edit", "doomed"] {
            try name.write(to: real.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        }
        guard clonefile(real.path, clone.path, UInt32(CLONE_NOFOLLOW)) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    var root: WorkspaceChangeCollector.Root {
        .init(index: 0, clone: clone.path, real: ClonedWorkspace.realPath(real.path)!)
    }

    func cleanup() { try? FileManager.default.removeItem(at: real.deletingLastPathComponent()) }
}

private func changes(_ pair: Pair, _ body: () throws -> Void) rethrows -> [WorkspaceChange] {
    let collector = WorkspaceChangeCollector(roots: [pair.root])
    collector.start()
    Thread.sleep(forTimeInterval: 0.2)  // FSEvents arms asynchronously
    try body()
    Thread.sleep(forTimeInterval: 0.3)
    return collector.finish().changes
}

@Test
func createModifyDeleteAreReported() throws {
    let pair = try Pair()
    defer { pair.cleanup() }
    let found = try changes(pair) {
        try "new".write(to: pair.clone.appendingPathComponent("new.txt"), atomically: false, encoding: .utf8)
        try "edited".write(to: pair.clone.appendingPathComponent("edit.txt"), atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(at: pair.clone.appendingPathComponent("doomed.txt"))
    }
    let byName = Dictionary(uniqueKeysWithValues: found.map { ($0.relative, $0.kind) })
    #expect(byName["new.txt"] == .upsert && byName["edit.txt"] == .upsert && byName["doomed.txt"] == .delete)
    #expect(byName["keep.txt"] == nil)
}

@Test
func renameIsDeletePlusUpsert() throws {
    let pair = try Pair()
    defer { pair.cleanup() }
    let found = try changes(pair) {
        try FileManager.default.moveItem(at: pair.clone.appendingPathComponent("keep.txt"),
                                         to: pair.clone.appendingPathComponent("moved.txt"))
    }
    #expect(found.contains { $0.relative == "keep.txt" && $0.kind == .delete })
    #expect(found.contains { $0.relative == "moved.txt" && $0.kind == .upsert })
}

@Test
func symlinkCreatedInCloneIsFlagged() throws {
    let pair = try Pair()
    defer { pair.cleanup() }
    let found = try changes(pair) {
        try FileManager.default.createSymbolicLink(atPath: pair.clone.appendingPathComponent("link").path,
                                                   withDestinationPath: "/etc/passwd")
    }
    #expect(found.first { $0.relative == "link" }?.isSymlink == true)
}

@Test
func overflowFallsBackToRescan() throws {
    let pair = try Pair()
    defer { pair.cleanup() }
    let collector = WorkspaceChangeCollector(roots: [pair.root])
    try "new".write(to: pair.clone.appendingPathComponent("unseen.txt"), atomically: false, encoding: .utf8)
    try FileManager.default.removeItem(at: pair.clone.appendingPathComponent("doomed.txt"))
    // FSEvents dropped events for the root: the collector compares clone and real instead.
    let resolved = try #require(ClonedWorkspace.realPath(pair.clone.path))  // FSEvents reports real paths
    collector.receive([resolved], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)])
    let found = collector.finish().changes
    #expect(found.contains { $0.relative == "unseen.txt" && $0.kind == .upsert })
    #expect(found.contains { $0.relative == "doomed.txt" && $0.kind == .delete })
    #expect(!found.contains { $0.relative == "keep.txt" })
}
