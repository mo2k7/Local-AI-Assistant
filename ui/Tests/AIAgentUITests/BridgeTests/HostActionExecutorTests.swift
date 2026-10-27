#if os(macOS)
import AgentVM
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

/// Records the executor's side effects instead of touching the Mac.
@MainActor
private final class Recorder {
    var opened: [URL] = []
    var files: [URL] = []
    var revealed: [URL] = []
    var clipboard: String? = "on the Mac"
    var notes: [(String, String)] = []

    var effects: HostActionExecutor.Effects {
        HostActionExecutor.Effects(
            openURL: { self.opened.append($0); return true },
            openFile: { self.files.append($0); return true },
            reveal: { self.revealed.append($0) },
            readClipboard: { self.clipboard },
            writeClipboard: { self.clipboard = $0; return true },
            notify: { self.notes.append(($0, $1)) })
    }
}

private func folder(_ name: String) -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hae-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return HostActionExecutor.realRoots([url.path])[0]
}

@MainActor
private func executor(_ recorder: Recorder, copies: String, host: (any HostCommandRunning)? = nil,
                      hiddenMac: (any HiddenMacRunning)? = nil,
                      clones: [VMClone] = []) -> HostActionExecutor {
    HostActionExecutor(effects: recorder.effects, viewCopies: URL(fileURLWithPath: copies), hostCommands: host,
                       hiddenMac: hiddenMac, editClones: { _ in clones })
}

/// Stands in for the hidden Mac.
@MainActor
private final class FakeHiddenMac: HiddenMacRunning {
    var calls: [(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String])] = []
    var clones: [[String: String]] = []

    func run(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String],
             clones: [String: String]) async -> BridgeReply {
        calls.append((runId, argv, cwd, stdin, roots))
        self.clones.append(clones)
        return BridgeReply(stdout: Data("15.0\n".utf8), code: 0)
    }
}

@Test @MainActor
func belowFullAccessMacCommandsRunInTheHiddenMacWithTheRunsFolders() async {
    let hidden = FakeHiddenMac()
    let run = executor(Recorder(), copies: folder("copies"), hiddenMac: hidden)
    let reply = await run.execute(route: "hidden_mac", argv: ["sw_vers", "-productVersion"], open: nil,
                                  stdin: Data("in".utf8), runId: "r9", roots: ["/Users/o/site"], services: nil,
                                  cwd: "/Users/o/site/src", shareRoots: ["/Users/o/site"])
    #expect(reply == BridgeReply(stdout: Data("15.0\n".utf8), code: 0))
    #expect(hidden.calls.count == 1)
    let call = hidden.calls[0]
    #expect(call.runId == "r9" && call.argv == ["sw_vers", "-productVersion"] && call.cwd == "/Users/o/site/src")
    #expect(call.stdin == Data("in".utf8) && call.roots == ["/Users/o/site"])
    let ended = await run.execute(route: "hidden_mac", argv: ["ls"], open: nil, stdin: Data(), runId: "r9",
                                  roots: nil, services: nil, shareRoots: ["/Users/o/site"])
    #expect(String(decoding: ended.stderr, as: UTF8.self) == "mac: the command this call belongs to has ended\n")
    #expect(hidden.calls.count == 1)
}

/// Stands in for the Full Access helper.
@MainActor
private final class FakeHost: HostCommandRunning {
    var calls: [(argv: [String], asRoot: Bool, cwd: String?)] = []
    var stopped: [String] = []

    func run(runId: String, argv: [String], asRoot: Bool, cwd: String?, stdin: Data) async -> BridgeReply {
        calls.append((argv, asRoot, cwd))
        return BridgeReply(stdout: Data("ran \(argv.joined(separator: " "))\n".utf8), code: 0)
    }

    func stop(vmRunId: String) async { stopped.append(vmRunId) }
}

@MainActor
private func open(_ executor: HostActionExecutor, _ kind: HostActionExecutor.OpenPlan.Kind, _ target: String,
                  roots: [String]?) async -> BridgeReply {
    await executor.execute(route: "host", argv: ["open", target], open: .init(kind: kind, target: target),
                           stdin: Data(), runId: "r1", roots: roots, services: nil)
}

