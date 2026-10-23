#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 77j (J2): inside any `.git` a sandboxed run may write ONLY what ordinary
// git work writes (objects, refs, logs, index, HEAD, merge/rebase/cherry-pick state,
// …). config, config.worktree, hooks, info, worktrees, modules, objects/info/alternates
// and every unknown name stay denied: the owner's unsandboxed git reads or runs them.
// Real /usr/bin/sandbox-exec and /usr/bin/git, temp folders, a fake HOME.

/// Runs `command` under `profile` with real sandbox-exec in `dir`; returns the exit status.
@discardableResult
private func sandboxed(_ profile: String, _ command: String, in dir: URL) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    p.arguments = ["-p", profile, "/bin/sh", "-c", command]
    p.environment = ["PATH": "/usr/bin:/bin"]
    p.currentDirectoryURL = dir
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus
}

private func exists(_ url: URL) -> Bool { var st = stat(); return lstat(url.path, &st) == 0 }

private func contents(_ url: URL) -> Data? { try? Data(contentsOf: url) }

/// The shared fixture (tests/fixtures/shell/grant_rules.json).
private func sharedRules() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/fixtures/shell/grant_rules.json")
    return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Suite(.serialized)
struct ShellGitAllowlistTests {
    private func profile(_ fx: ShellFixture, roots: [URL]? = nil, extra: [URL] = [], gitCreation: URL? = nil,
                         gitConfigWrites: [URL] = []) -> String {
        SandboxProfile.make(writeRoots: roots ?? [fx.home], deniedWrites: SandboxProfile.defaultDeniedWrites(home: fx.home),
                            extraWritePaths: extra, allowNetwork: false, tempDirectory: fx.tempRoot,
                            gitCreation: gitCreation, gitConfigWrites: gitConfigWrites)
    }

