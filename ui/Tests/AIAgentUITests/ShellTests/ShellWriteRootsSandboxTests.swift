#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Workspaces with several folders, slice B (docs/shell-protocol.md §2.1 `write_roots`): a
/// project's run writes only in its own editable folders. These run the real `sandbox-exec`
/// profile; the backend half is `tests/unit/test_access_folder_writes.py`.
@Suite("Slice B: write_roots keep a project's writes in its own folders")
struct ShellWriteRootsSandboxTests {
    /// home/site (the project's working folder), home/ref (its Read Only reference folder),
    /// home/other (another project's folder): all granted, so all in `allowedRoots`.
    private struct Folders {
        let fx: ShellFixture
        let site: URL, ref: URL, other: URL

        init() throws {
            fx = try ShellFixture()
            site = fx.home.appendingPathComponent("site", isDirectory: true)
            ref = fx.home.appendingPathComponent("ref", isDirectory: true)
            other = fx.home.appendingPathComponent("other", isDirectory: true)
            for folder in [site, ref, other] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try "kept\n".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
            }
        }

        func session(writeRoots: [URL]?) -> ShellSession {
            ShellSession(sessionId: "wr-\(UUID().uuidString.prefix(8))", allowedRoots: [site, ref, other],
                         home: fx.home, path: ShellFixture.path, writeRoots: writeRoots, tempRoot: fx.tempRoot)
        }

        func exists(_ folder: URL, _ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
    }

    @Test func aProjectsRunWritesOnlyInItsOwnFolder() async throws {
        let f = try Folders(); defer { f.fx.cleanup() }
        let s = f.session(writeRoots: [f.site])
        let (r, out) = await s.exec("cd '\(f.site.path)' && echo made > made.txt && echo $?; "
                                    + "echo planted > '\(f.other.path)/planted.txt'; "
                                    + "echo planted > '\(f.ref.path)/planted.txt'; "
                                    + "rm -f '\(f.other.path)/notes.txt'; true")
        #expect(r.exitCode == 0)
        #expect(f.exists(f.site, "made.txt"))
        // Another project's folder and the Read Only reference folder: the sandbox says no.
        #expect(!f.exists(f.other, "planted.txt") && !f.exists(f.ref, "planted.txt"))
        #expect(f.exists(f.other, "notes.txt"))
        #expect(out.components(separatedBy: "Operation not permitted").count - 1 == 3, "\(out)")
        await s.terminate()
    }

    @Test func readsAndTheCwdKeepEveryGrantedFolder() async throws {
        // The documented gap until the VM shell replaces the host shell (Phase J).
        let f = try Folders(); defer { f.fx.cleanup() }
        let s = f.session(writeRoots: [f.site])
        let (r, out) = await s.exec("cd '\(f.other.path)' && pwd && cat notes.txt")
        #expect(r.exitCode == 0)
        #expect(out == "\(f.other.path)\nkept\n")
        await s.terminate()
    }

    @Test func aProjectWithoutAnEditableFolderWritesOnlyItsTemp() async throws {
        let f = try Folders(); defer { f.fx.cleanup() }
        let s = f.session(writeRoots: [])
        let (_, out) = await s.exec("echo x > '\(f.site.path)/x.txt'; echo t > \"$TMPDIR/t.txt\" && echo temp-ok")
        #expect(!f.exists(f.site, "x.txt"))
        #expect(out.contains("Operation not permitted") && out.contains("temp-ok"))
        await s.terminate()
    }

    @Test func withoutWriteRootsEveryGrantedFolderStaysWritable() async throws {
        // `general` and a workspace never set up: today's sandbox.
        let f = try Folders(); defer { f.fx.cleanup() }
        let s = f.session(writeRoots: nil)
        let (r, _) = await s.exec("for d in site ref other; do echo x > \"\(f.fx.home.path)/$d/w.txt\" || exit 1; done")
        #expect(r.exitCode == 0)
        #expect(f.exists(f.site, "w.txt") && f.exists(f.ref, "w.txt") && f.exists(f.other, "w.txt"))
        await s.terminate()
    }