@Test @MainActor
func viewCopyRechecksAtUse() async throws {
    let granted = folder("granted"), outside = folder("outside"), copies = folder("copies")
    try "report".write(toFile: granted + "/report.pdf", atomically: true, encoding: .utf8)
    try "secret".write(toFile: outside + "/secret.pdf", atomically: true, encoding: .utf8)
    let recorder = Recorder()
    let run = executor(recorder, copies: copies)
    // The backend planned a view copy of report.pdf; then it was swapped for a link.
    try FileManager.default.removeItem(atPath: granted + "/report.pdf")
    try FileManager.default.createSymbolicLink(atPath: granted + "/report.pdf", withDestinationPath: outside + "/secret.pdf")
    let reply = await open(run, .viewCopy, granted + "/report.pdf", roots: [granted])
    #expect(reply.code == 126)
    #expect(recorder.files.isEmpty)
    #expect((try? FileManager.default.contentsOfDirectory(atPath: copies))?.isEmpty ?? true)
}

@Test @MainActor
func viewCopyOpensAReadOnlyCopyNeverTheOriginal() async throws {
    let granted = folder("granted"), copies = folder("copies")
    try "report body".write(toFile: granted + "/report.pdf", atomically: true, encoding: .utf8)
    let recorder = Recorder()
    let reply = await open(executor(recorder, copies: copies), .viewCopy, granted + "/report.pdf", roots: [granted])
    #expect(reply.code == 0)
    let copy = try #require(recorder.files.first)
    #expect(copy.path.hasPrefix(copies + "/") && copy.lastPathComponent == "report.pdf")
    #expect(try String(contentsOf: copy, encoding: .utf8) == "report body")
    var info = stat()
    #expect(stat(copy.path, &info) == 0 && info.st_mode & 0o777 == 0o400)
}

