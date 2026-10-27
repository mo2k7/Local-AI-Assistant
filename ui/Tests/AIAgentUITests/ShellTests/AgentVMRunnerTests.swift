import Foundation
import Testing
@testable import AIAgentApp

@Test
func vmRunsOnlyInsideAGrantedFolder() {
    let roots = [URL(fileURLWithPath: "/Users/me/Projects/site"), URL(fileURLWithPath: "/Users/me/Docs")]
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/site/src", allowedRoots: roots)
        == ["/Users/me/Docs", "/Users/me/Projects/site"])
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/site", allowedRoots: roots) != nil)
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me/Projects/sitemap", allowedRoots: roots) == nil)
    #expect(AgentVMRunner.eligibleRoots(cwd: "/Users/me", allowedRoots: roots) == nil)
}

@Test
func guestSystemFoldersAreNeverMountPoints() {
    let roots = [URL(fileURLWithPath: "/etc"), URL(fileURLWithPath: "/tmp/x")]
    #expect(AgentVMRunner.eligibleRoots(cwd: "/etc/ssh", allowedRoots: roots) == nil)
}

@Test
func rootsAreSharedReadOnlyAtTheirOwnPaths() {
    let shares = AgentVMRunner.shares(for: ["/Users/me/Docs", "/Users/me/Projects/site"])
    #expect(shares.map(\.tag) == ["root0", "root1"])
    #expect(shares.map(\.guestPath) == ["/Users/me/Docs", "/Users/me/Projects/site"])
    #expect(shares.allSatisfy { $0.readOnly && $0.hostURL.path == $0.guestPath })
}

@Test
func signalDeathsHaveNoExitCodeAndTimeoutsAreNotStops() {
    var killed = CommandResultFixture.make(exitCode: 130)
    killed.signal = 2
    #expect(AgentVMRunner.output(from: killed, stopped: true)
        == .init(exitCode: nil, output: "x", timedOut: false, stopped: true, signal: 2))
    var late = CommandResultFixture.make(exitCode: 137)
    late.timedOut = true
    late.signal = 9
    #expect(AgentVMRunner.output(from: late, stopped: true).stopped == false)
    #expect(AgentVMRunner.output(from: CommandResultFixture.make(exitCode: 3), stopped: false).exitCode == 3)
}

/// The VM path streams chunks into one collector: the drawer sees them as they come and the
/// model's text equals one redaction pass over the whole raw capture (Ruling 62h), even when
/// a secret is split across chunks.
@Test
func vmOutputStreamsAndRedactsOnce() {
    let token = "sk-ant-FaKe0123456789abcdefXYZ0123"
    let first = Data("build ok\nkey \(token.prefix(12))".utf8)
    let second = Data("\(token.dropFirst(12))\ndone\n".utf8)
    let shown = ShownText()
    let sink = VMRunOutput(cap: 1_048_576, forward: { shown.append($0) })
    sink.ingest(first)
    sink.ingest(second)
    sink.finish(.exited)

    let reference = VMRunOutput(cap: 1_048_576, forward: nil)
    reference.ingest(first + second)
    reference.finish(.exited)

    #expect(sink.collector.modelOutput == reference.collector.modelOutput)
    #expect(!sink.collector.modelOutput.contains(token))
    #expect(sink.collector.modelOutput.contains("build ok") && sink.collector.modelOutput.contains("done"))
    #expect(!shown.text.contains(token) && shown.text.contains("build ok"))
}

private final class ShownText: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String] = []
    func append(_ text: String) { lock.lock(); parts.append(text); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return parts.joined() }
}

@Test
func editWorkspacePayloadIsValidatedStrictly() {
    let good: [String: Any] = ["id": "task-0123", "refresh": [["root": "/Users/me/p", "paths": ["a/b.txt"]]]]
    #expect(ShellWire.vmWorkspace(good) == VMEditRequest(workspaceId: "task-0123", refresh: ["/Users/me/p": ["a/b.txt"]]))
    #expect(ShellWire.vmWorkspace(["id": "task-1"]) == VMEditRequest(workspaceId: "task-1", refresh: [:]))
    for bad: Any in [["id": "../x"], ["id": "t", "refresh": [["root": "rel", "paths": []]]],
                     ["id": "t", "refresh": [["root": "/r", "paths": ["../escape"]]]], "nope", ["refresh": []]] {
        #expect(ShellWire.vmWorkspace(bad) == nil)
    }
}

