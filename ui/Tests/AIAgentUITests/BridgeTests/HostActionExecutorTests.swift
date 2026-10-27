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
private func executor(_ recorder: Recorder, copies: String) -> HostActionExecutor {
    HostActionExecutor(effects: recorder.effects, viewCopies: URL(fileURLWithPath: copies))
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
