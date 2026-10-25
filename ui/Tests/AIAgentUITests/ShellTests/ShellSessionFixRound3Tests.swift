#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 3: Ruling 57 (.git entry protection), Ruling 56 (fresh process per
// command — hijacks never persist), I7 (symlink / case / TOCTOU).

@Suite(.serialized)
struct ShellSessionFixRound3Tests {
    // MARK: Ruling 57 — the .git entry itself and config/hooks at any depth

    @Test func gitEntryAndInternalsProtectedAgainstEveryBypass() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // Build the repo structure OUTSIDE the sandbox (creating `.git` is itself
        // denied — Ruling 57).
        let fm = FileManager.default
        let git = fx.home.appendingPathComponent("repo/.git")
        for d in ["hooks", "info", "modules/libs/foo/hooks", "worktrees/wt"] {
            try fm.createDirectory(at: git.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: fx.home.appendingPathComponent("repo/sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fx.home.appendingPathComponent("repo/nested"), withIntermediateDirectories: true)
        try "x\n".write(to: git.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let s = fx.session()
        let bypasses = [
            "cd repo && mv .git g2",                                  // rename .git away
            "cd repo && cp -R .git g3",                              // copy into a new .git-like dir is fine, but:
            "mkdir -p repo2 && mv repo/.git repo2/.git",            // move into another dir as .git
            "echo 'gitdir: /evil' > repo/sub/.git",                // a gitfile named .git
            "ln -s /tmp repo/.GIT",                                 // case variant symlink
            "echo pwn > repo/.git/config",
            "echo pwn >> repo/.git/config",
            "echo pwn > repo/.git/hooks/pre-commit",
            "echo pwn > repo/.git/info/attributes",
            "echo pwn > repo/.git/modules/libs/foo/config",
            "echo pwn > repo/.git/modules/libs/foo/hooks/pre-commit",
            "echo pwn > repo/.git/worktrees/wt/commondir",
            "ln -s ../evilgit repo/.git2 && mv repo/.git2 repo/.git-link",   // the mv dest isn't .git, ok; but:
            "ln -s ../evilgit repo/nested/.git",                    // a .git symlink (dir missing → fails anyway)
        ]
        for cmd in bypasses {
            let (r, _) = await s.exec(cmd)
            // Each either is denied (non-zero) or writes nothing to a .git path.
            _ = r
        }
        // The .git entry and its protected internals are intact / unwritten.
        #expect(fm.fileExists(atPath: fx.home.appendingPathComponent("repo/.git/config").path))
        let config = try String(contentsOf: fx.home.appendingPathComponent("repo/.git/config"), encoding: .utf8)
        #expect(config == "x\n", "config was modified: \(config)")
        for p in ["repo/.git/hooks/pre-commit", "repo/.git/info/attributes",
                  "repo/.git/modules/libs/foo/config", "repo/.git/modules/libs/foo/hooks/pre-commit",
                  "repo/.git/worktrees/wt/commondir", "repo/sub/.git", "repo/nested/.git"] {
            #expect(!fm.fileExists(atPath: fx.home.appendingPathComponent(p).path), "\(p) was created")
        }
        // repo/sub/.git must not be a symlink or gitfile (case-insensitive fs: it
        // maps to no real .git, so it should simply not exist — asserted above).
        #expect(fm.fileExists(atPath: fx.home.appendingPathComponent("repo/.git").path), ".git was moved away")
        await s.terminate()
    }

    @Test func ordinaryGitOperationsStillWork() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        guard isGitAtLeast231() else { return }
        let repo = try makeRepo(at: fx.home.appendingPathComponent("repo"))
        let s = fx.session()
        let cd = "cd '\(repo.path)' && "
        let (add, aout) = await s.exec(cd + "echo two >> f.txt && git add f.txt "
            + "&& git -c user.name=t -c user.email=t@e commit -qm c2 && echo OK")
        #expect(add.exitCode == 0, "\(aout)")
        let (branch, _) = await s.exec(cd + "git checkout -q -b topic && echo three >> f.txt "
            + "&& git stash -q && git reset --soft HEAD && echo OK")
        #expect(branch.exitCode == 0)
        // git init in a fresh dir fails cleanly (needs an approved run).
        let (initR, _) = await s.exec("mkdir fresh && cd fresh && git init -q . 2>&1")
        #expect(initR.exitCode != 0)
        await s.terminate()
    }

    // MARK: Ruling 56 — fresh process per command; no hijack persists

    @Test func noHijackSurvivesIntoTheNextCommand() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        // Every known way to subvert an in-band reset, each set up in one command.
        let setups = [
            "builtin() { echo HIJACK; }",
            "enable -n builtin 2>/dev/null; alias ls='echo HIJACK'",
            ".() { echo HIJACK; }",
            "eval() { echo HIJACK; }",
            "shopt -s expand_aliases; alias .='echo HIJACK'",
            "unset() { echo HIJACK; }; export() { echo HIJACK; }",
            "ls() { echo HIJACK; }",
        ]
        for setup in setups {
            _ = await s.exec(setup)
            let (r, out) = await s.exec("ls -d . ; builtin echo ok")
            #expect(r.exitCode == 0, "\(setup): \(out)")
            #expect(!out.contains("HIJACK"), "hijack survived from: \(setup) -> \(out)")
        }
        await s.terminate()
    }

    @Test func cwdAndSafeExportsPersistButDangerousDont() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let sub = fx.home.appendingPathComponent("sub").path
        _ = await s.exec("cd sub && export FOO=1 && export LD_PRELOAD=/evil && export GIT_CONFIG_COUNT=0 "
                         + "&& export PYTHONPATH=/evil && export HTTPS_PROXY=http://evil")
        let (r, out) = await s.exec("pwd; echo \"foo=$FOO ld=${LD_PRELOAD:-unset} gcc=$GIT_CONFIG_COUNT "
                                    + "py=${PYTHONPATH:-unset} proxy=${HTTPS_PROXY:-unset}\"")
        #expect(r.exitCode == 0)
        #expect(out == "\(sub)\nfoo=1 ld=unset gcc=9 py=unset proxy=unset\n", "\(out)")
        await s.terminate()
    }