@Test
func doneCarriesChangesOnlyWhenTheEditRanInTheVM() {
    var result = ShellRunResult(exitCode: 0, durationMs: 1, cwd: "/p", timedOut: false, stopped: false,
                                refused: nil, truncatedBytes: 0)
    #expect(ShellWire.doneParams(runId: "r", result: result, path: nil, background: false, logPath: nil)["vm_changes"] == nil)
    result.vmEditRan = true
    result.vmClones = [VMClone(real: "/Users/me/p", clone: "/c/0")]
    result.vmChanges = [WorkspaceChange(root: 0, relative: "a.txt", kind: .upsert, isDirectory: false,
                                        isSymlink: false, executable: false, size: 3),
                        WorkspaceChange(root: 7, relative: "orphan", kind: .delete, isDirectory: false,
                                        isSymlink: false, executable: false, size: 0)]
    let params = ShellWire.doneParams(runId: "r", result: result, path: nil, background: false, logPath: nil)
    let changes = params["vm_changes"] as? [[String: Any]]
    #expect(changes?.count == 1)  // a change for an unknown clone index is dropped
    #expect(changes?.first?["root"] as? String == "/Users/me/p" && changes?.first?["kind"] as? String == "upsert")
    #expect((params["vm_clones"] as? [[String: String]])?.first?["clone"] == "/c/0")
}

@Test
func editWorkspaceCarriesItsFoldersAndWhetherItIsRequired() {
    let request = ShellWire.vmWorkspace(["id": "t", "roots": ["/Users/me/site"], "required": true])
    #expect(request?.roots == ["/Users/me/site"] && request?.required == true)
    #expect(ShellWire.vmWorkspace(["id": "t", "roots": ["relative"]]) == nil)
    #expect(ShellWire.vmWorkspace(["id": "t", "roots": [String]()]) == nil)
    #expect(ShellWire.vmWorkspace(["id": "t"])?.required == false)
}

@Test
func vmProxyIsValidatedStrictly() {
    let good: [String: Any] = ["port": 54321, "user": "shell", "password": "aia-proxy-" + String(repeating: "a", count: 24)]
    #expect(ShellWire.vmProxy(good) == VMProxySpec(port: 54321, user: "shell",
                                                   password: "aia-proxy-" + String(repeating: "a", count: 24)))
    for bad: [String: Any] in [["port": 0, "user": "shell", "password": String(repeating: "a", count: 20)],
                               ["port": 1, "user": "Shell", "password": String(repeating: "a", count: 20)],
                               ["port": 1, "user": "shell", "password": "short"],
                               ["port": 1, "user": "shell", "password": String(repeating: "a", count: 19) + "@"]] {
        #expect(ShellWire.vmProxy(bad) == nil)
    }
    #expect(AgentVMRunner.laneProxy(ShellWire.vmProxy(good))?.hostPort == 54321)
}

@Test
func globalSkillsAreSharedReadOnlyAtTheirPathNeverThroughALink() throws {
    let shares = AgentVMRunner.shares(for: ["/Users/o/proj"], skills: "/Users/o/.aiagent/skills")
    #expect(shares.map(\.tag) == ["root0", "skills"])
    #expect(shares.last?.guestPath == "/Users/o/.aiagent/skills" && shares.last?.readOnly == true)
    #expect(AgentVMRunner.shares(for: ["/Users/o"], skills: "/Users/o/.aiagent/skills").map(\.tag) == ["root0"])
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".aiagent"), withIntermediateDirectories: true)
    #expect(AgentVMRunner.skillsFolder(home: home) == nil)  // none yet
    let elsewhere = home.appendingPathComponent("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".aiagent/skills"),
                                               withDestinationURL: elsewhere)
    #expect(AgentVMRunner.skillsFolder(home: home) == nil)  // a link: never mounted
    try FileManager.default.removeItem(at: home.appendingPathComponent(".aiagent/skills"))
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".aiagent/skills"),
                                            withIntermediateDirectories: true)
    #expect(AgentVMRunner.skillsFolder(home: home)?.hasSuffix("/.aiagent/skills") == true)
}