@Test @MainActor
func viewCopyRefusesWhatTheBackendWouldNotPlan() async throws {
    let granted = folder("granted"), outside = folder("outside"), copies = folder("copies")
    try "x".write(toFile: granted + "/run.pdf", atomically: true, encoding: .utf8)
    chmod(granted + "/run.pdf", 0o755)
    try "x".write(toFile: granted + "/tool.command", atomically: true, encoding: .utf8)
    try "x".write(toFile: outside + "/other.pdf", atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(atPath: granted + "/real", withIntermediateDirectories: true)
    try "x".write(toFile: granted + "/real/in.pdf", atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(atPath: granted + "/via", withDestinationPath: granted + "/real")
    let recorder = Recorder()
    let run = executor(recorder, copies: copies)
    for target in [granted + "/run.pdf", granted + "/tool.command", outside + "/other.pdf",
                   granted + "/via/in.pdf", granted + "/missing.pdf", "relative.pdf"] {
        #expect(await open(run, .viewCopy, target, roots: [granted]).code == 126, "\(target)")
    }
    #expect(await open(run, .viewCopy, granted + "/real/in.pdf", roots: nil).code == 126)  // run gone
    #expect(recorder.files.isEmpty)
}

@Test @MainActor
func revealSelectsPlainFoldersOnly() async throws {
    let granted = folder("granted"), copies = folder("copies")
    try FileManager.default.createDirectory(atPath: granted + "/Docs", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: granted + "/Tool.app/Contents", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: granted + "/Hidden/Contents", withIntermediateDirectories: true)
    try "x".write(toFile: granted + "/Hidden/Contents/Info.plist", atomically: true, encoding: .utf8)
    let recorder = Recorder()
    let run = executor(recorder, copies: copies)
    #expect(await open(run, .reveal, granted + "/Docs", roots: [granted]).code == 0)
    #expect(recorder.revealed.map(\.path) == [granted + "/Docs"])
    #expect(await open(run, .reveal, granted + "/Tool.app", roots: [granted]).code == 126)
    #expect(await open(run, .reveal, granted + "/Hidden", roots: [granted]).code == 126)
    #expect(await open(run, .reveal, "/usr", roots: [granted]).code == 126)
    #expect(recorder.revealed.count == 1)
}

@Test @MainActor
func webPagesAreStrictHttpURLs() async {
    let recorder = Recorder()
    let run = executor(recorder, copies: folder("copies"))
    #expect(await open(run, .webPage, "https://example.com/a?b=1#c", roots: []).code == 0)
    for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://user:pw@example.com/",
                "http://exa mple.com", "https:///nohost", "ftp://example.com"] {
        #expect(await open(run, .webPage, bad, roots: []).code == 1, "\(bad)")
    }
    #expect(recorder.opened.map(\.absoluteString) == ["https://example.com/a?b=1#c"])
}

@Test @MainActor
func clipboardNotifyAndPortActions() async throws {
    let recorder = Recorder()
    let run = executor(recorder, copies: folder("copies"))
    func call(_ argv: [String], stdin: Data = Data(), services: ServiceRelay? = nil) async -> BridgeReply {
        await run.execute(route: "host", argv: argv, open: nil, stdin: stdin, runId: "r1", roots: [],
                          services: services)
    }
    #expect(await call(["clipboard"], stdin: Data("from the VM".utf8)).code == 0)
    #expect(recorder.clipboard == "from the VM")
    #expect(await call(["clipboard"], stdin: Data([0xFF, 0xFE])).code == 1)  // not UTF-8
    #expect(await call(["clipboard", "read"]).stdout == Data("from the VM".utf8))
    #expect(await call(["notify", "build", "done"]).code == 0)
    #expect(recorder.notes.first?.1 == "build done")
    #expect(await call(["notify", String(repeating: "x", count: 500)]).code == 0)
    #expect(recorder.notes.last?.1.count == HostActionExecutor.maxNotifyCharacters)
    #expect(await call(["notify"]).code == 2)
    let relay = ServiceRelay()
    #expect(await call(["port", "5432"], services: relay).code == 126)  // r1 isn't running
    relay.begin(runId: "r1")
    let port = await call(["port", "5432"], services: relay)
    #expect(port.code == 0 && port.forwardPort == 5432 && relay.isAllowed(runId: "r1", port: 5432))
    let gone = await run.execute(route: "host", argv: ["port", "6000"], open: nil, stdin: Data(), runId: "r1",
                                 roots: nil, services: relay)
    #expect(gone.code == 126 && !relay.isAllowed(runId: "r1", port: 6000))  // the run is gone
    #expect(await call(["port", "5432"]).code == 127)  // no environment running
    #expect(await call(["port", "99999"], services: relay).code == 2)
    #expect(await call(["screen", "read"]).code == 127)
}

@Test @MainActor
func routesWithoutAnExecutorYetSaySo() async {
    let run = executor(Recorder(), copies: folder("copies"))
    for (route, argv) in [("hidden_mac", ["ls"]), ("host_root", ["sudo", "ls"]), ("host", ["brew", "list"]),
                          ("host", ["open", "-a", "Terminal"]), ("elsewhere", ["notify", "x"])] {
        let reply = await run.execute(route: route, argv: argv, open: nil, stdin: Data(), runId: "r1",
                                      roots: [], services: nil)
        #expect(reply.code == 127, "\(route) \(argv)")
    }
}

@Test @MainActor
func hostCommandsGoToTheHelperAsOwnerOrRoot() async {
    let host = FakeHost()
    let run = executor(Recorder(), copies: folder("copies"), host: host)
    let brew = await run.execute(route: "host", argv: ["brew", "list"], open: nil, stdin: Data(), runId: "r1",
                                 roots: [], services: nil, cwd: "/Users/o/proj")
    #expect(brew.code == 0 && String(decoding: brew.stdout, as: UTF8.self) == "ran brew list\n")
    let root = await run.execute(route: "host_root", argv: ["sudo", "softwareupdate", "-l"], open: nil, stdin: Data(),
                                 runId: "r1", roots: [], services: nil)
    #expect(root.code == 0)
    #expect(host.calls.map(\.argv) == [["brew", "list"], ["softwareupdate", "-l"]])  // sudo itself never runs
    #expect(host.calls.map(\.asRoot) == [false, true] && host.calls[0].cwd == "/Users/o/proj")
    // `sudo -u x …` or a bare `sudo`: not a plain administrator command.
    for argv in [["sudo"], ["sudo", "-u", "root", "id"]] {
        let reply = await run.execute(route: "host_root", argv: argv, open: nil, stdin: Data(), runId: "r1",
                                      roots: [], services: nil)
        #expect(reply.code == 2)
    }
    let gone = await run.execute(route: "host", argv: ["brew", "list"], open: nil, stdin: Data(), runId: "r1",
                                 roots: nil, services: nil)
    #expect(gone.code == 126 && host.calls.count == 2)  // the run ended: nothing reaches the helper
}

@Test
func allowlistsMatchTheBackend() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func words(in file: String, after marker: String) throws -> Set<String> {
        let text = try String(contentsOf: repo.appendingPathComponent(file), encoding: .utf8)
        let start = try #require(text.range(of: marker))
        let end = try #require(text.range(of: "})", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        return Set(body.split(separator: "\"", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }
            .map { String($0.element).trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
    }
    #expect(try words(in: "agent_host/core/mac_bridge.py", after: "_VIEWABLE = frozenset({")
            == HostActionExecutor.viewable)
    #expect(try words(in: "agent_host/adapters/tools/shell/bridge.py", after: "BUNDLE_SUFFIXES = frozenset({")
            == HostActionExecutor.bundleSuffixes)
}