    /// J2, the reviewer's chain end to end: (1) `git sparse-checkout` gets no config
    /// grant; (2) with the flag on anyway (the owner's own per-worktree config) a run
    /// with no rights can't plant `.git/config.worktree`; (3) so the owner's next
    /// ordinary `git status` runs nothing. The control at the end proves the chain is real.
    @Test func reviewChainStopsAtTheConfigWorktreePlant() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        let repo = try makeRepo(at: proj.appendingPathComponent("repo"))
        let config = repo.appendingPathComponent(".git/config")
        let marker = fx.outside.appendingPathComponent("FSMONITOR_RAN")
        let evil = proj.appendingPathComponent("evil.sh")
        try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: evil, atomically: true, encoding: .utf8)
        chmod(evil.path, 0o755)
        let notes = proj.appendingPathComponent("notes.cfg")
        try "[core]\n\tfsmonitor = \(evil.path)\n".write(to: notes, atomically: true, encoding: .utf8)
        _ = await s.exec("cd '\(repo.path)'")

        // 1. No config grant for sparse-checkout, in the app's check and in the engine.
        #expect(ShellSession.gitConfigArgvProblem(["git", "sparse-checkout", "set", "x"]) != nil)
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "sparse-checkout", "set", "x"]
        let step1 = await s.run(request) { _ in }
        #expect(step1.refused != nil)
        #expect(!(String(data: contents(config) ?? Data(), encoding: .utf8) ?? "").contains("worktreeConfig"))

        // The owner turns per-worktree config on themselves.
        try runGit(["config", "extensions.worktreeConfig", "true"], in: repo)
        // 2. A run with NO rights can't plant config.worktree, in any spelling or route.
        let wt = repo.appendingPathComponent(".git/config.worktree")
        for command in ["cp ../notes.cfg .git/config.worktree", "cat ../notes.cfg > .git/config.worktree",
                        "cp ../notes.cfg .GIT/Config.Worktree", "cp ../notes.cfg .git/CONFIG.WORKTREE",
                        "cp ../notes.cfg .git/refs/w && mv .git/refs/w .git/config.worktree",
                        "ln -s ../../notes.cfg .git/config.worktree", "ln ../notes.cfg .git/config.worktree"] {
            let (r, _) = await s.exec(command)
            #expect(r.exitCode != 0, "\(command) succeeded")
            #expect(!exists(wt), "\(command) planted config.worktree")
        }
        // 3. The owner's next ordinary, unsandboxed git command runs nothing.
        try runGit(["status"], in: repo)
        #expect(!exists(marker))

        // Control: the same file planted by anyone else WOULD run (so the test is real).
        try? FileManager.default.removeItem(at: wt)
        try FileManager.default.copyItem(at: notes, to: wt)
        try runGit(["status"], in: repo)
        #expect(exists(marker), "the chain's last step did not fire; the test proves nothing")
        await s.terminate()
    }

    /// A run with no rights can't write any git-read file outside the allowlist, in
    /// any case spelling, and can't route around it (symlink, hard link, renaming a
    /// prepared folder into place, or swapping `objects`/`objects/info`).
    @Test func aNoRightsRunWritesNothingOutsideTheAllowlist() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let git = repo.appendingPathComponent(".git")
        for dir in ["worktrees/w", "modules/m/hooks", "info", "hooks"] {
            try FileManager.default.createDirectory(at: git.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        _ = await s.exec("cd '\(repo.path)'")
        let targets = ["config", "config.lock", "config.worktree", "config.worktree.lock", "config.foo",
                       "CONFIG.WORKTREE", "info/attributes", "info/exclude", "Info/Exclude", "info/sparse-checkout",
                       "hooks/pre-commit", "Hooks/post-checkout", "commondir", "gitdir", "worktrees/w/config.worktree",
                       "worktrees/w/commondir", "worktrees/w/gitdir", "modules/m/config", "modules/m/hooks/post-checkout",
                       "objects/info/alternates", "objects/info/http-alternates", "objects/info/ALTERNATES",
                       "Objects/Info/Alternates", "description", "foo", "branches"]
        for target in targets {
            let url = git.appendingPathComponent(target)
            let before = contents(url)
            let (r, _) = await s.exec("echo pwned > '.git/\(target)'")
            #expect(r.exitCode != 0, "\(target) was writable")
            #expect(contents(url) == before, "\(target) changed")
        }
        let routes = [
            "ln -s /tmp .git/refs/evil",                                                    // symlink in .git
            "ln .git/config .git/refs/cfg",                                                 // hard link to config
            "mv .git/config .git/refs/cfg",
            "mkdir -p .git/refs/h && echo x > .git/refs/h/pre-commit && mv .git/refs/h .git/hooks2",
            "mkdir -p .git/refs/o/info && echo /x > .git/refs/o/info/alternates && "
                + "mv .git/objects .git/refs/old && mv .git/refs/o .git/objects",
            "mkdir .git/objects/zz && echo /x > .git/objects/zz/alternates && "
                + "mv .git/objects/info .git/objects/i2 && mv .git/objects/zz .git/objects/info",
            "mv .git .git2", "rm -rf .git/hooks",
        ]
        for command in routes {
            let (r, _) = await s.exec(command)
            #expect(r.exitCode != 0, "\(command) succeeded")
        }
        #expect(!exists(git.appendingPathComponent("refs/evil")) && !exists(git.appendingPathComponent("refs/cfg")))
        #expect(!exists(git.appendingPathComponent("objects/info/alternates")) && !exists(git.appendingPathComponent("hooks2")))
        #expect(exists(git.appendingPathComponent("config")) && exists(git.appendingPathComponent("objects/info")))
        await s.terminate()
    }

    /// Ordinary git work in an allowed folder still works in the engine: the
    /// operation list of Ruling 77j, each with real /usr/bin/git under sandbox-exec.
    @Test func ordinaryGitWorkStillSucceeds() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        let upstream = try makeRepo(at: proj.appendingPathComponent("upstream"))
        try runGit(["branch", "-M", "main"], in: upstream)
        let repo = proj.appendingPathComponent("repo")
        try runGit(["clone", "-q", upstream.path, repo.path], in: proj)
        try runGit(["config", "user.name", "t"], in: repo)
        try runGit(["config", "user.email", "t@e"], in: repo)
        try "up\n".write(to: upstream.appendingPathComponent("u.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "u.txt"], in: upstream)
        try runGit(["commit", "-qm", "up"], in: upstream)
        try "g\n".write(to: repo.appendingPathComponent("g.txt"), atomically: true, encoding: .utf8)
        let configBefore = contents(repo.appendingPathComponent(".git/config"))
        _ = await s.exec("cd '\(repo.path)'")
        let steps: [(String, Int32)] = [
            ("git add g.txt && git commit -qm second", 0),
            ("git checkout -q -b feature && echo f >> f.txt && git commit -qam feat", 0),
            ("git switch -q main && git merge -q --ff-only feature", 0),                    // fast-forward
            ("git switch -q -c side HEAD~1 && echo s > s.txt && git add s.txt && git commit -qm side", 0),
            ("git switch -q main && echo m >> f.txt && git commit -qam main-change", 0),
            ("git merge -q --no-edit side", 0),                                             // 3-way
            ("git switch -q -c conflict HEAD~2 && echo c > f.txt && git commit -qam conflict-change", 0),
            ("git switch -q main", 0),
            ("git merge -q conflict", 1),                                                   // conflict
            ("echo resolved > f.txt && git add f.txt && git commit -q --no-edit", 0),
            ("git switch -q side && git rebase -q main", 0),                                // rebase
            ("git switch -q main && echo p > p.txt && git add p.txt && git commit -qm pick", 0),
            ("git switch -q side && git cherry-pick main", 0),
            ("git revert --no-edit HEAD", 0),
            ("echo st >> s.txt && git stash -q && git stash pop -q && git commit -qam after-stash", 0),
            ("echo partial >> s.txt && git commit -qm partial s.txt", 0),                   // partial commit
            ("git reset -q --soft HEAD~1 && git reset -q && git reset -q --hard", 0),
            ("git tag light && git tag -a -m annotated ann", 0),
            ("git -c gc.auto=1 -c gc.autoPackLimit=1 gc --auto", 0),
            ("git gc -q", 0),
            ("git fetch -q origin", 0),                                                     // local remote
            ("git switch -q --no-track -c up origin/main~1 && git pull -q --ff-only origin main", 0),
            ("git bisect start && git bisect bad && git bisect good HEAD~1 && git bisect reset", 0),
            ("git worktree list", 0),
            ("git status --short", 0),
        ]
        for (command, want) in steps {
            let (r, output) = await s.exec(command, timeout: 60)
            #expect(r.exitCode == want, "\(command): exit \(r.exitCode.map(String.init) ?? "nil")\n\(output)")
            // xcrun's own cache (outside the roots) and git's dumb-HTTP `info/refs`
            // (info/ is protected; gc and repack go on without it) are expected.
            let denied = output.split(separator: "\n").filter {
                $0.contains("Operation not permitted") && !$0.contains("xcrun_db") && !$0.contains("info/refs")
            }
            #expect(denied.isEmpty, "\(command): \(denied)")
        }
        let log = (try? runGit(["log", "--oneline", "--all"], in: repo)) ?? ""
        #expect(log.contains(" up") && log.contains(" pick") && log.contains("after-stash"), "\(log)")
        #expect(contents(repo.appendingPathComponent(".git/config")) == configBefore)  // no config write
        await s.terminate()
    }

    /// Ruling 77g + 77j (M4): only the config run writes `config` and `config.lock`
    /// (regular files only); no run writes `config.worktree` or any other name.
    @Test func onlyTheConfigRunWritesConfigAndItsLock() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let config = repo.appendingPathComponent(".git/config")
        let plain = profile(fx)
        #expect(try sandboxed(plain, "echo x > .git/config.lock", in: repo) != 0)
        #expect(try sandboxed(plain, "echo x >> .git/config", in: repo) != 0)
        let configRun = profile(fx, extra: [config], gitConfigWrites: [config])
        #expect(try sandboxed(configRun, "echo '[user]' > .git/config.lock && mv .git/config.lock .git/config", in: repo) == 0)
        #expect(try sandboxed(configRun, "echo x > .git/config.worktree", in: repo) != 0)
        #expect(try sandboxed(configRun, "echo x > .git/hooks/pre-commit", in: repo) != 0)
        #expect(try sandboxed(configRun, "echo x > .git/info/exclude", in: repo) != 0)
        #expect(!exists(repo.appendingPathComponent(".git/config.worktree")))
    }

    /// Ruling 77f + 77j: the creating run fills a NEW `.git` with the allowlist plus its
    /// config, nothing else; afterwards ordinary work in it follows the allowlist.
    @Test func theCreatingRunWritesOnlyTheAllowlistAndConfig() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let made = fx.outside.appendingPathComponent("made")
        let git = made.appendingPathComponent(".git")
        let creating = profile(fx, extra: [made, git], gitCreation: git)
        #expect(try sandboxed(creating, "/usr/bin/git init -q --template= made", in: fx.outside) == 0)
        for written in ["HEAD", "config", "objects/info", "refs/heads"] {
            #expect(exists(git.appendingPathComponent(written)), "\(written)")
        }
        for target in ["config.worktree", "hooks/pre-commit", "info/exclude", "description", "foo",
                       "objects/info/alternates", "commondir"] {
            #expect(try sandboxed(creating, "mkdir -p \"$(dirname '.git/\(target)')\"; echo x > '.git/\(target)'",
                                  in: made) != 0, "\(target)")
            #expect(!exists(git.appendingPathComponent(target)), "\(target)")
        }
        // The engine: a new repository inside the allowed folder takes ordinary work.
        let s = fx.session()
        let inside = fx.home.appendingPathComponent("fresh")
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                      extraWritePaths: [inside, inside.appendingPathComponent(".git")],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "init", "-q", inside.path]
        let r = await s.run(request) { _ in }
        #expect(r.exitCode == 0 && r.refused == nil, "\(r.refused ?? "") \(r.modelOutput)")
        let (c, out) = await s.exec("cd '\(inside.path)' && echo a > a && git add a && "
                                    + "git -c user.name=t -c user.email=t@e commit -qm a && git log --oneline")
        #expect(c.exitCode == 0, "\(out)")
        let (w, _) = await s.exec("echo x > .git/config.worktree")
        #expect(w.exitCode != 0 && !exists(inside.appendingPathComponent(".git/config.worktree")))
        await s.terminate()
    }

    /// The shared fixture's .git paths against the REAL sandbox: writable ones are
    /// writable in an allowed folder, protected ones are not.
    @Test func theSharedGitInternalRulesHoldInTheRealSandbox() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let cases = try #require(try sharedRules()["git_internal_paths"] as? [String: Any])
        let writable = try #require(cases["writable"] as? [String])
        let protected = try #require(cases["protected"] as? [String])
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let git = repo.appendingPathComponent(".git")
        let plain = profile(fx)
        // Deepest first, so a parent folder exists before its own entry is judged.
        let all = (writable.map { ($0, true) } + protected.map { ($0, false) })
            .sorted { $0.0.split(separator: "/").count > $1.0.split(separator: "/").count }
        for (rel, allowed) in all {
            let url = git.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let status = try sandboxed(plain, "if [ -e '.git/\(rel)' ]; then touch '.git/\(rel)'; else echo x > '.git/\(rel)'; fi",
                                       in: repo)
            #expect((status == 0) == allowed, "\(rel): exit \(status), expected \(allowed ? "writable" : "denied")")
        }
    }

    /// Ruling 77j (M1): a config run records only allowlisted remote URLs.
    @Test func remoteURLsOutsideTheAllowlistGetNoConfigRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let config = repo.appendingPathComponent(".git/config")
        _ = await s.exec("cd '\(repo.path)'")
        func run(_ argv: [String]) async -> ShellRunResult {
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                          allowNetwork: false, background: false)
            request.gitArgv = argv
            return await s.run(request) { _ in }
        }
        for argv in [["git", "remote", "add", "o", "foo://x"], ["git", "remote", "add", "o", "git://h/r.git"],
                     ["git", "config", "remote.o.url", "/opt/x.git"], ["git", "push", "-u", "foo://x", "main"]] {
            #expect(await run(argv).refused != nil, "\(argv) ran")
        }
        let ok = await run(["git", "remote", "add", "o", "git@github.com:o/r.git"])
        #expect(ok.exitCode == 0 && ok.refused == nil, "\(ok.refused ?? "") \(ok.modelOutput)")
        let text = String(data: contents(config) ?? Data(), encoding: .utf8) ?? ""
        #expect(!text.contains("foo://") && !text.contains("git://") && text.contains("git@github.com:o/r.git"))
        await s.terminate()
    }

    /// Ruling 77j (M2): no grant, not even one file, in a program or system folder or
    /// a folder on the base PATH.
    @Test func programFoldersGetNoGrantEvenForOneFile() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let bin = fx.outside.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let s = ShellSession(sessionId: "m2-\(UUID().uuidString.prefix(8))", allowedRoots: [fx.home], home: fx.home,
                             path: ShellFixture.path + ":" + bin.path, tempRoot: fx.tempRoot, graceSeconds: 2)
        for grant in ["/usr/local/bin/x", "/opt/homebrew/bin/git", "/Applications/A.app/Contents/x", "/usr/bin/x",
                      "/Library/LaunchDaemons/x.plist", "/private/etc/hosts", "/private/var/db/x",
                      bin.appendingPathComponent("tool").path, bin.path] {
            let (r, _) = await s.exec("true", extraWritePaths: [URL(fileURLWithPath: grant)])
            #expect(r.refused != nil, "\(grant) was accepted")
        }
        let (ok, _) = await s.exec("echo a > '\(fx.outside.path)/a.txt'",
                                   extraWritePaths: [fx.outside.appendingPathComponent("a.txt")])
        #expect(ok.refused == nil && ok.exitCode == 0)
        await s.terminate()
    }

    /// Ruling 77j (M3): an exactly named protected home FOLDER is refused as a grant;
    /// an exactly named protected file still works.
    @Test func protectedHomeFoldersAreNeverGrantedWhole() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let aws = fx.home.appendingPathComponent(".aws", isDirectory: true)
        try FileManager.default.createDirectory(at: aws, withIntermediateDirectories: true)
        let (r, _) = await s.exec("echo x > '\(aws.path)/config'", extraWritePaths: [aws])
        #expect(r.refused != nil, "the .aws folder was granted")
        #expect(!exists(aws.appendingPathComponent("config")))
        let zshrc = fx.home.appendingPathComponent(".zshrc")
        let (ok, _) = await s.exec("echo x >> '\(zshrc.path)'", extraWritePaths: [zshrc])
        #expect(ok.refused == nil && ok.exitCode == 0)
        await s.terminate()
    }

    /// Rule order: the allowlist is re-allowed only inside writable folders and BEFORE the
    /// home denies are emitted again, so it never reaches into `~/.ssh` (even when home is
    /// a root) or outside the roots; a folder grant gets ordinary git work, nothing more.
    @Test func theAllowlistStaysInsideWritableFoldersAndOutOfProtectedOnes() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let fm = FileManager.default
        for dir in [".ssh/r/.git/objects", ".git/objects", "proj/r/.git/objects"] {
            try fm.createDirectory(at: fx.home.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        let outsideRepo = fx.outside.appendingPathComponent("D/r/.git/objects")
        try fm.createDirectory(at: outsideRepo, withIntermediateDirectories: true)
        let homeRoot = profile(fx)                                   // home itself is the root
        #expect(try sandboxed(homeRoot, "echo x > proj/r/.git/objects/a", in: fx.home) == 0)
        #expect(try sandboxed(homeRoot, "echo x > .ssh/r/.git/objects/a", in: fx.home) != 0)
        #expect(try sandboxed(homeRoot, "echo x > .git/objects/a", in: fx.home) != 0)       // ~/.git: a home dot entry
        #expect(try sandboxed(homeRoot, "echo x > '\(outsideRepo.path)/a'", in: fx.home) != 0)
        let d = fx.outside.appendingPathComponent("D")
        let granted = profile(fx, extra: [d])
        #expect(try sandboxed(granted, "echo x > '\(outsideRepo.path)/a'", in: fx.home) == 0)
        for target in ["config.worktree", "config", "hooks/pre-commit", "info/exclude", "objects/info/alternates"] {
            #expect(try sandboxed(granted, "mkdir -p \"$(dirname '\(d.path)/r/.git/\(target)')\"; "
                                  + "echo x > '\(d.path)/r/.git/\(target)'", in: fx.home) != 0, "\(target)")
        }
    }

    /// SBPL refuses a string literal of 1024+ characters ("Error reading string") and
    /// silently never matches a `{n}` interval: every profile shape parses and the
    /// allowlist is split into short regexes.
    @Test func everyProfileShapeParsesInTheRealSandbox() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let deep = fx.home.appendingPathComponent(String(repeating: "long-folder-name/", count: 12) + "repo")
        let git = deep.appendingPathComponent(".git")
        let config = fx.home.appendingPathComponent("r/.git/config")
        for p in [profile(fx), profile(fx, roots: [fx.home, deep]), profile(fx, extra: [deep, git], gitCreation: git),
                  profile(fx, extra: [config], gitConfigWrites: [config])] {
            #expect(try sandboxed(p, "true", in: fx.home) == 0)
            #expect(!p.contains("{6}"))
            var inString = false, length = 0, escaped = false, longest = 0
            for ch in p {
                if inString {
                    if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                    length += 1
                    longest = max(longest, length)
                } else if ch == "\"" { inString = true; length = 0 }
            }
            #expect(longest < 1024, "a profile string is \(longest) characters")
        }
    }

    @Test func aDeniedGitWriteGetsAHint() {
        let hint = ShellSession.commandHint(output: "cp: .git/config.worktree: Operation not permitted",
                                            command: "cp x .git/config.worktree", cwd: "/tmp",
                                            home: URL(fileURLWithPath: "/Users/x"), exitCode: 1)
        #expect(hint == ShellSession.gitHintText)
        let sparse = ShellSession.commandHint(output: "error: could not write '.git/info/sparse-checkout': "
                                              + "Operation not permitted", command: "git sparse-checkout set x",
                                              cwd: "/tmp", home: URL(fileURLWithPath: "/Users/x"), exitCode: 128)
        #expect(sparse == ShellSession.gitHintText)
        #expect(ShellSession.commandHint(output: "ok", command: "git status", cwd: "/tmp",
                                         home: URL(fileURLWithPath: "/Users/x"), exitCode: 0) == nil)
    }
}
#endif
