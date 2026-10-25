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
    @Test func backendInstallProtectionAlsoCoversGitArgv() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let install = try makeRepo(at: fx.home.appendingPathComponent("backend"))
        let config = install.appendingPathComponent(".git/config")
        let before = try Data(contentsOf: config)
        let session = ShellSession(sessionId: "protected-git", allowedRoots: [fx.home], home: fx.home,
                                   path: ShellFixture.path, hardDeniedWrites: [install], tempRoot: fx.tempRoot)
        _ = await session.exec("cd '\(install.path)'")
        var request = ShellRunRequest(runId: "config", command: "", timeout: 10,
                                      extraWritePaths: [config], allowNetwork: false, background: false)
        request.gitArgv = ["git", "config", "user.name", "Changed"]
        let result = await session.run(request) { _ in }
        #expect(result.exitCode != 0 || result.refused != nil)
        #expect(try Data(contentsOf: config) == before)
        let nested = install.appendingPathComponent("new-repository")
        request = ShellRunRequest(runId: "init", command: "", timeout: 10,
                                  extraWritePaths: [nested, nested.appendingPathComponent(".git")],
                                  allowNetwork: false, background: false)
        request.gitArgv = ["git", "init", nested.path]
        let creation = await session.run(request) { _ in }
        #expect(creation.exitCode != 0 || creation.refused != nil)
        #expect(!FileManager.default.fileExists(atPath: nested.path))
        await session.terminate()
    }

    @Test func backendInstallProtectionCoversNativeConfigRestoreAfterParentSwap() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let repo = try makeRepo(at: fx.home.appendingPathComponent("work"))
        let install = try makeRepo(at: fx.home.appendingPathComponent("backend"))
        let config = repo.appendingPathComponent(".git/config")
        let protectedConfig = install.appendingPathComponent(".git/config")
        let original = try String(contentsOf: protectedConfig, encoding: .utf8)
            + "\n[alias]\n\tfixture = !printf fixture\n"
        try original.write(to: protectedConfig, atomically: true, encoding: .utf8)
        let session = ShellSession(sessionId: "protected-restore", allowedRoots: [fx.home], home: fx.home,
                                   path: ShellFixture.path, hardDeniedWrites: [install], tempRoot: fx.tempRoot)
        _ = await session.exec("cd '\(repo.path)'")
        await session.setGitArgvPreLaunchHookForTesting { _ in
            do {
                try FileManager.default.moveItem(at: repo.appendingPathComponent(".git"),
                                                to: repo.appendingPathComponent("saved-git"))
                try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent(".git"),
                                                          withDestinationURL: install.appendingPathComponent(".git"))
            } catch { Issue.record("Could not stage the parent-swap fixture: \(error)") }
        }
        var request = ShellRunRequest(runId: "restore", command: "", timeout: 10,
                                      extraWritePaths: [config], allowNetwork: false, background: false)
        request.gitArgv = ["git", "config", "user.name", "Changed"]
        _ = await session.run(request) { _ in }
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("saved-git").path))
        #expect(try String(contentsOf: protectedConfig, encoding: .utf8) == original)
        await session.terminate()
    }

    @Test func backendInstallProtectionCoversNativeQuarantineAfterParentSwap() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let repo = fx.home.appendingPathComponent("work")
        let install = fx.home.appendingPathComponent("backend")
        for folder in [repo, install] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let protectedGit = install.appendingPathComponent(".git")
        try FileManager.default.createSymbolicLink(at: protectedGit, withDestinationURL: fx.outside)
        let session = ShellSession(sessionId: "protected-quarantine", allowedRoots: [fx.home], home: fx.home,
                                   path: ShellFixture.path, hardDeniedWrites: [install], tempRoot: fx.tempRoot)
        await session.setGitArgvPreLaunchHookForTesting { _ in
            do {
                try FileManager.default.moveItem(at: repo, to: fx.home.appendingPathComponent("saved-work"))
                try FileManager.default.createSymbolicLink(at: repo, withDestinationURL: install)
            } catch { Issue.record("Could not stage the parent-swap fixture: \(error)") }
        }
        var request = ShellRunRequest(runId: "quarantine", command: "", timeout: 10,
                                      extraWritePaths: [repo, repo.appendingPathComponent(".git")],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "init", repo.path]
        _ = await session.run(request) { _ in }
        #expect(FileManager.default.fileExists(atPath: fx.home.appendingPathComponent("saved-work").path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: protectedGit.path)) == fx.outside.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: install.path) == [".git"])
        await session.terminate()
    }

    @Test func nativeGitHelpersRefuseAnExplicitlyProtectedDestination() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let install = fx.home.appendingPathComponent("backend")
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: false)
        let config = install.appendingPathComponent("config")
        try "before".write(to: config, atomically: true, encoding: .utf8)
        let snapshot = try #require(ConfigSnapshot.take(config.standardizedFileURL.path))
        try "after".write(to: config, atomically: true, encoding: .utf8)
        #expect(!snapshot.restore(hardDeniedWrites: [install]))
        #expect(try String(contentsOf: config, encoding: .utf8) == "after")
        // The same held-directory operation still restores ordinary destinations.
        #expect(snapshot.restore())
        #expect(try String(contentsOf: config, encoding: .utf8) == "before")

        let git = install.appendingPathComponent(".git")
        try FileManager.default.createSymbolicLink(at: git, withDestinationURL: fx.outside)
        _ = ShellSession.moveAside(git, because: "fixture link", hardDeniedWrites: [install])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: git.path) == fx.outside.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: install.path).sorted() == [".git", "config"])
    }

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

        func profile(extra: [URL], gitCreation: URL? = nil, gitConfigWrites: [URL] = []) -> String {
            // The session's own temp folder (not the system one, which holds the fixture).
            SandboxProfile.make(writeRoots: [root], deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extra, allowNetwork: false, tempDirectory: fx.tempRoot,
                                gitCreation: gitCreation, gitConfigWrites: gitConfigWrites)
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
        let config = l.home.appendingPathComponent("repo/.git/config")
        // Ruling 77g (J1): `.git/config` named in a normal run is NOT writable …
        #expect(try sandboxed(l.profile(extra: [config]), "echo '[core]' > '\(config.path)'") != 0)
        // … only in the git argv run, as a regular file (or its lock), never a symlink.
        let gitRun = l.profile(extra: [config], gitConfigWrites: [config])
        #expect(try sandboxed(gitRun, "echo '[core]' > '\(config.path)'") == 0)
        #expect(try sandboxed(gitRun, "cd '\(l.home.path)/repo/.git' && ln -s /tmp/evil config.lock && mv config.lock config") != 0)
        #expect(try sandboxed(gitRun, "cd '\(l.home.path)/repo/.git' && rm config && ln -s /tmp/evil config") != 0)
        #expect(try sandboxed(gitRun, "echo x > '\(l.home.path)/repo/.git/hooks/pre-commit'") != 0)
        // A top-level dotfile named exactly; its siblings stay denied.
        let zshrc = l.home.appendingPathComponent(".zshrc")
        let p2 = l.profile(extra: [zshrc])
        #expect(try sandboxed(p2, "echo x > '\(zshrc.path)'") == 0)
        #expect(try sandboxed(p2, "echo x > '\(l.home.path)/.bashrc'") != 0)
        #expect(try sandboxed(p2, "rm '\(zshrc.path)' && ln -s /tmp/evil '\(zshrc.path)'") != 0)
        // Ruling 77g (M8): an exactly named protected FOLDER: its contents are
        // writable, its entry can't be renamed, unlinked or replaced.
        let aws = l.home.appendingPathComponent(".aws", isDirectory: true)
        try FileManager.default.createDirectory(at: aws, withIntermediateDirectories: true)
        let p3 = l.profile(extra: [aws])
        #expect(try sandboxed(p3, "echo x > '\(aws.path)/config'") == 0)
        #expect(try sandboxed(p3, "mv '\(aws.path)' '\(aws.path).bak'") != 0)
        #expect(try sandboxed(p3, "rm -rf '\(aws.path)'") != 0)
        #expect(exists(aws))
    }

    /// Ruling 77g (J1) end to end: a config write runs as argv with a safe key;
    /// anything else gets no config grant.
    @Test func configWritesRunAsArgvWithSafeKeysOnly() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.outside.appendingPathComponent("existing"))
        let config = repo.appendingPathComponent(".git/config")
        _ = await s.exec("cd '\(repo.path)'")
        func run(_ argv: [String], network: Bool = false) async -> ShellRunResult {
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                          allowNetwork: network, background: false)
            request.gitArgv = argv
            return await s.run(request) { _ in }
        }
        let r = await run(["git", "config", "user.name", "Owner X"])
        #expect(r.exitCode == 0 && r.refused == nil, "\(r.refused ?? "") \(r.modelOutput)")
        #expect((try? String(contentsOf: config, encoding: .utf8))?.contains("Owner X") == true)
        let remote = await run(["git", "remote", "add", "o", "https://example.com/r.git"])
        #expect(remote.exitCode == 0, "\(remote.refused ?? "") \(remote.modelOutput)")
        for argv in [["git", "config", "core.fsmonitor", "x"], ["git", "config", "core.editor", "vim"],
                     ["git", "config", "--global", "user.name", "X"], ["git", "remote", "add", "e", "ext::sh -c id"],
                     ["git", "config", "alias.x", "!sh"], ["git", "status"]] {
            let refused = await run(argv)
            #expect(refused.refused != nil, "\(argv) ran")
        }
        let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        #expect(!text.contains("fsmonitor") && !text.contains("editor") && !text.contains("ext::"))
        // A compound shell command with the config grant can't write it.
        let (c, _) = await s.exec("git config core.editor vim && sh -c 'echo \"[core] fsmonitor = x\" >> .git/config'",
                                  extraWritePaths: [config])
        #expect(c.exitCode != 0)
        #expect(!((try? String(contentsOf: config, encoding: .utf8)) ?? "").contains("fsmonitor"))
        await s.terminate()
    }

    /// Ruling 77f: only the creating run (`gitCreation`) may fill in a new `.git`:
    /// objects/refs/HEAD/config, never hooks or info; no other profile grants it.
    @Test func onlyTheCreatingRunFillsANewRepositoryAndNeverItsAutoRunFiles() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let repo = l.fx.outside.appendingPathComponent("newrepo")
        let git = repo.appendingPathComponent(".git")
        let profile = l.profile(extra: [repo, git], gitCreation: git)
        var script = "cd '\(l.fx.outside.path)' && /usr/bin/git init -q --template= newrepo"
        for target in ["hooks/pre-commit", "info/attributes", "commondir", "worktrees/x/gitdir",
                       "modules/sub/hooks/post-checkout"] {
            script += "; mkdir -p \"$(dirname '\(git.path)/\(target)')\" 2>/dev/null; echo x > '\(git.path)/\(target)'"
        }
        _ = try sandboxed(profile, script + "; true")
        for written in ["HEAD", "objects", "refs/heads", "config"] {
            #expect(exists(git.appendingPathComponent(written)), "\(written)")
        }
        for target in ["hooks/pre-commit", "info/attributes", "commondir", "worktrees/x/gitdir",
                       "modules/sub/hooks/post-checkout"] {
            #expect(!exists(git.appendingPathComponent(target)), "\(target)")
        }
        // The same grant WITHOUT `gitCreation` (any normal run) can't create a .git at all.
        let repo2 = l.fx.outside.appendingPathComponent("repo2")
        let git2 = repo2.appendingPathComponent(".git")
        #expect(try sandboxed(l.profile(extra: [repo2, git2]), "mkdir -p '\(git2.path)'") != 0)
        #expect(!exists(git2))
    }

    /// Ruling 77b: every spelling of home (the /System/Volumes/Data firmlink,
    /// /private forms, case variants) is refused as a grant.
    @Test func firmlinkAndCaseSpellingsOfHomeAreRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let home = fx.home.path                                   // /private/var/folders/…/home
        let short = String(home.dropFirst("/private".count))      // /var/folders/…/home
        for spelling in ["/System/Volumes/Data" + home, "/system/volumes/DATA" + home,
                         "/System/Volumes/Data" + short.uppercased(), home.uppercased(), short,
                         "/System/Volumes/Data", "/System/Volumes"] {
            let (r, _) = await s.exec("true", extraWritePaths: [URL(fileURLWithPath: spelling)])
            #expect(r.refused != nil, "\(spelling) was accepted")
        }
        await s.terminate()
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
                         home: URL(fileURLWithPath: sandbox.home), path: sandbox.basePath,
                         hardDeniedWrites: sandbox.hardDeniedWrites.map { URL(fileURLWithPath: $0) }, tempRoot: fx.tempRoot,
                         graceSeconds: 0.5)
        })
        let sandbox = ComputerUseShell.Sandbox(allowedRoots: [proj.path], home: fx.home.path,
                                               basePath: ShellFixture.path,
                                               hardDeniedWrites: [fx.outside.appendingPathComponent("backend").path])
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

    /// Runs `gitArgv` as the engine's repository-creating run (Ruling 77f).
    private func gitRun(_ s: ShellSession, _ argv: [String], rights: [URL], network: Bool = false,
                        background: Bool = false) async -> ShellRunResult {
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: rights,
                                      allowNetwork: network, background: background)
        request.gitArgv = argv
        return await s.run(request) { _ in }
    }

    /// Ruling 77f end to end: `git init <dir>` and a clone of a local repository inside
    /// the roots run as argv (no shell) and create no hooks or info.
    @Test func engineGitInitAndLocalCloneRunAsArgvWithoutAutoRunFiles() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let made = fx.outside.appendingPathComponent("made")
        let r = await gitRun(s, ["git", "init", "-q", made.path], rights: [made, made.appendingPathComponent(".git")])
        #expect(r.exitCode == 0 && r.refused == nil, "\(r.refused ?? "") \(r.modelOutput)")
        #expect(exists(made.appendingPathComponent(".git/HEAD")))
        #expect(!exists(made.appendingPathComponent(".git/hooks")) && !exists(made.appendingPathComponent(".git/info")))
        // A local source inside the allowed roots (the fixture home), named as its real
        // `<dir>/.git` (Ruling 78f extension: the backend sends that form).
        let source = try makeRepo(at: fx.home.appendingPathComponent("src"))
        let copy = fx.outside.appendingPathComponent("copy")
        let c = await gitRun(s, ["git", "clone", "-q", source.path + "/.git", copy.path],
                             rights: [copy, copy.appendingPathComponent(".git")])
        #expect(c.exitCode == 0 && c.refused == nil, "\(c.refused ?? "") \(c.modelOutput)")
        #expect(exists(copy.appendingPathComponent("f.txt")) && exists(copy.appendingPathComponent(".git/HEAD")))
        #expect(!exists(copy.appendingPathComponent(".git/hooks")))
        // A later shell command can't add a hook to the new repository.
        let (h, _) = await s.exec("mkdir -p '\(copy.path)/.git/hooks' && echo x > '\(copy.path)/.git/hooks/pre-commit'",
                                  extraWritePaths: [copy])
        #expect(h.exitCode != 0 && !exists(copy.appendingPathComponent(".git/hooks/pre-commit")))
        await s.terminate()
    }

    @Test func injectedOptionsSourcesAndBackgroundAreRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let dest = fx.outside.appendingPathComponent("x")
        let rights = [dest, dest.appendingPathComponent(".git")]
        let cases: [[String]] = [
            ["git", "clone", "--upload-pack=touch /tmp/pwn", "https://example.com/r.git", dest.path],
            ["git", "clone", "ext::sh -c id", dest.path],
            ["git", "-c", "core.hooksPath=/tmp", "init", dest.path],
            ["git", "init", "--template=/tmp/evil", dest.path],
            ["git", "clone", "--bare", "https://example.com/r.git", dest.path],
            ["git", "clone", fx.outside.path, dest.path],                 // local source outside the roots
            ["git", "init", "relative"],
            ["sh", "-c", "id"],
        ]
        for argv in cases {
            let r = await gitRun(s, argv, rights: rights, network: true)
            #expect(r.refused != nil, "\(argv) ran")
        }
        #expect(!exists(dest))
        let bg = await gitRun(s, ["git", "init", dest.path], rights: rights, background: true)
        #expect(bg.refused == ShellSession.backgroundGrantRefusal)
        let (bgShell, _) = await s.exec("touch '\(fx.outside.path)/b'", extraWritePaths: [fx.outside.appendingPathComponent("b")],
                                        background: true)
        #expect(bgShell.refused == ShellSession.backgroundGrantRefusal)
        // An existing destination (clone) or .git (init) is refused at run start.
        try FileManager.default.createDirectory(at: dest.appendingPathComponent(".git"), withIntermediateDirectories: true)
        #expect(await gitRun(s, ["git", "init", dest.path], rights: rights).refused != nil)
        await s.terminate()
    }

    @Test func aCompoundShellCommandNeverGetsAGitGrant() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = fx.outside.appendingPathComponent("cmp")
        let rights = [repo, repo.appendingPathComponent(".git")]
        let (r, _) = await s.exec("git init -q '\(repo.path)' && ln -s /tmp '\(repo.path)/.git/hooks'",
                                  extraWritePaths: rights)
        #expect(r.exitCode != 0)
        #expect(!exists(repo.appendingPathComponent(".git")))
        let (r2, _) = await s.exec("mkdir -p '\(repo.path)/g2/hooks' && mv '\(repo.path)/g2' '\(repo.path)/.git'",
                                   extraWritePaths: rights)
        #expect(r2.exitCode != 0 && !exists(repo.appendingPathComponent(".git")))
        await s.terminate()
    }

    @Test func gitEntryProblemsAreFound() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let repo = fx.outside.appendingPathComponent("q")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = repo.appendingPathComponent(".git")
        #expect(ShellSession.gitEntryProblem(git, destination: repo) == nil)        // absent
        try FileManager.default.createSymbolicLink(at: git, withDestinationURL: fx.outside)
        #expect(ShellSession.gitEntryProblem(git, destination: repo) != nil)
        let note = ShellSession.moveAside(git, because: "it is not a real folder")
        #expect(note.contains(".git.quarantined-") && !exists(git))
        try "gitdir: ../x\n".write(to: git, atomically: true, encoding: .utf8)
        #expect(ShellSession.gitEntryProblem(git, destination: repo) != nil)
    }

    /// Ruling 77d: under an approved `git init` grant the `.git` entry can be created
    /// but never renamed, unlinked or replaced: the Ruling 57 rename attack fails
    /// at every step, and plain git init still works.
    @Test func gitDirRenameAttackFailsUnderAnApprovedGitInitGrant() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let repo = l.fx.outside.appendingPathComponent("attack")
        let git = repo.appendingPathComponent(".git")
        // The engine builds the profile at each run's start, as here.
        var profile: String { l.profile(extra: [repo, git], gitCreation: git) }
        let r = repo.path
        #expect(try sandboxed(profile, "cd '\(l.fx.outside.path)' && /usr/bin/git init -q --template= attack") == 0)
        #expect(exists(git.appendingPathComponent("HEAD")))
        // 1. Move the new .git away: refused (the entry can't be renamed).
        #expect(try sandboxed(profile, "mv '\(r)/.git' '\(r)/g2'") != 0)
        #expect(exists(git) && !exists(repo.appendingPathComponent("g2")))
        // 2. So there is no g2 to plant hooks/config in.
        #expect(try sandboxed(profile, "echo x > '\(r)/g2/hooks/pre-commit'") != 0)
        // Nor can the entry be deleted to make room (its ordinary contents, like any
        // repository's inside a granted folder, may be) …
        #expect(try sandboxed(profile, "rm -rf '\(r)/.git'") != 0)
        #expect(exists(git))
        // 3. … or replaced by a prepared folder (rename(2) onto the entry) or a symlink.
        #expect(try sandboxed(profile, "mkdir -p '\(r)/g2/hooks' && echo x > '\(r)/g2/hooks/pre-commit' && "
                              + "/usr/bin/perl -e 'rename(\"\(r)/g2\", \"\(r)/.git\") or exit 1'") != 0)
        _ = try sandboxed(profile, "ln -sfn /tmp '\(r)/.git'")
        let values = try git.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        #expect(values.isDirectory == true && values.isSymbolicLink != true)
        #expect(!exists(git.appendingPathComponent("hooks/pre-commit")))
    }

    /// Ruling 77d: a `.git` that already exists gets no subtree grant at all.
    @Test func anExistingGitDirGetsNoGrant() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let git = l.home.appendingPathComponent("repo/.git")              // exists (Layout)
        let profile = l.profile(extra: [git])
        #expect(try sandboxed(profile, "echo ref > '\(git.path)/HEAD'") != 0)
        #expect(try sandboxed(profile, "mkdir -p '\(git.path)/objects/ab'") != 0)
        #expect(!exists(git.appendingPathComponent("HEAD")))
    }

    // MARK: Ruling 77e

    @Test func aNewGitEntryCanOnlyBeCreatedAsADirectory() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let repo = l.fx.outside.appendingPathComponent("r77e")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = repo.appendingPathComponent(".git")
        var profile: String { l.profile(extra: [repo, git], gitCreation: git) }
        #expect(try sandboxed(profile, "cd '\(repo.path)' && ln -s ../evil .git") != 0)
        #expect(try sandboxed(profile, "cd '\(repo.path)' && echo 'gitdir: ../x' > .git") != 0)
        var st = stat()
        #expect(lstat(git.path, &st) != 0)                                      // nothing was created
        #expect(try sandboxed(profile, "mkdir '\(git.path)'") == 0)            // a directory is fine
    }

    @Test func archiveToolVariablesAreNeverCarried() {
        for name in ["ZIP", "UNZIP", "ZIPOPT", "UNZIPOPT", "RSYNC_RSH", "RSYNC_CONNECT_PROG", "TAR_OPTIONS", "GZIP",
                     "BZIP2", "XZ_OPT", "ZSTD_CLEVEL", "CVS_RSH", "FOO_OPT", "BAR_OPTS"] {
            #expect(!ShellSession.isCarriableEnvName(name), "\(name)")
        }
        #expect(ShellSession.isCarriableEnvName("MY_FLAG"))
    }
}
#endif