@Test @MainActor
func theServiceActsOnlyOnTheBackendsAnswer() async throws {
    var sent: [[String: Any]] = []
    var answer = #"{"ok": false, "reason": "mac: the owner didn't allow this"}"#
    let recorder = Recorder()
    let service = MacBridgeService(redeem: { params in sent.append(params); return answer },
                                   roots: { _ in [] },
                                   executor: HostActionExecutor(effects: recorder.effects,
                                                                viewCopies: URL(fileURLWithPath: folder("c"))))
    let ticket = try JSONSerialization.data(withJSONObject: ["ticket_id": "t1"])
    let request = BridgeRequest(runId: "r1", argv: ["notify", "hi"], ticket: ticket, stdin: Data())
    let refused = await service.handle(request, services: nil)
    #expect(refused.code == 126 && String(decoding: refused.stderr, as: UTF8.self).contains("didn't allow"))
    #expect(sent.first?["run_id"] as? String == "r1")
    #expect((sent.first?["ticket"] as? [String: Any])?["ticket_id"] as? String == "t1")
    #expect(recorder.notes.isEmpty)
    answer = #"{"ok": true, "route": "host", "open": null}"#
    #expect(await service.handle(request, services: nil).code == 0)
    #expect(recorder.notes.count == 1)
    answer = #"{"ok": true}"#
    #expect(await service.handle(request, services: nil).code == 127)
    answer = #"{"ok": true, "route": "host", "open": {"kind": "launch", "target": "/x"}}"#
    #expect(await service.handle(request, services: nil).code == 127)
    let offline = MacBridgeService(redeem: { _ in throw CocoaError(.featureUnsupported) }, roots: { _ in [] },
                                   executor: HostActionExecutor(effects: recorder.effects))
    #expect(await offline.handle(request, services: nil).code == 127)
    #expect(recorder.notes.count == 1)  // nothing acted without the backend's yes
}
#endif

@Test @MainActor
func hostCommandsStartWhereTheBackendSaysNotWhereTheGuestAsked() async throws {
    let host = FakeHost()
    var sent: [String: Any] = [:]
    var answer = #"{"ok": true, "route": "host", "open": null, "cwd": "/Users/o/proj"}"#
    let service = MacBridgeService(redeem: { params in sent = params; return answer }, roots: { _ in [] },
                                   executor: HostActionExecutor(effects: Recorder().effects,
                                                                viewCopies: URL(fileURLWithPath: folder("c")),
                                                                hostCommands: host))
    let ticket = try JSONSerialization.data(withJSONObject: ["ticket_id": "t1"])
    let request = BridgeRequest(runId: "r1", argv: ["brew", "list"], ticket: ticket, stdin: Data(), cwd: "/etc")
    #expect(await service.handle(request, services: nil).code == 0)
    #expect(sent["cwd"] as? String == "/etc")  // the backend sees what the guest asked for
    #expect(host.calls.last?.cwd == "/Users/o/proj")  // and decides
    answer = #"{"ok": true, "route": "host", "open": null, "cwd": null}"#
    _ = await service.handle(request, services: nil)
    #expect(host.calls.last?.cwd == nil)  // the owner's home
}

@Test @MainActor
func theHiddenMacSeesOnlyFoldersBothTheRunAndTheBackendAllow() async {
    let hidden = FakeHiddenMac()
    let run = executor(Recorder(), copies: folder("copies"), hiddenMac: hidden)
    let a = folder("a"), b = folder("b"), c = folder("c")
    _ = await run.execute(route: "hidden_mac", argv: ["ls"], open: nil, stdin: Data(), runId: "r1",
                          roots: [a, b], services: nil, shareRoots: [b, c])
    #expect(hidden.calls.last?.roots == [b])  // c isn't the run's; a holds something the backend withholds
    _ = await run.execute(route: "hidden_mac", argv: ["ls"], open: nil, stdin: Data(), runId: "r2",
                          roots: [a, b], services: nil)
    #expect(hidden.calls.last?.roots == [])  // an answer without a share list shares nothing
}

@Test @MainActor
func anEditRunsClonesOfTheVisibleFoldersGoToTheHiddenMac() async {
    let hidden = FakeHiddenMac()
    let a = folder("a"), b = folder("b")
    let run = executor(Recorder(), copies: folder("copies"), hiddenMac: hidden,
                       clones: [VMClone(real: a, clone: "/caches/workspaces/req-1/0"),
                                VMClone(real: b, clone: "/caches/workspaces/req-1/1")])
    _ = await run.execute(route: "hidden_mac", argv: ["swift", "build"], open: nil, stdin: Data(), runId: "r1",
                          roots: [a, b], services: nil, shareRoots: [a])
    #expect(hidden.calls.last?.roots == [a])
    #expect(hidden.clones.last == [a: "/caches/workspaces/req-1/0"])  // b isn't visible: neither is its clone
}
