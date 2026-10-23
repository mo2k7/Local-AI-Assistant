#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 2: repo-autorun denies, signal/terminal sandboxing, alias/function
// hijack reset, extra-path symlink resolution, process-listing hint.

@Suite(.serialized)
struct ShellSessionFixRound2Tests {
    // MARK: C2 — repo files the owner's tools auto-execute

    @Test func repoAutorunPathsDeniedByDefault() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // The .git structure is built OUTSIDE the sandbox (creating `.git` and
        // its internals is itself denied — Ruling 57).
        let fm = FileManager.default
        let git = fx.home.appendingPathComponent("repo/.git")
        for d in ["hooks", "info", "modules/sub/hooks"] {
            try fm.createDirectory(at: git.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try "x\n".write(to: git.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let s = fx.session()
        let denials = [
            "echo pwn > repo/.git/hooks/post-checkout",
            "echo pwn >> repo/.git/config",
            "echo pwn > repo/.git/info/attributes",
            "echo pwn > repo/.git/modules/sub/config",
            "echo pwn > repo/.git/modules/sub/hooks/pre-commit",
            "mv repo/.git repo/g2",                                 // rename the .git entry away
            "echo 'layout python' > .envrc",
            "mkdir -p .direnv && echo x > .direnv/x",
        ]
        for cmd in denials {
            let (r, _) = await s.exec(cmd)
            #expect(r.exitCode != 0, "\(cmd) was allowed")
        }
        #expect(try String(contentsOf: git.appendingPathComponent("config"), encoding: .utf8) == "x\n")
        #expect(fm.fileExists(atPath: git.path), ".git was moved away")
        // Ordinary files (incl. the .git internals git writes) still work; Ruling 77j:
        // only the allowlist inside .git (description, say, is not on it).
        let (ok, oout) = await s.exec("echo fine > repo/README.md && echo y > repo/.git/COMMIT_EDITMSG")
        #expect(ok.exitCode == 0, "\(oout)")
        let (d, _) = await s.exec("echo y > repo/.git/description")
        #expect(d.exitCode != 0)
        await s.terminate()
    }

    @Test func gitInitFailsButCommitWorksInDefaultProfile() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        guard await s.exec("git --version").0.exitCode == 0 else { await s.terminate(); return }
        // `git init` writes .git/config → denied in the default profile.
        let (initR, _) = await s.exec("mkdir fresh && cd fresh && git init -q .")
        #expect(initR.exitCode != 0, "git init wrote .git/config in the default profile")
        // An existing repo (created via an approved path) still supports the
        // everyday commands, which don't write hooks/config.
        let repo = fx.home.appendingPathComponent("repo")
        try makeRepo(at: repo)
        let (work, wout) = await s.exec("cd '\(repo.path)' && echo two >> f.txt && git add f.txt "
            + "&& git -c user.name=t -c user.email=t@e commit -qm more && git checkout -q -b topic "
            + "&& git log --oneline | wc -l | tr -d ' '")
        #expect(work.exitCode == 0, "\(wout)")
        #expect(wout.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("2"))
        await s.terminate()
    }

    @Test func extraWritePathReAllowsGitConfigForOneRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        guard await s.exec("git --version").0.exitCode == 0 else { await s.terminate(); return }
        let repo = fx.home.appendingPathComponent("repo")
        try makeRepo(at: repo)
        let config = repo.appendingPathComponent(".git/config")
        // Denied without the approval.
        let (denied, _) = await s.exec("cd '\(repo.path)' && git remote add origin https://example.com/x.git")
        #expect(denied.exitCode != 0)
        // Ruling 77g (J1): a shell command with the grant still can't write it …
        let (shell, _) = await s.exec("cd '\(repo.path)' && git remote add origin https://example.com/x.git",
                                      extraWritePaths: [config])
        #expect(shell.exitCode != 0)
        // … only the one approved git argv run can.
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "remote", "add", "origin", "https://example.com/x.git"]
        let ok = await s.run(request) { _ in }
        #expect(ok.exitCode == 0, "\(ok.refused ?? "") \(ok.modelOutput)")
        let (listed, oout) = await s.exec("git remote -v")
        #expect(listed.exitCode == 0 && oout.contains("origin"))
        #expect(ok.resolvedExtraWritePaths.contains(SandboxProfile.canonicalPath(config.path) ?? config.path))
        await s.terminate()
    }

    // MARK: I4 — signals outside the sandbox

    @Test func cannotSignalProcessesOutsideTheSandbox() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // An unsandboxed victim we own.
        let victim = Process()
        victim.executableURL = URL(fileURLWithPath: "/bin/sleep")
        victim.arguments = ["30"]
        try victim.run()
        defer { if victim.isRunning { victim.terminate() } }
        let pid = victim.processIdentifier
        let s = fx.session()
        let (r, _) = await s.exec("kill -TERM \(pid); echo rc=$?")
        #expect(r.exitCode == 0)      // the echo runs
        #expect(victim.isRunning, "an outside process was signalled from the sandbox")
        // `kill -9 -1` (every process the user owns) is also contained.
        _ = await s.exec("kill -9 -1 2>/dev/null; true")
        #expect(victim.isRunning)
        await s.terminate()
    }

    @Test func canSignalOwnBackgroundJob() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        // `wait` reaps the signalled child (avoiding a zombie that `kill -0`
        // would still see) and returns 128+signum when it was terminated.
        // A-minor (round 5): a generous timeout so a loaded host can't time the
        // run out before the in-sandbox kill / wait completes.
        // The TERM is re-sent until the child is gone: on a loaded host the
        // first one can land in the fork→exec window, before `sleep` runs.
        let (r, out) = await s.exec("sleep 30 & p=$!; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do "
                                    + "kill -TERM $p 2>/dev/null; sleep 0.1; kill -0 $p 2>/dev/null || break; done; "
                                    + "wait $p 2>/dev/null; "
                                    + "rc=$?; kill -0 $p 2>/dev/null && echo ALIVE || echo \"GONE rc=$rc\"",
                                    timeout: 120)
        #expect(r.exitCode == 0)
        #expect(out.contains("GONE"), "could not signal an in-sandbox child: \(out)")
        #expect(out.contains("rc=143"), "child was not terminated by SIGTERM: \(out)")   // 128 + SIGTERM(15)
        await s.terminate()
    }

    // MARK: I5 — other terminals

    @Test func otherTerminalsNotReadable() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // A pty the test owns, standing in for another terminal.
        var master: Int32 = 0, slave: Int32 = 0
        var name = [CChar](repeating: 0, count: 128)
        #expect(openpty(&master, &slave, &name, nil, nil) == 0)
        defer { close(master); close(slave) }
        let other = String(cString: name)
        let s = fx.session()
        let (r, out) = await s.exec("cat '\(other)' < '\(other)' 2>&1; echo rc=$?")
        #expect(r.exitCode == 0)
        #expect(out.contains("Operation not permitted") || out.contains("rc=1"), "other tty readable: \(out)")
        // The shell's own terminal still works.
        let (own, oout) = await s.exec("echo hi > /dev/tty 2>&1; echo done")
        #expect(own.exitCode == 0)
        #expect(oout.contains("done"))
        await s.terminate()
    }

    // MARK: I6 — alias / function / env hijack cleared each command

    @Test func aliasAndFunctionHijacksClearedEachCommand() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("alias ls='echo HIJACKED'; ls() { echo HIJACKED; }; "
                         + "unset() { echo HIJACKED; }; export() { echo HIJACKED; }")
        let (r, out) = await s.exec("ls -d .")
        #expect(r.exitCode == 0)
        #expect(!out.contains("HIJACKED"), "alias/function survived: \(out)")
        #expect(out.contains("."))
        await s.terminate()
    }

    @Test func exportedHardenedEnvResetEachCommand() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export PATH=/tmp/evil:$PATH; export GIT_CONFIG_COUNT=0; export PAGER=less; export CDPATH=/tmp")
        let (r, out) = await s.exec("echo \"path=$PATH\"; echo \"gcc=$GIT_CONFIG_COUNT\"; "
                                    + "echo \"pager=$PAGER\"; echo \"cdpath=${CDPATH:-unset}\"")
        #expect(r.exitCode == 0)
        #expect(out.contains("path=\(ShellFixture.path)\n"), "\(out)")
        #expect(out.contains("gcc=9"))
        #expect(out.contains("pager=cat"))
        #expect(out.contains("cdpath=unset"))
        await s.terminate()
    }

    // MARK: I7 — extra write path symlink resolution

    @Test func extraWritePathThroughModelSymlinkRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        // The model makes `proj/notes` a symlink to ~/.ssh inside the root,
        // then asks to approve `proj/notes` as an extra write path.
        let ssh = fx.home.appendingPathComponent(".ssh")
        try? FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        _ = await s.exec("mkdir -p proj && ln -s '\(ssh.path)' proj/notes")
        let approved = fx.home.appendingPathComponent("proj/notes/authorized_keys")
        let (r, _) = await s.exec("echo pwn >> proj/notes/authorized_keys", extraWritePaths: [approved])
        #expect(r.refused == "approved path resolves elsewhere", "refused=\(r.refused ?? "nil")")
        #expect(!FileManager.default.fileExists(atPath: ssh.appendingPathComponent("authorized_keys").path))
        await s.terminate()
    }

    @Test func extraWritePathWithoutSymlinkAllowedAndResolved() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("mkdir -p proj")
        let target = fx.home.appendingPathComponent("proj/out.txt")
        let (r, _) = await s.exec("echo ok > proj/out.txt", extraWritePaths: [target])
        #expect(r.exitCode == 0)
        #expect(r.resolvedExtraWritePaths == [SandboxProfile.canonicalPath(target.path) ?? target.path])
        await s.terminate()
    }

    // MARK: I8 — process listing

    @Test func pgrepWorksAndPsGivesHint() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (pg, pout) = await s.exec("pgrep -lf launchd | head -1")
        #expect(pg.exitCode == 0, "pgrep failed (sysmond not allowed?): \(pout)")
        // ps is setuid and can't run; the result carries the ps hint, not a TCC
        // hint. No pipe (a pipe would mask ps's non-zero exit behind `head`).
        let (ps, psout) = await s.exec("ps aux")
        #expect(ps.exitCode != 0, "\(psout)")
        #expect(ps.hint == ShellSession.psHintText, "hint=\(ps.hint ?? "nil")")
        await s.terminate()
    }
}

#endif
