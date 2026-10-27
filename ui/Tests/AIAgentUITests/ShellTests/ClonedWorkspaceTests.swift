import Darwin
import Foundation
import Testing
@testable import AIAgentApp

private func tempDir(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cw-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test
func cloneIsInstantAndIndependent() throws {
    let real = tempDir("real")
    let base = tempDir("base")
    defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: base) }
    try "v1".write(to: real.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let workspace = try ClonedWorkspace(id: "task-1", roots: [real], base: base)
    let clone = try #require(workspace.clonePath(forReal: ClonedWorkspace.realPath(real.path)!))
    try "agent".write(toFile: clone + "/a.txt", atomically: false, encoding: .utf8)
    #expect(try String(contentsOf: real.appendingPathComponent("a.txt"), encoding: .utf8) == "v1")
    #expect(try String(contentsOfFile: clone + "/a.txt", encoding: .utf8) == "agent")
    var info = stat()
    #expect(lstat(workspace.folder.path, &info) == 0 && info.st_mode & 0o777 == 0o700)
    workspace.discard()
    #expect(!FileManager.default.fileExists(atPath: workspace.folder.path))
}

@Test
func crossVolumeRootReportsUnsupported() {
    let real = tempDir("xv")
    let base = tempDir("xvbase")
    defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: base) }
    do {
        _ = try ClonedWorkspace(id: "t", roots: [real], base: base, cloner: { _, _ in errno = EXDEV; return -1 })
        Issue.record("expected a failure")
    } catch let failure as ClonedWorkspace.Failure {
        if case .unsupported = failure {} else { Issue.record("expected unsupported, got \(failure)") }
    } catch {
        Issue.record("unexpected \(error)")
    }
}

@Test
func symlinkRootIsRefused() throws {
    let real = tempDir("target")
    let base = tempDir("lbase")
    let link = FileManager.default.temporaryDirectory.appendingPathComponent("cw-link-\(UUID().uuidString)")
    defer { [real, base, link].forEach { try? FileManager.default.removeItem(at: $0) } }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    #expect(throws: ClonedWorkspace.Failure.self) { _ = try ClonedWorkspace(id: "t", roots: [link], base: base) }
}

@Test
func badIdsAndPathsAreRefused() {
    #expect(!ClonedWorkspace.isValidID("../x") && !ClonedWorkspace.isValidID("") && !ClonedWorkspace.isValidID(".."))
    #expect(ClonedWorkspace.isValidID("task-0123abc"))
    #expect(!ClonedWorkspace.isPlainRelative("../a") && !ClonedWorkspace.isPlainRelative("/a")
            && !ClonedWorkspace.isPlainRelative("a//b") && ClonedWorkspace.isPlainRelative("a/b.txt"))
}

@Test
func refreshBringsOwnerChangesIntoTheClone() throws {
    let real = tempDir("fresh")
    let base = tempDir("fbase")
    defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: real.appendingPathComponent("d"), withIntermediateDirectories: true)
    try "v1".write(to: real.appendingPathComponent("d/f.txt"), atomically: true, encoding: .utf8)
    try "gone".write(to: real.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
    let workspace = try ClonedWorkspace(id: "t2", roots: [real], base: base)
    let clone = workspace.clones[0].clone
    try "owner v2".write(to: real.appendingPathComponent("d/f.txt"), atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: real.appendingPathComponent("old.txt"))
    try workspace.refresh(relativePaths: ["d/f.txt", "old.txt"], root: 0)
    #expect(try String(contentsOfFile: clone + "/d/f.txt", encoding: .utf8) == "owner v2")
    #expect(!FileManager.default.fileExists(atPath: clone + "/old.txt"))
    #expect(throws: ClonedWorkspace.Failure.self) { try workspace.refresh(relativePaths: ["../x"], root: 0) }
}

/// The guest swaps a folder in its clone for a link to elsewhere on the Mac: a refresh must
/// never write through it.
@Test
func refreshNeverFollowsALinkTheGuestPlanted() throws {
    let real = tempDir("planted")
    let base = tempDir("pbase")
    let victim = tempDir("victim")
    defer { [real, base, victim].forEach { try? FileManager.default.removeItem(at: $0) } }
    try FileManager.default.createDirectory(at: real.appendingPathComponent("d"), withIntermediateDirectories: true)
    try "owner".write(to: real.appendingPathComponent("d/f.txt"), atomically: true, encoding: .utf8)
    try "precious".write(to: victim.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    let workspace = try ClonedWorkspace(id: "t3", roots: [real], base: base)
    let clone = workspace.clones[0].clone
    try FileManager.default.removeItem(atPath: clone + "/d")
    try FileManager.default.createSymbolicLink(atPath: clone + "/d", withDestinationPath: victim.path)
    #expect(throws: ClonedWorkspace.Failure.self) { try workspace.refresh(relativePaths: ["d/f.txt"], root: 0) }
    #expect(try String(contentsOf: victim.appendingPathComponent("f.txt"), encoding: .utf8) == "precious")
}