    @Test func aWriteRootSwappedForALinkAfterItWasAcceptedGrantsNothingElse() async throws {
        // The run accepted site's canonical path; then site is replaced by a link to another
        // project's folder. The sandbox uses the accepted path verbatim, so neither spelling
        // reaches the other folder.
        let f = try Folders(); defer { f.fx.cleanup() }
        let s = f.session(writeRoots: [f.site])
        let moved = f.fx.home.appendingPathComponent("site-moved")
        try FileManager.default.moveItem(at: f.site, to: moved)
        try FileManager.default.createSymbolicLink(at: f.site, withDestinationURL: f.other)
        let (_, out) = await s.exec("echo x > '\(f.site.path)/via-link.txt'; echo y > '\(f.other.path)/direct.txt'; true")
        #expect(!f.exists(f.other, "via-link.txt") && !f.exists(f.other, "direct.txt"))
        #expect(out.components(separatedBy: "Operation not permitted").count - 1 == 2, "\(out)")
        await s.terminate()
    }

    // MARK: The payload

    private func payload(_ writeRoots: Any?, allowed: [String]) -> [String: Any] {
        var payload: [String: Any] = [
            "run_id": "r1", "session_id": "chat-1", "command": "true", "timeout_s": 5, "background": false,
            "base_path": ShellFixture.path, "allowed_roots": allowed,
            "home": "/Users/o", "hard_denied_writes": ["/Users/o/backend"],
        ]
        if let writeRoots { payload["write_roots"] = writeRoots }
        return payload
    }

    @Test func writeRootsOnlyEverNarrowTheAllowedRoots() throws {
        let f = try Folders(); defer { f.fx.cleanup() }
        let src = f.site.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let link = f.site.appendingPathComponent("to-other")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.other)
        let outside = f.fx.outside.path
        let allowed = [f.site.path, f.ref.path]
        func parsed(_ value: Any?) -> [String]?? {
            guard case .success(let p) = ShellRunPayload.parse(payload(value, allowed: allowed)) else { return .none }
            return .some(p.writeRoots)
        }
        #expect(parsed(nil) == .some(nil))                                  // absent: allowed_roots
        #expect(parsed([String]()) == .some([]))                            // nothing writable
        #expect(parsed([f.site.path]) == .some([f.site.path]))
        #expect(parsed([src.path]) == .some([src.path]))
        #expect(parsed([f.other.path]) == .none)                            // granted? not here
        #expect(parsed([link.path]) == .none)                               // resolves to other
        #expect(parsed([outside]) == .none)
        #expect(parsed([f.fx.home.path]) == .none)                          // holds the roots
        #expect(parsed(["\(f.site.path)/missing"]) == .none)               // not a folder (yet)
        #expect(parsed([f.site.appendingPathComponent("notes.txt").path]) == .none)  // a file
        #expect(parsed(["\(f.site.path)/../other"]) == .none)
        #expect(parsed(["\(f.site.path)/./src"]) == .none)
        #expect(parsed(["relative"]) == .none)
        #expect(parsed(f.site.path) == .none)
        #expect(parsed(Array(repeating: f.site.path, count: 65)) == .none)
    }

    // MARK: End to end through the app's shell bridge

    @Test @MainActor func theBridgeHandsTheSandboxTheRunsWriteRoots() async throws {
        try await withBridge { h in
            let site = "\(h.home)/site", other = "\(h.home)/other"
            for folder in [site, other] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            }
            h.run("w1", "echo a > site/a.txt; echo b > other/b.txt; true",
                  overrides: ["allowed_roots": [site, other], "write_roots": [site], "cwd": h.home])
            let done = try await h.done("w1")
            #expect(done["refused"] is NSNull || done["refused"] == nil)
            #expect(FileManager.default.fileExists(atPath: "\(site)/a.txt"))
            #expect(!FileManager.default.fileExists(atPath: "\(other)/b.txt"))
            #expect((done["output"] as? String)?.contains("other/b.txt: Operation not permitted") == true)
        }
    }

    @Test @MainActor func changedWriteRootsStartAFreshSession() async throws {
        try await withBridge { h in
            h.run("j0", "sleep 30", background: true, overrides: ["write_roots": [h.home]])
            let pid = try #require(try await h.done("j0")["background_pid"] as? Int)
            // The project's folders changed: the old sandbox (and its job) must not live on.
            h.run("j1", "touch inside.txt", overrides: ["write_roots": [String]()])
            let done = try await h.done("j1")
            #expect((done["output"] as? String)?.contains("Operation not permitted") == true)
            #expect(!FileManager.default.fileExists(atPath: "\(h.home)/inside.txt"))
            #expect(h.handler.sessionCount == 1)
            // A generous window (the old session ends on a busy main actor); it returns as
            // soon as the job is gone.
            #expect(await processGone(pid_t(pid), within: 300))
        }
    }
}
#endif
