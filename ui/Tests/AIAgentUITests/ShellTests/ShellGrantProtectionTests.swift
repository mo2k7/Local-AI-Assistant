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
            // The session's own temp folder (not the system one, which holds the fixture).
            SandboxProfile.make(writeRoots: [root], deniedWrites: SandboxProfile.defaultDeniedWrites(home: home),
                                extraWritePaths: extra, allowNetwork: false, tempDirectory: fx.tempRoot)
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
        // Ruling 77b: an exactly named protected FOLDER is re-allowed exactly
        // (the entry), never as a subtree.
        let omz = l.home.appendingPathComponent(".oh-my-zsh", isDirectory: true)
        try FileManager.default.createDirectory(at: omz, withIntermediateDirectories: true)
        #expect(try sandboxed(l.profile(extra: [omz]), "echo x > '\(omz.path)/evil.sh'") != 0)
    }

    /// Ruling 77b: `git init` approved in a new folder fills in objects/refs/HEAD,
    /// but never hooks or info, and config only when `.git/config` was named.
    @Test func gitInitFillsANewRepositoryButNeverItsAutoRunFiles() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let repo = l.fx.outside.appendingPathComponent("newrepo")
        let git = repo.appendingPathComponent(".git")
        let profile = l.profile(extra: [repo, git, git.appendingPathComponent("config")])
        let status = try sandboxed(profile, "cd '\(l.fx.outside.path)' && /usr/bin/git init -q --template= newrepo")
        #expect(status == 0)
        for written in ["HEAD", "objects", "refs/heads", "config"] {
            #expect(exists(git.appendingPathComponent(written)), "\(written)")
        }
        #expect(try sandboxed(profile, "mkdir -p '\(git.path)/objects/ab' && echo x > '\(git.path)/objects/ab/cd'") == 0)
        #expect(try sandboxed(profile, "echo ref > '\(git.path)/refs/heads/main'") == 0)
        for target in ["hooks/pre-commit", "info/attributes", "commondir", "worktrees/x/gitdir",
                       "modules/sub/hooks/post-checkout"] {
            #expect(try sandboxed(profile, "mkdir -p \"$(dirname '\(git.path)/\(target)')\"; "
                                  + "echo x > '\(git.path)/\(target)'") != 0, "\(target)")
            #expect(!exists(git.appendingPathComponent(target)), "\(target)")
        }
        // Without `.git/config` named, config is not writable even in the new repo.
        let repo2 = l.fx.outside.appendingPathComponent("repo2")
        let git2 = repo2.appendingPathComponent(".git")
        let p2 = l.profile(extra: [repo2, git2])
        #expect(try sandboxed(p2, "mkdir -p '\(git2.path)' && echo x > '\(git2.path)/HEAD'") == 0)
        #expect(try sandboxed(p2, "echo '[core]' > '\(git2.path)/config'") != 0)
        #expect(!exists(git2.appendingPathComponent("config")))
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

    /// Ruling 77b end to end: the engine's `git init` (no flags) with the rights the
    /// classifier names for it (`repo`, `repo/.git`, `repo/.git/config`) succeeds,
    /// copies no hooks or info (empty GIT_TEMPLATE_DIR), and can't add one.
    @Test func engineGitInitCreatesARepoWithoutAutoRunFiles() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = fx.outside.appendingPathComponent("made")
        let git = repo.appendingPathComponent(".git")
        let rights = [repo, git, git.appendingPathComponent("config")]
        let (r, out) = await s.exec("cd '\(fx.outside.path)' && git init -q made && git -C made status --short",
                                    extraWritePaths: rights)
        #expect(r.exitCode == 0, "\(out)")
        #expect(exists(git.appendingPathComponent("HEAD")) && exists(git.appendingPathComponent("config")))
        #expect(!exists(git.appendingPathComponent("hooks")) && !exists(git.appendingPathComponent("info")))
        let (r2, _) = await s.exec("mkdir -p '\(git.path)/hooks' && echo x > '\(git.path)/hooks/pre-commit'",
                                   extraWritePaths: rights)
        #expect(r2.exitCode != 0)
        #expect(!exists(git.appendingPathComponent("hooks/pre-commit")))
        await s.terminate()
    }

    /// Ruling 77d: under an approved `git init` grant the `.git` entry can be created
    /// but never renamed, unlinked or replaced: the Ruling 57 rename attack fails
    /// at every step, and plain git init still works.
    @Test func gitDirRenameAttackFailsUnderAnApprovedGitInitGrant() throws {
        let l = try Layout(); defer { l.fx.cleanup() }
        let repo = l.fx.outside.appendingPathComponent("attack")
        let git = repo.appendingPathComponent(".git")
        // The engine builds the profile at each run's start, as here.
        var profile: String { l.profile(extra: [repo, git, git.appendingPathComponent("config")]) }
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
        var profile: String { l.profile(extra: [repo, git, git.appendingPathComponent("config")]) }
        #expect(try sandboxed(profile, "cd '\(repo.path)' && ln -s ../evil .git") != 0)
        #expect(try sandboxed(profile, "cd '\(repo.path)' && echo 'gitdir: ../x' > .git") != 0)
        var st = stat()
        #expect(lstat(git.path, &st) != 0)                                      // nothing was created
        #expect(try sandboxed(profile, "mkdir '\(git.path)'") == 0)            // a directory is fine
    }

    @Test func plantedHooksOrProgramConfigInANewRepoAreQuarantined() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        func rights(_ name: String) -> [URL] {
            let repo = fx.outside.appendingPathComponent(name)
            return [repo, repo.appendingPathComponent(".git"), repo.appendingPathComponent(".git/config")]
        }
        // A prepared folder renamed onto the new .git (a directory create the sandbox allows).
        let a = fx.outside.appendingPathComponent("a")
        let (r1, _) = await s.exec("mkdir -p '\(a.path)/g2/hooks' && echo x > '\(a.path)/g2/hooks/post-checkout' "
                                   + "&& mv '\(a.path)/g2' '\(a.path)/.git'", extraWritePaths: rights("a"))
        #expect(r1.gitQuarantined == 1, "\(r1.notice ?? "")")
        #expect((r1.notice ?? "").contains("hook (post-checkout)"))
        #expect(!exists(a.appendingPathComponent(".git")))
        let moved = try FileManager.default.contentsOfDirectory(atPath: a.path)
        #expect(moved.contains { $0.hasPrefix(".git.quarantined-") })
        // A config key that runs a program.
        let b = fx.outside.appendingPathComponent("b")
        let (r2, _) = await s.exec("git init -q '\(b.path)' && git -C '\(b.path)' config core.hooksPath /tmp/h",
                                   extraWritePaths: rights("b"))
        #expect(r2.gitQuarantined == 1 && (r2.notice ?? "").contains("core.hookspath"), "\(r2.notice ?? "")")
        // A clean init is left alone, and hooks can't be planted in it during the run.
        let c = fx.outside.appendingPathComponent("c")
        let (r3, _) = await s.exec("git init -q '\(c.path)'; mkdir -p '\(c.path)/.git/hooks' && "
                                   + "echo x > '\(c.path)/.git/hooks/pre-commit'", extraWritePaths: rights("c"))
        #expect(r3.gitQuarantined == 0 && r3.exitCode != 0)
        #expect(exists(c.appendingPathComponent(".git/HEAD")) && !exists(c.appendingPathComponent(".git/hooks/pre-commit")))
        await s.terminate()
    }

    @Test func dangerousGitConfigKeysAreFound() {
        let cases: [(String, String)] = [
            ("[core]\n\thooksPath = /x\n", "core.hookspath"), ("[core]\nfsmonitor=/x", "core.fsmonitor"),
            ("[core]\nsshCommand = x", "core.sshcommand"), ("[filter \"lfs\"]\nclean = x", "filter.lfs"),
            ("[diff \"x\"]\ncommand = y", "diff.x.command"), ("[diff \"x\"]\ntextconv = y", "diff.x.textconv"),
            ("[include]\npath = x", "include"), ("[includeIf \"gitdir:/x\"]\npath = y", "includeif"),
        ]
        for (text, key) in cases {
            #expect(ShellSession.dangerousGitConfigKey(text) == key, "\(text)")
        }
        #expect(ShellSession.dangerousGitConfigKey("[core]\n\tbare = false\n[remote \"origin\"]\nurl = x\n") == nil)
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
