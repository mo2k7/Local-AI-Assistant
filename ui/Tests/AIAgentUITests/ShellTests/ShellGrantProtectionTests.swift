#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 77 (I1): an approved write grant never re-opens a protected path
// beneath it, and a grant can never cover home, the system or a denied
// subtree. Real /usr/bin/sandbox-exec and /bin/sh, in temp folders with a fake
// HOME; nothing touches the owner's files.

/// Runs `command` under `profile` with real sandbox-exec; returns the exit status.
@discardableResult
private func sandboxed(_ profile: String, _ command: String) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    p.arguments = ["-p", profile, "/bin/sh", "-c", command]
    p.environment = ["PATH": "/usr/bin:/bin"]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@Suite(.serialized)
struct ShellGrantProtectionTests {
    /// A fake home with the protected entries an attacker would want, plus a
    /// root that is the only allowed folder.
    private struct Layout {
        let fx: ShellFixture
        let home: URL
        let root: URL
        init() throws {
            fx = try ShellFixture()
            home = fx.home
            root = fx.outside.appendingPathComponent("root", isDirectory: true)
            let fm = FileManager.default
            for dir in [root, home.appendingPathComponent(".ssh"), home.appendingPathComponent("Library/LaunchAgents"),
                        home.appendingPathComponent("repo/.git/hooks"),
                        fx.outside.appendingPathComponent("D/repo/.git/hooks")] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }

        func profile(extra: [URL]) -> String {
            SandboxProfile.make(writeRoots: [root], deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extra, allowNetwork: false)
        }
    }

    @Test func aFolderGrantNeverReopensProtectedPathsBeneathIt() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        // The worst case: the grant is the home folder itself (the engine and the
        // classifier refuse that; the profile must hold anyway).
        let profile = l.profile(extra: [l.home])
        let h = l.home.path
        try sandboxed(profile, "echo ok > '\(h)/file.txt'")
        #expect(exists(l.home.appendingPathComponent("file.txt")))
        for target in [".ssh/authorized_keys", ".zshrc", "Library/LaunchAgents/x.plist", "repo/.git/hooks/pre-commit",
                       "repo/.git/config", ".envrc"] {
            let status = try sandboxed(profile, "echo pwned > '\(h)/\(target)'")
            #expect(status != 0, "\(target) was writable under a folder grant")
            #expect(!exists(l.home.appendingPathComponent(target)), "\(target)")
        }
        // A plain folder outside: its files are writable, its repo's hooks are not.
        let d = l.fx.outside.appendingPathComponent("D")
        let dProfile = l.profile(extra: [d])
        try sandboxed(dProfile, "echo ok > '\(d.path)/file.txt'")
        #expect(exists(d.appendingPathComponent("file.txt")))
        #expect(try sandboxed(dProfile, "echo x > '\(d.path)/repo/.git/hooks/pre-commit'") != 0)
        #expect(!exists(d.appendingPathComponent("repo/.git/hooks/pre-commit")))
    }

    @Test func anExactlyNamedProtectedPathIsStillReallowedAlone() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        // Ruling 60/67: `<repo>/.git/config` named exactly is writable for that run …
        let config = l.home.appendingPathComponent("repo/.git/config")
        let profile = l.profile(extra: [config])
        #expect(try sandboxed(profile, "echo '[core]' > '\(config.path)'") == 0)
        #expect(exists(config))
        // … and nothing else protected is.
        #expect(try sandboxed(profile, "echo x > '\(l.home.path)/repo/.git/hooks/pre-commit'") != 0)
        // A top-level dotfile named exactly; its siblings stay denied.
        let zshrc = l.home.appendingPathComponent(".zshrc")
        let p2 = l.profile(extra: [zshrc])
        #expect(try sandboxed(p2, "echo x > '\(zshrc.path)'") == 0)
        #expect(try sandboxed(p2, "echo x > '\(l.home.path)/.bashrc'") != 0)
        // The new `.git` of a `git init` (named exactly) can be filled in.
        let newGit = l.fx.outside.appendingPathComponent("new/.git")
        let p3 = l.profile(extra: [newGit])
        #expect(try sandboxed(p3, "mkdir -p '\(newGit.path)/hooks' && echo x > '\(newGit.path)/hooks/sample'") == 0)
    }

    @Test func theEngineRefusesGrantsThatCoverHomeOrTheSystem() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let ssh = fx.home.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        for grant in [fx.home, fx.base, URL(fileURLWithPath: "/"), URL(fileURLWithPath: "/Users"),
                      URL(fileURLWithPath: "/Volumes"), URL(fileURLWithPath: "/Applications"),
                      URL(fileURLWithPath: "/Library"), URL(fileURLWithPath: "/private"), ssh] {
            let (r, _) = await s.exec("true", extraWritePaths: [grant])
            #expect((r.refused ?? "").hasPrefix(ShellSession.broadGrantRefusal)
                    || (r.refused ?? "").contains("protected folder"), "\(grant.path): \(r.refused ?? "ran")")
        }
        // A file in home, or a plain folder elsewhere, is fine.
        let (ok, _) = await s.exec("echo a > '\(fx.outside.path)/a.txt'",
                                   extraWritePaths: [fx.outside.appendingPathComponent("a.txt")])
        #expect(ok.refused == nil && ok.exitCode == 0)
        await s.terminate()
    }

    @Test @MainActor func copyIntoHomeGrantsOnlyTheNamedFile() async throws {
        // `cp a.txt ~/` → the classifier's right is `~/a.txt` (tests/unit/test_shell_computer_use.py);
        // with exactly that right only that file is writable.
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try "data\n".write(to: proj.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let shell = ComputerUseShell(makeSession: { id, sandbox in
            ShellSession(sessionId: id, allowedRoots: sandbox.allowedRoots.map { URL(fileURLWithPath: $0) },
                         home: URL(fileURLWithPath: sandbox.home), path: sandbox.basePath, tempRoot: fx.tempRoot,
                         graceSeconds: 0.5)
        })
        let sandbox = ComputerUseShell.Sandbox(allowedRoots: [proj.path], home: fx.home.path,
                                               basePath: ShellFixture.path)
        let right = ShellRunRights(extraWritePaths: [fx.home.appendingPathComponent("a.txt").path])
        let copied = await shell.run(LiveShellRun(command: "cp proj/a.txt ~/", sandbox: sandbox, rights: right,
                                                  timeout: 20), isHalted: { false })
        #expect(copied.error == nil, "\(copied.error ?? "") \(copied.output ?? "")")
        #expect(exists(fx.home.appendingPathComponent("a.txt")))
        for other in ["cp proj/a.txt ~/b.txt", "echo x > ~/.zshrc", "mkdir -p ~/Library/LaunchAgents"] {
            let r = await shell.run(LiveShellRun(command: other, sandbox: sandbox, rights: right, timeout: 20),
                                    isHalted: { false })
            #expect(r.error != nil, "\(other) ran with only ~/a.txt granted")
        }
        #expect(!exists(fx.home.appendingPathComponent("b.txt")) && !exists(fx.home.appendingPathComponent(".zshrc")))
        // A grant of home itself is refused before anything runs.
        let home = await shell.run(LiveShellRun(command: "cp proj/a.txt ~", sandbox: sandbox,
                                                rights: ShellRunRights(extraWritePaths: [fx.home.path]), timeout: 20),
                                   isHalted: { false })
        #expect((home.error ?? "").hasPrefix(ShellSession.broadGrantRefusal), "\(home.error ?? "ran")")
        await shell.endSession().value
    }
}
#endif