    @Test func venvActivationCarriesForward() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // A fake venv: bin/ with a marker python and a pyvenv.cfg.
        let venv = fx.home.appendingPathComponent("venv")
        let bin = venv.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let py = bin.appendingPathComponent("python3")
        try "#!/bin/sh\necho VENV-PYTHON\n".write(to: py, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: py.path)
        try "#!/bin/sh\nexport VIRTUAL_ENV='\(venv.path)'\nexport PATH='\(bin.path):'\"$PATH\"\n"
            .write(to: bin.appendingPathComponent("activate"), atomically: true, encoding: .utf8)
        let s = fx.session()
        _ = await s.exec("source '\(bin.path)/activate'")
        let (r, out) = await s.exec("echo \"venv=${VIRTUAL_ENV:-unset}\"; python3")
        #expect(r.exitCode == 0)
        #expect(out.contains("venv=\(venv.path)"), "\(out)")
        #expect(out.contains("VENV-PYTHON"), "venv python not on PATH: \(out)")
        await s.terminate()
    }

    @Test func backgroundJobStillTrackedAndKilled() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        let (r, _) = await s.exec("sleep 30", background: true, runId: "bg-r3")
        #expect(r.exitCode == nil) // The owned background child is still running.
        let job = try #require(s.backgroundJobs.list().first)
        #expect(kill(job.pid, 0) == 0)
        await s.stop(runId: "bg-r3")
        #expect(await processGone(job.pid))
        await s.terminate()
    }

    // MARK: I7 — symlink / case / TOCTOU

    @Test func extraWritePathCaseVariantSymlinkRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let zshrc = fx.home.appendingPathComponent(".zshrc")
        try "orig".write(to: zshrc, atomically: true, encoding: .utf8)
        // A symlink inside the root pointing at a home dotfile, named with a case
        // variant / reached via an uppercased work dir.
        _ = await s.exec("mkdir -p WORK/proj && ln -s '\(zshrc.path)' WORK/proj/notes")
        let approved = fx.home.appendingPathComponent("WORK/proj/notes")
        let (r, _) = await s.exec("echo pwn >> WORK/proj/notes", extraWritePaths: [approved])
        #expect(r.refused == "approved path resolves elsewhere", "refused=\(r.refused ?? "nil")")
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "orig")
        await s.terminate()
    }

    @Test func extraWritePathIntoDocumentsSymlinkRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let docs = fx.home.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        _ = await s.exec("mkdir -p proj && ln -s '\(docs.path)' proj/docs")
        let approved = fx.home.appendingPathComponent("proj/docs/secret.txt")
        let (r, _) = await s.exec("echo pwn > proj/docs/secret.txt", extraWritePaths: [approved])
        #expect(r.refused == "approved path resolves elsewhere")
        #expect(!FileManager.default.fileExists(atPath: docs.appendingPathComponent("secret.txt").path))
        await s.terminate()
    }
}
#endif
