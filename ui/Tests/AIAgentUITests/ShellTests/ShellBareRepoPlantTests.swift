#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Final fix wave S, fix round 1, against real /usr/bin/sandbox-exec and /usr/bin/git:
// - Ruling 84a: no run may create or write a `HEAD` outside a git folder, so a run can't
//   break `.git` and plant a bare repository (HEAD, objects/, refs/, config) in a working
//   copy whose config the owner's own git would then read;
// - Ruling 84c: inside `~/Library/Mobile Documents` and `~/Library/CloudStorage` a grant
//   is an ordinary one, and the `.git`, auto-run and HEAD denies still apply there.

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

private func contents(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

/// Any entry named HEAD (any case) directly in `dir`.
private func plantedHead(in dir: URL) -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains { $0.lowercased() == "head" }
}

private func mkdirs(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

@Suite(.serialized)
struct ShellBareRepoPlantTests {
    /// The reported chain end to end: a run with no rights breaks `.git` with allowlisted
    /// writes and builds a bare repository at the top of the working copy. Its HEAD fails
    /// with EPERM in every spelling and route, so the owner's git never reads the working
    /// copy as a repository and the planted alias never runs. The control at the end
    /// proves the chain is real.
    @Test func aNoRightsRunCantTurnAWorkingCopyIntoABareRepository() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let marker = fx.outside.appendingPathComponent("ALIAS_RAN")
        _ = await s.exec("cd '\(repo.path)'")

        // 1. Break `.git` with an allowlisted write (it succeeds: the chain's start is real).
        // (84a addendum: removing `.git/refs` itself is denied now.)
        let (broke, brokeOut) = await s.exec("echo garbage > .git/HEAD")
        #expect(broke.exitCode == 0, "\(brokeOut)")
        let (refs, _) = await s.exec("rm -rf .git/refs")
        #expect(refs.exitCode != 0 && exists(repo.appendingPathComponent(".git/refs")))
        // 2. The rest of a bare repository at the top of the working copy (ordinary files).
        let (rest, restOut) = await s.exec(
            "mkdir -p objects refs/heads && printf '[alias]\\n\\tst = !touch \(marker.path)\\n' > config")
        #expect(rest.exitCode == 0, "\(restOut)")
        // 3. Its HEAD, in every spelling and by every route, fails with EPERM.
        for command in ["printf 'ref: refs/heads/main\\n' > HEAD", "printf 'ref: refs/heads/main\\n' > head",
                        "printf 'ref: refs/heads/main\\n' > Head", "printf 'ref: refs/heads/main\\n' >> hEaD",
                        "mkdir HEAD", "ln -s .git/HEAD HEAD", "echo x > h1 && mv h1 HEAD",
                        "echo x > h2 && ln h2 HEAD", "cp config HEAD", "mkdir d && echo x > d/HEAD"] {
            let (r, out) = await s.exec(command)
            #expect(r.exitCode != 0, "\(command) succeeded")
            #expect(out.contains("Operation not permitted"), "\(command): \(out)")
            #expect(!plantedHead(in: repo), "\(command) planted a HEAD")
        }
        #expect(!exists(repo.appendingPathComponent("d/HEAD")))
        // 4. The owner's plain `git rev-parse --git-dir` never prints `.` there.
        let gitDir = try runGit(["rev-parse", "--git-dir"], in: repo)
        #expect(gitDir.trimmingCharacters(in: .whitespacesAndNewlines) != ".", "\(gitDir)")
        // 5. The planted `!` alias never runs.
        _ = try runGit(["st"], in: repo)
        #expect(!exists(marker))

        // Control: the same HEAD planted by anyone else makes the chain fire.
        try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent("HEAD"), atomically: false, encoding: .utf8)
        #expect(try runGit(["rev-parse", "--git-dir"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines) == ".")
        _ = try runGit(["st"], in: repo)
        #expect(exists(marker), "the chain's last step did not fire; the test proves nothing")
        await s.terminate()
    }

    /// Every kind of run (no rights, a folder grant, the network, `open`, a git config run, a
    /// git init run) is denied a HEAD outside a git folder, the deny comes after every allow,
    /// and ordinary names and git's own HEAD still work.
    @Test func everyKindOfRunIsDeniedAHeadOutsideGit() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let config = repo.appendingPathComponent(".git/config")
        let granted = fx.outside.appendingPathComponent("granted", isDirectory: true)
        try mkdirs(granted)
        let fresh = fx.home.appendingPathComponent("proj/fresh", isDirectory: true)
        func make(extra: [URL] = [], network: Bool = false, open: Bool = false, gitCreation: URL? = nil,
                  configs: [URL] = []) -> String {
            SandboxProfile.make(writeRoots: [fx.home], deniedWrites: SandboxProfile.defaultDeniedWrites(home: fx.home),
                                extraWritePaths: extra, allowNetwork: network, allowOpen: open,
                                tempDirectory: fx.tempRoot, gitCreation: gitCreation, gitConfigWrites: configs)
        }
        let kinds: [(String, String, [URL])] = [
            ("no rights", make(), [repo]),
            ("grant", make(extra: [granted]), [repo, granted]),
            ("network", make(network: true), [repo]),
            ("open", make(open: true), [repo]),
            ("config", make(extra: [config], configs: [config]), [repo]),
            ("init", make(extra: [fresh, fresh.appendingPathComponent(".git")],
                          gitCreation: fresh.appendingPathComponent(".git")), [repo, fresh]),
        ]
        try mkdirs(fresh)
        for (kind, profile, dirs) in kinds {
            // The deny is the last file-write rule but the session's control-folder deny.
            let lines = profile.split(separator: "\n").map(String.init)
            let head = try #require(lines.lastIndex(of: "(deny file-write* " + SandboxProfile.headDenyFilter + ")"), "\(kind)")
            #expect(lines.lastIndex { $0.hasPrefix("(allow file-write") }! < head, "\(kind)")
            for dir in dirs {
                for name in ["HEAD", "head", "Head", "sub/HEAD"] {
                    try mkdirs(dir.appendingPathComponent("sub"))
                    let status = try sandboxed(profile, "echo x > '\(dir.path)/\(name)'", in: dir)
                    #expect(status != 0, "\(kind): \(dir.lastPathComponent)/\(name) was writable")
                    #expect(!exists(dir.appendingPathComponent(name)), "\(kind): \(name)")
                }
                for name in ["head.txt", "HEADER", "HEAD.md", "ahead"] {
                    let url = dir.appendingPathComponent(name)
                    #expect(try sandboxed(profile, "echo x > '\(url.path)'", in: dir) == 0, "\(kind): \(name)")
                    try? FileManager.default.removeItem(at: url)
                }
            }
            // git's own HEAD inside `.git` is still written.
            #expect(try sandboxed(profile, "echo 'ref: refs/heads/main' > .git/HEAD", in: repo) == 0, "\(kind)")
        }
    }

    /// Ordinary work in a repository is unaffected (commit, branch, checkout, stash), and so
    /// are files named like HEAD.
    @Test func ordinaryRepositoryWorkIsUnaffected() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        _ = await s.exec("cd '\(repo.path)'")
        let (r, out) = await s.exec(
            "touch head.txt HEADER && mkdir -p heads && echo h > heads/HEAD.txt && git add -A && git commit -qm a && "
                + "git checkout -qb feature && echo b > b && git add b && git commit -qm b && git checkout -q - && "
                + "git merge -q --no-edit feature && echo c >> b && git stash -q && git stash pop -q && "
                + "git log --oneline | wc -l")
        #expect(r.exitCode == 0, "\(out)")
        #expect(out.contains("3"), "\(out)")
        await s.terminate()
    }

    /// 84a addendum: no folder that holds one of git's HEADs (`logs`, `refs`, `logs/refs`,
    /// `refs/remotes[/<r>]`, `logs/refs/remotes[/<r>]`) can be renamed out of a git folder
    /// (here or in a bare `*.git`, a worktree's or a submodule's git folder); ordinary git
    /// (commit, checkout, branch -d, pack-refs, rebase, gc, remote rename/remove) still works.
    @Test func foldersHoldingGitsHeadsCantBeRenamedOut() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        try runGit(["update-ref", "-m", "fetch", "refs/remotes/origin/main", "HEAD"], in: repo)
        try runGit(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: repo)
        try runGit(["remote", "add", "origin", "https://example.com/r.git"], in: repo)
        let bare = fx.home.appendingPathComponent("proj/srv/proj.git")
        try mkdirs(bare)
        try runGit(["init", "-q", "--bare", bare.path], in: fx.home)
        for dir in ["worktrees/w/logs", "modules/m/logs", "modules/m/refs/remotes/o"] {
            try mkdirs(repo.appendingPathComponent(".git/\(dir)"))
        }
        #expect(exists(repo.appendingPathComponent(".git/refs/remotes/origin/HEAD")))
        #expect(exists(repo.appendingPathComponent(".git/logs/refs/remotes/origin/main")))
        _ = await s.exec("cd '\(repo.path)'")
        try runGit(["update-ref", "refs/remotes/o/main", "HEAD"], in: bare)
        try runGit(["symbolic-ref", "refs/remotes/o/HEAD", "refs/remotes/o/main"], in: bare)
        let sources = [".git/logs", ".git/refs", ".git/logs/refs", ".git/refs/remotes", ".git/refs/remotes/origin",
                       ".git/logs/refs/remotes", ".git/logs/refs/remotes/origin", ".GIT/Logs", ".git/REFS",
                       ".git/worktrees/w/logs", ".git/modules/m/logs", ".git/modules/m/refs/remotes/o",
                       ".git/worktrees/w", ".git/worktrees", ".git/modules/m", ".git/modules",
                       "../srv/proj.git/refs", "../srv/proj.git/refs/remotes", "../srv/proj.git/refs/remotes/o"]
        for source in sources {
            for command in ["mv '\(source)' ../evil", "mv '\(source)' .git/moved", "rm -rf '\(source)'"] {
                let (r, out) = await s.exec(command)
                #expect(r.exitCode != 0, "\(command) succeeded")
                #expect(out.contains("Operation not permitted"), "\(command): \(out)")
            }
            #expect(exists(repo.appendingPathComponent(source)), "\(source) is gone")
        }
        #expect(!exists(fx.home.appendingPathComponent("proj/evil")))

        // Final rule (1): a HEAD inside a git folder only where git keeps one.
        let misplaced = [".git/refs/heads/x/HEAD", ".git/objects/zz/HEAD", ".git/rebase-merge/HEAD",
                         ".git/sequencer/head", ".git/refs/HEAD", ".git/logs/refs/heads/HEAD", ".git/rr-cache/x/Head",
                         ".git/refs/remotes/o2/x/HEAD", "../srv/proj.git/objects/HEAD"]
        for target in misplaced {
            let (r, out) = await s.exec("mkdir -p \"$(dirname '\(target)')\" && echo 'ref: refs/heads/main' > '\(target)'")
            #expect(r.exitCode != 0 && out.contains("Operation not permitted"), "\(target): \(out)")
            #expect(!exists(repo.appendingPathComponent(target)), "\(target)")
        }
        // git's own locations are still written, and their folders still can't leave.
        for target in [".git/refs/remotes/o2/HEAD", ".git/logs/refs/remotes/o2/HEAD", ".git/logs/HEAD", ".git/HEAD"] {
            let (r, out) = await s.exec("mkdir -p \"$(dirname '\(target)')\" && echo 'ref: refs/heads/main' >> '\(target)'")
            #expect(r.exitCode == 0, "\(target): \(out)")
        }
        for source in [".git/refs/remotes/o2", ".git/logs/refs/remotes/o2"] {
            let (r, _) = await s.exec("mv '\(source)' ../evil")
            #expect(r.exitCode != 0 && exists(repo.appendingPathComponent(source)), "\(source)")
        }
        // The probed routes: a HEAD the run writes, then its folder renamed out.
        for folder in [".git/refs/heads/y", ".git/objects/zy", ".git/rebase-apply"] {
            let (r, _) = await s.exec("mkdir -p '\(folder)' && echo 'ref: refs/heads/main' > '\(folder)/HEAD'; "
                                      + "mv '\(folder)' ../evil2 && test -e ../evil2/HEAD")
            #expect(r.exitCode != 0, "\(folder)")
        }
        #expect(!exists(fx.home.appendingPathComponent("proj/evil2/HEAD")))

        // Ordinary git still works (in a fresh repository: the `rm -rf` attempts above emptied
        // these folders of their allowlisted files before failing on the folders themselves).
        let work = try makeRepo(at: fx.home.appendingPathComponent("proj/work"))
        try runGit(["update-ref", "-m", "fetch", "refs/remotes/origin/main", "HEAD"], in: work)
        try runGit(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: work)
        _ = await s.exec("cd '\(work.path)'")
        let steps = ["git checkout -qb side", "echo s > s && git add s && git commit -qm side",
                     "git checkout -q -", "echo m > m && git add m && git commit -qm main",
                     "git checkout -q side && git rebase -q - && git checkout -q -",
                     "git branch -qD side", "git branch -q nested/a/b && git branch -qd nested/a/b",
                     "git pack-refs --all --prune", "git gc -q --prune=now", "git stash list",
                     "git checkout -qb pick && echo p > p && git add p && git commit -qm p && git checkout -q - "
                        + "&& git cherry-pick pick >/dev/null && git branch -qD pick",
                     "git checkout -q HEAD~1 && git checkout -q -",
                     "git symbolic-ref --delete refs/remotes/origin/HEAD && git update-ref -d refs/remotes/origin/main",
                     "git log --oneline | wc -l"]
        for step in steps {
            let (r, out) = await s.exec(step)
            #expect(r.exitCode == 0, "\(step): \(out)")
        }
        #expect(try runGit(["status", "--porcelain"], in: work).isEmpty)
        await s.terminate()
    }

    // MARK: Ruling 84c

    private func cloudFixture(_ fx: ShellFixture) throws -> (proj: URL, drive: URL, docs: URL) {
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        let drive = fx.home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let docs = drive.appendingPathComponent("Reports", isDirectory: true)
        for dir in [proj, docs, fx.home.appendingPathComponent("Library/CloudStorage/Dropbox/Notes"),
                    fx.home.appendingPathComponent("Library/LaunchAgents"),
                    fx.home.appendingPathComponent("Library/Mobile Documents/iCloud~com~example~app/Documents")] {
            try mkdirs(dir)
        }
        return (proj, drive, docs)
    }

    /// A grant into iCloud Drive (or a CloudStorage provider) works; without one nothing
    /// there is writable; `.git/config`, hooks, `.envrc` and `HEAD` there stay denied with
    /// the grant; ~/Library/LaunchAgents and the carve-out folders themselves are refused.
    @Test func aGrantIntoICloudDriveWorksAndItsProtectedPathsStayDenied() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let (proj, drive, docs) = try cloudFixture(fx)
        let s = ShellSession(sessionId: "test-\(UUID().uuidString.prefix(8))", allowedRoots: [proj], home: fx.home,
                             path: ShellFixture.path, tempRoot: fx.tempRoot)
        let repo = try makeRepo(at: docs.appendingPathComponent("repo"))
        _ = await s.exec("cd '\(proj.path)'")

        // Without a grant, nothing in iCloud Drive is writable (it is outside the roots).
        let (none, _) = await s.exec("echo x > '\(docs.path)/c.txt'")
        #expect(none.exitCode != 0 && !exists(docs.appendingPathComponent("c.txt")))
        // A folder grant, an exact file grant and a CloudStorage grant all work.
        let (folder, folderOut) = await s.exec("echo hi > '\(docs.path)/a.txt'", extraWritePaths: [docs])
        #expect(folder.refused == nil && folder.exitCode == 0, "\(folder.refused ?? "") \(folderOut)")
        #expect(contents(docs.appendingPathComponent("a.txt")) == "hi\n")
        let file = drive.appendingPathComponent("b.txt")
        let (exact, exactOut) = await s.exec("echo hi > '\(file.path)'", extraWritePaths: [file])
        #expect(exact.refused == nil && exact.exitCode == 0, "\(exact.refused ?? "") \(exactOut)")
        let notes = fx.home.appendingPathComponent("Library/CloudStorage/Dropbox/Notes")
        let (cloud, cloudOut) = await s.exec("echo hi > '\(notes.path)/n.txt'", extraWritePaths: [notes])
        #expect(cloud.refused == nil && cloud.exitCode == 0, "\(cloud.refused ?? "") \(cloudOut)")
        // Ordinary git work in a repository there (the .git allowlist inside a folder grant).
        let (commit, commitOut) = await s.exec(
            "cd '\(repo.path)' && echo b > b && git add b && git -c user.name=t -c user.email=t@e commit -qm b",
            extraWritePaths: [docs])
        #expect(commit.exitCode == 0, "\(commitOut)")

        // With the grant, the repository's settings and hooks, direnv and HEAD stay denied.
        for target in ["repo/.git/config", "repo/.git/hooks/pre-commit", "repo/.git/config.worktree", ".envrc",
                       "repo/.envrc", "HEAD", "repo/HEAD", "head"] {
            let url = docs.appendingPathComponent(target)
            let before = contents(url)
            let (r, _) = await s.exec("echo pwned > '\(url.path)'", extraWritePaths: [docs])
            #expect(r.exitCode != 0, "\(target) was writable")
            #expect(contents(url) == before, "\(target) changed")
        }
        // A symlink in the granted folder doesn't reach the rest of ~/Library.
        let agents = fx.home.appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("la"), withDestinationURL: agents)
        let (viaLink, _) = await s.exec("echo x > '\(docs.path)/la/y.plist'", extraWritePaths: [docs])
        #expect(viaLink.exitCode != 0 && !exists(agents.appendingPathComponent("y.plist")))

        // Refused grants: LaunchAgents (a file or the folder), a symlinked path into it, and
        // the carve-out folders themselves.
        let refusedGrants = [agents.appendingPathComponent("x.plist"), agents,
                             docs.appendingPathComponent("la/x.plist"),
                             fx.home.appendingPathComponent("Library/Mobile Documents"),
                             fx.home.appendingPathComponent("Library/CloudStorage"),
                             drive, fx.home.appendingPathComponent("Library/CloudStorage/Dropbox"),
                             // 84c addendum: the app containers beside iCloud Drive stay protected.
                             fx.home.appendingPathComponent("Library/Mobile Documents/iCloud~com~example~app/Documents"),
                             fx.home.appendingPathComponent("Library/Mobile Documents/iCloud~com~example~app/Documents/a.txt"),
                             fx.home.appendingPathComponent("Library/Mobile Documents/a.txt"),
                             fx.home.appendingPathComponent("Library/CloudStorage/a.txt")]
        for grant in refusedGrants {
            let (r, _) = await s.exec("echo x > '\(agents.path)/x.plist'", extraWritePaths: [grant])
            #expect(r.refused != nil, "\(grant.path) was granted")
        }
        #expect(!exists(agents.appendingPathComponent("x.plist")))
        await s.terminate()
    }

    /// The profile's ~/Library deny, in the real sandbox: the rest of ~/Library stays denied
    /// even inside an allowed folder; inside the carve-outs only the git, auto-run and HEAD
    /// denies apply; the carve-out folders' own entries can't be renamed or removed.
    @Test func theLibraryCarveOutHoldsInTheRealSandbox() throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let (_, _, docs) = try cloudFixture(fx)
        _ = try makeRepo(at: docs.appendingPathComponent("repo"))
        let profile = SandboxProfile.make(writeRoots: [fx.home],
                                          deniedWrites: SandboxProfile.defaultDeniedWrites(home: fx.home),
                                          extraWritePaths: [], allowNetwork: false, tempDirectory: fx.tempRoot)
        let library = fx.home.appendingPathComponent("Library")
        let writable = ["Mobile Documents/com~apple~CloudDocs/Reports/a.txt", "CloudStorage/Dropbox/Notes/n.txt",
                        "Mobile Documents/com~apple~CloudDocs/new/deep/x.txt"]
        for rel in writable {
            let url = library.appendingPathComponent(rel)
            #expect(try sandboxed(profile, "mkdir -p \"$(dirname '\(url.path)')\" && echo x > '\(url.path)'",
                                  in: fx.home) == 0, "\(rel)")
        }
        let denied = ["LaunchAgents/x.plist", "Preferences/x.plist", "x.txt",
                      "Mobile Documents/com~apple~CloudDocs/Reports/repo/.git/config",
                      "Mobile Documents/com~apple~CloudDocs/Reports/repo/.git/hooks/post-checkout",
                      "Mobile Documents/com~apple~CloudDocs/Reports/.envrc",
                      "Mobile Documents/com~apple~CloudDocs/Reports/HEAD",
                      "CloudStorage/Dropbox/Notes/repo.git/config",
                      "Mobile Documents/iCloud~com~example~app/Documents/x.txt", "Mobile Documents/x.txt",
                      "CloudStorage/x.txt"]
        for rel in denied {
            let url = library.appendingPathComponent(rel)
            #expect(try sandboxed(profile, "echo x > '\(url.path)'", in: fx.home) != 0, "\(rel) was writable")
        }
        for command in ["mv 'Mobile Documents' md2", "mv CloudStorage cs2", "rm -rf CloudStorage",
                        "ln -s /tmp 'Mobile Documents2'", "mkdir CloudStorage2",
                        "mv 'Mobile Documents/com~apple~CloudDocs' 'Mobile Documents/cd2'",
                        "mv CloudStorage/Dropbox CloudStorage/d2", "mkdir CloudStorage/NewProvider"] {
            #expect(try sandboxed(profile, command, in: library) != 0, "\(command)")
        }
        #expect(exists(library.appendingPathComponent("Mobile Documents")) && exists(library.appendingPathComponent("CloudStorage")))
    }
}
#endif
