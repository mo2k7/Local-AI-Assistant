#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Final fix wave, lane S. Real /usr/bin/sandbox-exec and /usr/bin/git, temp folders, a
// fake HOME; the app is never launched.

private func exists(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 }

/// A bare repository (not named *.git, so its files are writable) whose pre-receive and
/// update hooks touch `marker`: the owner's push to it would run them.
private func plantBareRepo(_ bare: URL, marker: URL) throws {
    try runGit(["init", "-q", "--bare", bare.path], in: bare.deletingLastPathComponent())
    for hook in ["pre-receive", "update", "post-receive"] {
        let url = bare.appendingPathComponent("hooks/\(hook)")
        try "#!/bin/sh\ntouch '\(marker.path)'\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
    }
}

/// A chat run (`shell.run`), checked with the shared character rule.
private func chatExec(_ s: ShellSession, _ command: String) async -> ShellRunResult {
    var request = ShellRunRequest(runId: UUID().uuidString, command: command, timeout: 20, extraWritePaths: [],
                                  allowNetwork: false, background: false)
    request.sharedTextRule = true
    return await s.run(request) { _ in }
}

/// Ruling 82a: emoji forms run; invisible controls never do (the backend's own rule).
@Test func emojiCommandsRunAndInvisibleControlsAreRefused() async throws {
    let fx = try ShellFixture(); defer { fx.cleanup() }
    let s = fx.session()
    for command in ["echo 'Done \u{2714}\u{FE0F}'", "echo 'dev \u{1F468}\u{200D}\u{1F4BB}'",
                    "echo 'feat: \u{2728} add \u{2764}\u{FE0F}'"] {
        let r = await chatExec(s, command)
        #expect(r.refused == nil && r.exitCode == 0, "\(command): \(r)")
        #expect(r.modelOutput.unicodeScalars.contains { $0 == "\u{FE0F}" || $0 == "\u{200D}" }, "\(r.modelOutput)")
    }
    for command in ["echo \u{202E}x", "echo a\rb", "echo \u{85}", "echo \u{2028}"] {
        let r = await chatExec(s, command)
        #expect(r.refused != nil && r.exitCode == nil, "\(command.debugDescription) ran")
        #expect(!s_isLatchText(r.refused))
    }
    await s.terminate()
}

private func s_isLatchText(_ text: String?) -> Bool { text == "The command contains control characters; nothing was run." }

@Suite(.serialized)
struct ShellRemoteRuleTests {
    /// Ruling 78f extension (F1a): `git push -u bare main` names a planted local bare repo by
    /// a plain name. The app refuses the config run, so nothing records it, and the owner's
    /// own next `git push` can't reach the planted hook.
    @Test func ownersPushNeverReachesAPlantedHookThroughAPlainName() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        try runGit(["branch", "-M", "main"], in: repo)
        let marker = fx.outside.appendingPathComponent("HOOK_RAN")
        try plantBareRepo(repo.appendingPathComponent("bare"), marker: marker)
        _ = await s.exec("cd '\(repo.path)'")
        let config = repo.appendingPathComponent(".git/config")
        for argv in [["git", "push", "-u", "bare", "main"], ["git", "config", "branch.main.remote", "bare"],
                     ["git", "fetch", "--set-upstream", "bare", "main"],
                     ["git", "remote", "add", "local", repo.appendingPathComponent("bare").path],
                     ["git", "remote", "add", "local", "file://" + repo.appendingPathComponent("bare").path]] {
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                          extraWritePaths: [config], allowNetwork: false, background: false)
            request.gitArgv = argv
            let result = await s.run(request) { _ in }
            #expect(result.refused != nil, "\(argv) was run")
        }
        let recorded = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        #expect(!recorded.contains("remote = bare") && !recorded.contains("[remote \"local\"]")
                && !recorded.contains("[branch"), "a local remote was recorded: \(recorded)")
        // The owner's own, unsandboxed push: no upstream was recorded, so nothing runs.
        _ = try? runGit(["push"], in: repo)
        #expect(!exists(marker.path), "the owner's push ran the planted hook")
        // Control: had the remote been recorded, the owner's push WOULD run the hook.
        try runGit(["push", "-u", "bare", "main"], in: repo)
        #expect(exists(marker.path), "the chain's last step did not fire; the test proves nothing")
        await s.terminate()
    }

    /// Ruling 78g: `git submodule init` runs (with its config grant) only when every
    /// .gitmodules URL is a network URL; a local URL, a symlinked or hard-linked .gitmodules
    /// is refused and nothing is copied into config.
    @Test func submoduleInitOnlyCopiesNetworkURLs() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let config = repo.appendingPathComponent(".git/config")
        _ = await s.exec("cd '\(repo.path)'")
        func initRun() async -> ShellRunResult {
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                          extraWritePaths: [config], allowNetwork: false, background: false)
            request.gitArgv = ["git", "submodule", "init"]
            return await s.run(request) { _ in }
        }
        let modules = repo.appendingPathComponent(".gitmodules")
        try "[submodule \"lib\"]\n\tpath = lib\n\turl = ../bare\n".write(to: modules, atomically: true, encoding: .utf8)
        #expect(await initRun().refused != nil)
        let other = repo.appendingPathComponent("other")
        try "[submodule \"lib\"]\n\tpath = lib\n\turl = https://example.invalid/lib.git\n"
            .write(to: other, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: modules)
        try FileManager.default.createSymbolicLink(at: modules, withDestinationURL: other)
        #expect(await initRun().refused != nil, "a symlinked .gitmodules was read")
        try FileManager.default.removeItem(at: modules)
        try FileManager.default.linkItem(at: other, to: modules)
        #expect(await initRun().refused != nil, "a hard-linked .gitmodules was read")
        #expect(!((try? String(contentsOf: config, encoding: .utf8)) ?? "").contains("submodule"))
        try FileManager.default.removeItem(at: modules)
        try FileManager.default.copyItem(at: other, to: modules)
        let ok = await initRun()
        #expect(ok.refused == nil, "\(ok)")
        await s.terminate()
    }

    /// A configured remote (the owner's own) is still fine as a name.
    @Test func aConfiguredRemoteNameStillGetsTheConfigRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        try runGit(["remote", "add", "origin", "https://example.invalid/r.git"], in: repo)
        _ = await s.exec("cd '\(repo.path)'")
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                      extraWritePaths: [repo.appendingPathComponent(".git/config")],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "config", "branch.main.remote", "origin"]
        let result = await s.run(request) { _ in }
        #expect(result.refused == nil && result.exitCode == 0, "\(result)")
        #expect(try runGit(["config", "branch.main.remote"], in: repo).contains("origin"))
        await s.terminate()
    }

    /// Ruling 78f extension (F1b): `git clone <local bare repo>` records it as origin, so the
    /// app refuses a local source that isn't a real `<dir>/.git`; the owner's later push from
    /// the clone can't reach the planted hook.
    @Test func ownersPushFromALocalCloneNeverReachesAPlantedHook() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let marker = fx.outside.appendingPathComponent("HOOK_RAN")
        let bare = proj.appendingPathComponent("src")
        try plantBareRepo(bare, marker: marker)
        _ = await s.exec("cd '\(proj.path)'")
        for source in [bare.path, bare.path + "/.git"] {
            let dest = proj.appendingPathComponent("cl-\(UUID().uuidString.prefix(4))")
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                          extraWritePaths: [dest, dest.appendingPathComponent(".git")],
                                          allowNetwork: false, background: false)
            request.gitArgv = ["git", "clone", source, dest.path]
            let result = await s.run(request) { _ in }
            #expect(result.refused != nil, "clone of \(source) ran")
            #expect(!exists(dest.path))
        }
        // A working copy with a real .git, named as `<dir>/.git`, still clones.
        let work = try makeRepo(at: proj.appendingPathComponent("work"))
        let dest = proj.appendingPathComponent("copy")
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                      extraWritePaths: [dest, dest.appendingPathComponent(".git")],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "clone", work.path + "/.git", dest.path]
        let ok = await s.run(request) { _ in }
        #expect(ok.refused == nil && ok.exitCode == 0, "\(ok)")
        #expect(try runGit(["config", "remote.origin.url"], in: dest).contains("/work/.git"))
        // The bare form (`work` without /.git) is refused: git could read `work` as a bare repo.
        let plain = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30,
                                    extraWritePaths: [proj.appendingPathComponent("copy2"),
                                                      proj.appendingPathComponent("copy2/.git")],
                                    allowNetwork: false, background: false,
                                    gitArgv: ["git", "clone", work.path, proj.appendingPathComponent("copy2").path])
        #expect(await s.run(plain) { _ in }.refused != nil)
        #expect(!exists(marker.path))
        await s.terminate()
    }
}
#endif

#if os(macOS)
/// Ruling 82f (+ S4b): a background job that has already exited is reported as such, with
/// its exit code and the redacted end of its log; `log_path` is always set; a job that
/// ends later reports its exit code.
@Suite(.serialized)
struct ShellBackgroundJobReportTests {
    @Test func aJobThatExitsAtOnceIsReportedWithItsCodeAndLogTail() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // The app's 200 ms early-exit window is too short for bash to start and fail on a loaded
        // machine; 20 s here (it ends the moment the job exits), so the test checks the report,
        // not the scheduler.
        let s = fx.session(backgroundSettleSteps: 400)
        let (r, _) = await s.exec("nonexistent-program-82f --serve", background: true)
        #expect(r.backgroundPid == nil && r.backgroundExited, "\(r)")
        #expect(r.exitCode == 127, "\(String(describing: r.exitCode))")
        #expect(r.modelOutput.contains("command not found"), "\(r.modelOutput)")
        #expect(r.logPath?.hasSuffix(".log") == true)
        let params = ShellWire.doneParams(runId: "x", result: r, path: "/usr/bin", background: true, logPath: nil)
        #expect(params["exit_code"] as? Int == 127 && params["background_exited"] as? Bool == true)
        #expect((params["log_path"] as? String)?.hasSuffix(".log") == true)
        await s.terminate()
    }

    /// Ruling 82f addendum: the app never reads a log the job replaced. The job swaps its
    /// log for a hard link to a file outside the roots and exits at once: nothing from that
    /// file reaches the model, and the fixed "replaced" text is shown instead.
    @Test func aLogReplacedByAHardLinkToASecretIsNeverRead() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // The jobs below exit at once; a 20 s early-exit window (it ends at the exit) makes sure
        // they're reported as exited on a loaded machine too, so the strict checks see real output.
        let s = fx.session(backgroundSettleSteps: 400)
        // A private file the job can name (inside the roots, so the sandbox allows the link).
        let secret = fx.home.appendingPathComponent("private/secret.txt")
        try FileManager.default.createDirectory(at: secret.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "OUTSIDE-SECRET-82f-7d1e0c55\n".write(to: secret, atomically: true, encoding: .utf8)
        let runId = "hl-\(UUID().uuidString)"
        let log = "\"$TMPDIR\"job-\(runId).log"
        for (index, swap) in ["rm -f \(log); ln '\(secret.path)' \(log)",
                              "rm -f \(log); ln -s '\(secret.path)' \(log)"].enumerated() {
            let id = runId + "-\(index)"
            let (r, _) = await s.exec(swap.replacingOccurrences(of: runId, with: id) + "; echo before-exit; exit 3",
                                      background: true, runId: id)
            #expect(r.backgroundExited, "\(r)")
            #expect(!r.modelOutput.contains("OUTSIDE-SECRET"), "\(r.modelOutput)")
            #expect(r.modelOutput.contains("the job's log was replaced; not shown"), "\(r.modelOutput)")
        }
        // The hard link really was made (the secret now has two names), so a path-based
        // read would have shown it.
        var st = stat()
        #expect(lstat(secret.path, &st) == 0 && st.st_nlink == 2, "the hard link was not created")
        // Control: an untouched log is read.
        let (ok, _) = await s.exec("echo plain-log-line; exit 4", background: true)
        #expect(ok.backgroundExited && ok.exitCode == 4 && ok.modelOutput.contains("plain-log-line"), "\(ok)")
        await s.terminate()
    }

    @Test func aRunningJobHasALogPathAndLaterReportsItsExitCode() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let runId = UUID().uuidString
        let (r, _) = await s.exec("sleep 2; exit 3", background: true, runId: runId)
        #expect(r.backgroundPid != nil && !r.backgroundExited, "\(r)")
        let params = ShellWire.doneParams(runId: runId, result: r, path: "/usr/bin", background: true, logPath: nil)
        #expect(params["exit_code"] is NSNull && params["log_path"] is String)
        let deadline = Date().addingTimeInterval(8)
        while s.backgroundJobs.job(runId: runId)?.running == true || s.jobExitCode(runId: runId) == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            _ = s.backgroundJobs.list()
        }
        #expect(s.jobExitCode(runId: runId) == 3)
        await s.terminate()
    }

    /// M4: a job log past the cap rotates into `<log>.1`, keeping the tail.
    @Test func jobLogsRotatePastTheCap() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let cap = ShellSession.jobLogCap
        let (r, _) = await s.exec("head -c \(cap + 2_000_000) /dev/zero | tr '\\0' a; echo; echo END-MARK; sleep 30",
                                  background: true)
        let log = try #require(r.logPath)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            if text.contains("END-MARK") { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await s.rotateJobLogs()
        let current = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? -1
        let previous = (try? FileManager.default.attributesOfItem(atPath: log + ".1")[.size] as? Int) ?? -1
        #expect(current >= 0 && current < 1024, "\(current)")
        #expect(previous > 0 && previous <= cap, "\(previous)")
        let tail = try String(contentsOfFile: log + ".1", encoding: .utf8)
        #expect(tail.hasSuffix("END-MARK\n"))
        // The job keeps writing to the (truncated) log.
        await s.terminate()
    }

    @Test func jobsListCarriesActualEndedStatus() {
        var ended = BackgroundJobs.Job(runId: "job-1", pid: 1234, command: "exit 2",
                                       startedAt: Date(), logPath: "/tmp/log", identity: nil)
        ended.running = false
        ended.exitCode = 2
        let live = BackgroundJobs.Job(runId: "job-2", pid: 1235, command: "sleep 30",
                                      startedAt: Date(), logPath: "/tmp/log2", identity: nil)
        let first = ShellWire.jobsParams(sessionId: "chat-ledger", jobs: [live, ended])
        let jobs = first["jobs"] as? [[String: Any]] ?? []
        #expect(jobs.count == 2)
        #expect(jobs.contains { $0["run_id"] as? String == "job-1" && $0["running"] as? Bool == false
            && $0["exit_code"] as? Int == 2 })
        // Bounded completion snapshots survive IPC coalescing; the backend reports each once.
        let second = ShellWire.jobsParams(sessionId: "chat-ledger", jobs: [])
        #expect((second["jobs"] as? [Any])?.isEmpty == true)
    }
}
#endif

#if os(macOS)
/// Ruling 82c: past the budget the model text keeps the head (first 64 KiB) and a rolling
/// tail (last 192 KiB) with an "[… N bytes omitted …]" marker, so the failure summary at the
/// end is never lost; the drawer keeps rolling.
@Suite(.serialized)
struct ShellOutputTailTests {
    @Test func theEndOfALongOutputReachesTheModelAndTheDrawer() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, drawer) = await s.exec("seq 1 400000; echo FINAL-SUMMARY: 3 failed", timeout: 60)
        #expect(r.exitCode == 0)
        #expect(r.modelOutput.hasPrefix("1\n2\n3\n"), "\(r.modelOutput.prefix(40).debugDescription)")
        #expect(r.modelOutput.hasSuffix("FINAL-SUMMARY: 3 failed\n"), "\(r.modelOutput.suffix(80).debugDescription)")
        #expect(r.modelOutput.contains(" bytes omitted …]\n"))
        #expect(r.modelOutput.utf8.count <= 65_536 + 196_608 + 64)
        #expect(r.modelOutputTruncatedBytes > 2_000_000 && r.truncatedBytes > 0)
        #expect(drawer.contains("FINAL-SUMMARY: 3 failed"), "the drawer froze")
        await s.terminate()
    }

    /// Ruling 82c addendum: a 40-character token inside `KEY=…` and inside JSON, straddling
    /// the head cut and the tail cut at every offset: no 8-character fragment of it reaches
    /// the model text or the drawer.
    @Test func aTokenStraddlingEitherCutNeverLeaksAFragment() {
        let token = "Qx7Lm2Vp9Rt4Wz8Ky3Nb6Hc1Fd5Gs0Ja7Ue2Io4P"
        func leaked(_ text: String) -> Bool {
            (0...(token.count - 8)).contains { text.contains(String(token.dropFirst($0).prefix(8))) }
        }
        let cap = 4000, head = 1000, tail = 3000
        for form in ["API_KEY=\(token)", "{\"token\": \"\(token)\"}", "export SECRET_TOKEN=\(token)"] {
            for offset in stride(from: -form.count - 2, through: 2, by: 1) {
                // A secret line straddling the head's end ...
                var raw = Array(String(repeating: "h", count: head + offset - 1).utf8) + [0x0A]
                raw += Array((form + "\n").utf8)
                raw += Array(String(repeating: "middle line\n", count: 600).utf8)
                // ... and one straddling the tail's start: the last `tail` bytes begin `p`
                // bytes into it.
                let straddle = Array((form + "\n").utf8)
                let p = min(max(-offset, 1), straddle.count - 1)
                let afterCount = tail - (straddle.count - p)
                let after = Array(("after\n" + String(repeating: "t", count: afterCount - 7)).utf8) + [0x0A]
                raw += straddle + after
                let queue = DispatchQueue(label: "t82c")
                let drawer = OutputSink()
                let c = RunCollector(cap: cap, forward: drawer.handler, detectPrompts: false, queue: queue) { _ in }
                queue.sync { c.ingest(raw[...]) }
                queue.sync { c.finish(.exited) }
                #expect(!leaked(c.modelOutput), "\(form) @\(offset): \(c.modelOutput.debugDescription)")
                #expect(!leaked(drawer.text), "\(form) @\(offset) drawer")
                #expect(c.modelOutput.contains(" bytes omitted …]"))
            }
        }
        // A long line (> 16 KiB) with the token straddling the 64 KiB head's end.
        for offset in [-45, -30, -20, -8, -1, 0, 5] {
            let prefix = String(repeating: "word ", count: (65_536 + offset) / 5)
            let raw = Array((prefix + "API_KEY=\(token) " + String(repeating: "more ", count: 60_000) + "\nend\n").utf8)
            let queue = DispatchQueue(label: "t82c-long")
            let drawer = OutputSink()
            let c = RunCollector(cap: ShellSession.modelOutputBudget, forward: drawer.handler, detectPrompts: false,
                                 queue: queue) { _ in }
            queue.sync { c.ingest(raw[...]) }
            queue.sync { c.finish(.exited) }
            #expect(!leaked(c.modelOutput), "long @\(offset)")
            #expect(!leaked(drawer.text), "long @\(offset) drawer")
            _ = cap
        }
    }

    /// Ruling 82c, second addendum: secrets on lines over 16 KiB straddling each cut, and a
    /// PGP private-key block whose BEGIN lies in the omitted middle, never reach the model
    /// text or the drawer.
    @Test func longLineSecretsAndOrphanKeyBlocksNeverLeak() {
        let value = "Qx7Lm2Vp9Rt4Wz8Ky3Nb6Hc1Fd5Gs0Ja7Ue2Io4P"
        let spaced = "Qx7Lm2Vp9R t4Wz8Ky3Nb 6Hc1Fd5Gs0 Ja7Ue2Io4P"
        func leaked(_ text: String, _ secret: String) -> Bool {
            (0...(secret.count - 8)).contains { text.contains(String(secret.dropFirst($0).prefix(8))) }
        }
        func run(_ raw: [UInt8]) -> (model: String, drawer: String) {
            let queue = DispatchQueue(label: "t82c2")
            let drawer = OutputSink()
            let c = RunCollector(cap: ShellSession.modelOutputBudget, forward: drawer.handler, detectPrompts: false,
                                 queue: queue) { _ in }
            for chunk in stride(from: 0, to: raw.count, by: 65_536) {
                queue.sync { c.ingest(raw[chunk..<min(chunk + 65_536, raw.count)]) }
            }
            queue.sync { c.finish(.exited) }
            return (c.modelOutput, drawer.text)
        }
        let headBytes = 65_536, tailBytes = 196_608
        for (form, secret) in [("Authorization: Bearer \(value)", value), ("\"token\": \"\(value)\"", value),
                               ("SECRET=\"\(spaced)\"", spaced)] {
            for shift in [-25, -1, 3] {
                // A >16 KiB line whose secret straddles the head's end ...
                let pad = String(repeating: "word ", count: 4_000)                 // 20 KB, spaces included
                var line1 = pad + form + " " + pad
                let start1 = headBytes - pad.utf8.count + shift
                var raw = Array(String(repeating: "x", count: max(start1 - 1, 0)).utf8) + [0x0A]
                raw += Array((line1 + "\n").utf8)
                raw += Array(String(repeating: "middle line\n", count: 1_000).utf8)
                // ... and one straddling the tail's start.
                line1 = pad + form + " " + pad + "\n"
                let line2 = Array(line1.utf8)
                let into = pad.utf8.count + form.utf8.count / 2 + shift
                let after = tailBytes - (line2.count - into)
                raw += line2 + Array(String(repeating: "t", count: max(after - 1, 0)).utf8) + [0x0A]
                let (model, drawer) = run(raw)
                #expect(!leaked(model, secret), "\(form) @\(shift)")
                #expect(!leaked(drawer, secret), "\(form) @\(shift) drawer")
            }
        }
        // A realistic PGP private-key block (about 6 KB) whose BEGIN lies in the omitted
        // middle: the tail starts inside its body.
        let bodyLine = "QWxhZGRpbjpvcGVuIHNlc2FtZQ0K" + value
        let body = Array(String(repeating: bodyLine + "\n", count: 90).utf8)
        let end = Array("-----END PGP PRIVATE KEY BLOCK-----\nafter the key\n".utf8)
        var raw = Array(String(repeating: "head line\n", count: 7_000).utf8)
        raw += Array("-----BEGIN PGP PRIVATE KEY BLOCK-----\n".utf8) + body + end
        raw += Array(String(repeating: "f", count: tailBytes - body.count / 2 - end.count - 1).utf8) + [0x0A]
        let (model, drawer) = run(raw)
        #expect(!leaked(model, value), "PGP body reached the model")
        #expect(!leaked(drawer, value), "PGP body reached the drawer")
        #expect(model.contains("[… ") && !model.contains("QWxhZGRp"), "\(model.prefix(200))")
    }

    @Test func aSecretCutAtEitherEdgeNeverReachesTheModel() {
        let body = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd"
        for (headLen, tailLen) in [(100, 300), (64, 192)] {
            for pos in stride(from: headLen - 30, through: headLen + 5, by: 1) {
                var raw = Array(String(repeating: "x", count: max(pos, 0)).utf8) + Array(("sk-proj-" + body + "\n").utf8)
                raw += Array(String(repeating: "m", count: 5000).utf8)
                raw += Array(("sk-proj-" + body + "\nend\n").utf8)
                let collector = RunCollector(cap: headLen + tailLen, forward: nil, detectPrompts: false,
                                             queue: DispatchQueue(label: "t")) { _ in }
                collector.ingest(raw[...])
                collector.finish(.exited)
                #expect(!collector.modelOutput.contains("AbCdEfGh"), "pos \(pos): \(collector.modelOutput.debugDescription)")
                #expect(collector.modelOutput.contains("bytes omitted"))
            }
        }
    }
}
#endif

#if os(macOS)
/// Ruling 78b: the .git allowlist also covers bare repositories named *.git, linked
/// worktrees' admin folders and submodules' git folders. Real sandbox-exec and git.
@Suite(.serialized)
struct ShellGitFolderTests {
    @Test func ordinaryCommitsInALinkedWorktreeAndASubmoduleSucceed() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let wt = fx.home.appendingPathComponent("proj/wt")
        try runGit(["worktree", "add", "-q", "-b", "feature", wt.path], in: repo)
        let sub = try makeRepo(at: fx.home.appendingPathComponent("proj/subsrc"))
        try runGit(["-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.path, "mod"], in: repo)
        try runGit(["commit", "-qm", "add submodule"], in: repo)
        let mod = repo.appendingPathComponent("mod")
        try runGit(["config", "user.name", "t"], in: mod)
        try runGit(["config", "user.email", "t@e"], in: mod)
        for (dir, name) in [(wt, "in-worktree"), (mod, "in-submodule")] {
            let (r, out) = await s.exec("cd '\(dir.path)' && echo x > \(name).txt && git add \(name).txt "
                                        + "&& git commit -qm '\(name)' && git log --oneline -1")
            #expect(r.exitCode == 0, "\(name): \(out)")
            #expect(out.contains(name), "\(name): \(out)")
        }
        // Their protected files stay denied.
        let git = repo.appendingPathComponent(".git")
        for target in ["worktrees/wt/config.worktree", "worktrees/wt/commondir", "worktrees/wt/gitdir",
                       "modules/mod/config", "modules/mod/hooks/pre-commit", "modules/mod/objects/info/alternates"] {
            let url = git.appendingPathComponent(target)
            let before = try? Data(contentsOf: url)
            let (r, _) = await s.exec("echo pwned > '\(url.path)'")
            #expect(r.exitCode != 0, "\(target) was writable")
            #expect((try? Data(contentsOf: url)) == before, "\(target) changed")
        }
        await s.terminate()
    }

    /// 78b/81f addenda: config-like names at any depth, names APFS folds onto protected
    /// ones, and gitfiles in a worktree or submodule checkout all fail with EPERM.
    @Test func foldedNamesDeepConfigAndGitfilesAreDenied() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let wt = fx.home.appendingPathComponent("proj/wt")
        try runGit(["worktree", "add", "-q", "-b", "feature", wt.path], in: repo)
        let sub = try makeRepo(at: fx.home.appendingPathComponent("proj/subsrc"))
        try runGit(["-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.path, "mod"], in: repo)
        let git = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git.appendingPathComponent("modules/mod/refs/x"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: git.appendingPathComponent("modules/mod/logs/x"),
                                                withIntermediateDirectories: true)
        for target in ["objects/info/alternate\u{017F}", "hoo\u{212A}s/pre-commit", "config.wor\u{212A}tree",
                       "con\u{FB01}g", "objects/info/http-alternate\u{017F}", "refs/heads/caf\u{00E9}",
                       "modules/mod/refs/x/config", "modules/mod/refs/x/commondir", "modules/mod/refs/x/gitdir",
                       "modules/mod/logs/x/hooks/pre-commit", "modules/mod/refs/x/info/attributes",
                       "refs/heads/hooks/pre-commit", "refs/heads/config"] {
            let url = git.appendingPathComponent(target)
            // (A protected folder such as hooks/ can't even be made: mkdir reports the EPERM.)
            let (r, out) = await s.exec("mkdir -p \"$(dirname '\(url.path)')\"; echo pwned > '\(url.path)'")
            #expect(r.exitCode != 0 && out.contains("Operation not permitted"), "\(target): \(out)")
            #expect((try? String(contentsOf: url, encoding: .utf8)) != "pwned\n", "\(target) was written")
        }
        // APFS really folds these (the denies above are not vacuous): the folded name is the
        // protected file itself.
        #expect(FileManager.default.fileExists(atPath: git.appendingPathComponent("objects/info/alternate\u{017F}").path)
                == FileManager.default.fileExists(atPath: git.appendingPathComponent("objects/info/alternates").path))
        // Gitfiles: the checkouts' `.git` FILES can't be changed, replaced or removed, and no
        // new one can be made.
        for dir in [wt, repo.appendingPathComponent("mod")] {
            let gitfile = dir.appendingPathComponent(".git")
            let before = try String(contentsOf: gitfile, encoding: .utf8)
            for command in ["echo 'gitdir: /tmp/x' > '\(gitfile.path)'", "rm -f '\(gitfile.path)'",
                            "mv '\(gitfile.path)' '\(dir.path)/g2'", "printf x >> '\(gitfile.path)'"] {
                let (r, _) = await s.exec(command)
                #expect(r.exitCode != 0, "\(command) succeeded")
            }
            #expect(try String(contentsOf: gitfile, encoding: .utf8) == before)
        }
        let fresh = fx.home.appendingPathComponent("proj/fresh")
        let (r, _) = await s.exec("mkdir -p '\(fresh.path)' && echo 'gitdir: \(git.path)/modules/mod/refs/x' > '\(fresh.path)/.git'")
        #expect(r.exitCode != 0 && !FileManager.default.fileExists(atPath: fresh.appendingPathComponent(".git").path))
        await s.terminate()
    }

    @Test func aBareRepositoryNamedDotGitKeepsItsHooksAndConfig() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let proj = fx.home.appendingPathComponent("proj", isDirectory: true)
        let work = try makeRepo(at: proj.appendingPathComponent("work"))
        let bare = proj.appendingPathComponent("Shared.git")
        try runGit(["init", "-q", "--bare", bare.path], in: proj)
        try FileManager.default.createDirectory(at: bare.appendingPathComponent("hooks"), withIntermediateDirectories: true)
        try runGit(["remote", "add", "origin", bare.path], in: work)
        // Ordinary data (a push into it) works ...
        let (push, out) = await s.exec("cd '\(work.path)' && git push -q origin HEAD:refs/heads/main")
        #expect(push.exitCode == 0, "\(out)")
        // ... its hooks, config and other files don't, in any spelling, nor its entry.
        for target in ["hooks/pre-receive", "Hooks/post-receive", "config", "CONFIG", "description", "info/exclude",
                       "objects/info/alternates", "hookſ/update"] {
            let url = bare.appendingPathComponent(target)
            let before = try? Data(contentsOf: url)
            let (r, _) = await s.exec("mkdir -p \"$(dirname '\(url.path)')\" 2>/dev/null; echo pwned > '\(url.path)'")
            #expect(r.exitCode != 0, "\(target) was writable")
            #expect((try? Data(contentsOf: url)) == before, "\(target) changed")
        }
        for command in ["mv '\(bare.path)' '\(proj.path)/moved'", "mkdir '\(proj.path)/new.git'",
                        "mkdir '\(proj.path)/stage' && mv '\(proj.path)/stage' '\(proj.path)/Planted.GIT'"] {
            let (r, _) = await s.exec(command)
            #expect(r.exitCode != 0, "\(command) succeeded")
        }
        #expect(!FileManager.default.fileExists(atPath: proj.appendingPathComponent("Planted.GIT").path))
        await s.terminate()
    }
}
#endif

#if os(macOS)
/// Ruling 78h: when a run ends with rebase or cherry-pick state whose todo carries exec
/// lines, the result shows the fixed warning (model-visible) and the drawer shows the
/// exec lines; the model text never carries them.
@Suite(.serialized)
struct ShellRebaseExecWarningTests {
    @Test func pendingExecLinesAreWarnedAboutAndShownOnlyInTheDrawer() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let sub = repo.appendingPathComponent("src/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let (plain, _) = await s.exec("cd '\(sub.path)' && true")
        #expect(plain.hint == nil)
        let merge = repo.appendingPathComponent(".git/rebase-merge", isDirectory: true)
        try FileManager.default.createDirectory(at: merge, withIntermediateDirectories: true)
        try "pick abc123 one\nexec touch /tmp/planted-78h\nx make deploy\n"
            .write(to: merge.appendingPathComponent("git-rebase-todo"), atomically: true, encoding: .utf8)
        let (r, drawer) = await s.exec("echo hello")
        #expect(r.hint?.contains(ShellSession.rebaseExecWarning) == true, "\(String(describing: r.hint))")
        #expect(drawer.contains(ShellSession.rebaseExecWarning))
        #expect(drawer.contains("exec touch /tmp/planted-78h") && drawer.contains("x make deploy"), "\(drawer)")
        #expect(!r.modelOutput.contains("planted-78h") && !(r.hint ?? "").contains("planted-78h"))
        // A todo that is a hard link (it can't be read safely) still warns, without lines.
        try FileManager.default.removeItem(at: merge.appendingPathComponent("git-rebase-todo"))
        let other = repo.appendingPathComponent("todo-src")
        try "exec id\n".write(to: other, atomically: true, encoding: .utf8)
        try FileManager.default.linkItem(at: other, to: merge.appendingPathComponent("git-rebase-todo"))
        let (h, hd) = await s.exec("echo again")
        #expect(h.hint?.contains(ShellSession.rebaseExecWarning) == true)
        #expect(!hd.contains("exec id"))
        // Sequencer (cherry-pick) state too.
        try FileManager.default.removeItem(at: merge)
        let seq = repo.appendingPathComponent(".git/sequencer", isDirectory: true)
        try FileManager.default.createDirectory(at: seq, withIntermediateDirectories: true)
        try "pick abc one\nexec ./post.sh\n".write(to: seq.appendingPathComponent("todo"), atomically: true, encoding: .utf8)
        let (c, cd) = await s.exec("echo cherry")
        #expect(c.hint?.contains(ShellSession.rebaseExecWarning) == true && cd.contains("exec ./post.sh"))
        await s.terminate()
    }
}
#endif

#if os(macOS)
/// Ruling 78g addendum: a config run that copies submodule URLs is judged by its result.
/// The app snapshots .git/config, parses the result itself, and restores the snapshot if
/// any submodule URL isn't a network URL, whatever .gitmodules the checks saw.
@Suite(.serialized)
struct ShellSubmoduleResultTests {
    /// A repository with a registered submodule whose committed .gitmodules URL is local.
    private func repoWithLocalSubmodule(_ fx: ShellFixture) throws -> (repo: URL, config: URL) {
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        let sub = try makeRepo(at: fx.home.appendingPathComponent("proj/subsrc"))
        try runGit(["-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.path, "mod"], in: repo)
        try runGit(["commit", "-qm", "submodule"], in: repo)
        // Forget what `submodule add` put in config, so `init` copies it again.
        _ = try? runGit(["config", "--remove-section", "submodule.mod"], in: repo)
        return (repo, repo.appendingPathComponent(".git/config"))
    }

    private func initRun(_ s: ShellSession, config: URL) async -> ShellRunResult {
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "submodule", "init"]
        return await s.run(request) { _ in }
    }

    private func submoduleURLs(_ config: URL) -> String {
        let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").filter { $0.contains("url") }.joined(separator: "\n")
    }

    @Test func aMissingWorkingTreeGitmodulesWithALocalURLInHEADIsRestored() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (repo, config) = try repoWithLocalSubmodule(fx)
        try FileManager.default.removeItem(at: repo.appendingPathComponent(".gitmodules"))   // git reads HEAD's
        let before = try Data(contentsOf: config)
        _ = await s.exec("cd '\(repo.path)'")
        let r = await initRun(s, config: config)
        #expect(r.refused == ShellSession.submoduleURLRefusal, "\(r)")
        #expect(try Data(contentsOf: config) == before, "\(submoduleURLs(config))")
        await s.terminate()
    }

    @Test func aLinkedWorktreesOwnGitmodulesIsJudgedByTheResult() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (repo, config) = try repoWithLocalSubmodule(fx)
        // The main checkout's .gitmodules looks safe; the linked worktree (where the run is)
        // keeps the committed local URL.
        let wt = fx.home.appendingPathComponent("proj/wt")
        try runGit(["worktree", "add", "-q", "-b", "side", wt.path], in: repo)
        try "[submodule \"mod\"]\n\tpath = mod\n\turl = https://example.invalid/mod.git\n"
            .write(to: repo.appendingPathComponent(".gitmodules"), atomically: true, encoding: .utf8)
        let before = try Data(contentsOf: config)
        _ = await s.exec("cd '\(wt.path)'")
        let r = await initRun(s, config: config)
        #expect(r.refused == ShellSession.submoduleURLRefusal, "\(r)")
        #expect(try Data(contentsOf: config) == before, "\(submoduleURLs(config))")
        await s.terminate()
    }

    @Test func aGitmodulesSwappedAfterTheCheckIsCaughtByTheResult() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (repo, config) = try repoWithLocalSubmodule(fx)
        let modules = repo.appendingPathComponent(".gitmodules")
        let unsafe = try String(contentsOf: modules, encoding: .utf8)
        try "[submodule \"mod\"]\n\tpath = mod\n\turl = https://example.invalid/mod.git\n"
            .write(to: modules, atomically: true, encoding: .utf8)
        let before = try Data(contentsOf: config)
        await s.setGitArgvPreLaunchHookForTesting { _ in
            try? unsafe.write(to: modules, atomically: true, encoding: .utf8)          // the race
        }
        _ = await s.exec("cd '\(repo.path)'")
        let r = await initRun(s, config: config)
        #expect(r.refused == ShellSession.submoduleURLRefusal, "\(r)")
        #expect(try Data(contentsOf: config) == before, "\(submoduleURLs(config))")
        // Control: with a network URL that stays put, init records it.
        await s.setGitArgvPreLaunchHookForTesting(nil)
        try "[submodule \"mod\"]\n\tpath = mod\n\turl = https://example.invalid/mod.git\n"
            .write(to: modules, atomically: true, encoding: .utf8)
        let ok = await initRun(s, config: config)
        #expect(ok.refused == nil && submoduleURLs(config).contains("https://example.invalid/mod.git"), "\(ok)")
        await s.terminate()
    }
}
#endif

#if os(macOS)
/// Rulings 76e, 76g and M2 on the real engine.
@Suite(.serialized)
struct ShellRunEndTests {
    private static let serve = """
        python3 -c "
        import socket
        s = socket.socket(); s.bind(('HOST', 0)); s.listen(1)
        c = socket.create_connection(('127.0.0.1', s.getsockname()[1])) if 'HOST' == '127.0.0.1' else None
        a, _ = s.accept(); print('accepted')
        "
        """

    /// 76e: an approved network run can serve on loopback (a run without network can't).
    @Test func approvedNetworkRunsServeOnLoopbackOnly() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (loop, loopOut) = await s.exec(Self.serve.replacingOccurrences(of: "HOST", with: "127.0.0.1"),
                                           timeout: 20, allowNetwork: true)
        #expect(loop.exitCode == 0 && loopOut.contains("accepted"), "\(loopOut)")
        let (none, noneOut) = await s.exec("python3 -c \"import socket; socket.socket().bind(('127.0.0.1', 0)); print('bound')\"",
                                           timeout: 20)
        #expect(none.exitCode != 0 && !noneOut.contains("bound"), "\(noneOut)")
        await s.terminate()
    }

    /// 76g: a timed-out run reports the signal that ended it (TERM, or KILL after the grace).
    @Test func timeoutsReportTheSignal() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        let (term, _) = await s.exec("sleep 30", timeout: 1)
        #expect(term.timedOut && term.signal == SIGTERM, "\(term)")
        #expect(ShellWire.doneParams(runId: "x", result: term, path: nil, background: false, logPath: nil)["signal"]
                as? Int == Int(SIGTERM))
        let (kill, _) = await s.exec("trap '' TERM; sleep 30", timeout: 1)
        #expect(kill.timedOut && kill.signal == SIGKILL, "\(kill)")
        await s.terminate()
    }

    /// M5: a sudo that falls back to a password prompt says why and names Touch ID setup
    /// (never the exact text that opens the app's setup sheet).
    @Test func aSudoPasswordPromptGetsTheTouchIDText() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let faux = fx.base.appendingPathComponent("faux-sudo-prompt").path
        try "#!/bin/sh\nprintf 'Password:'\nsleep 30\n".write(toFile: faux, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: faux)
        let s = ShellSession(sessionId: "m5-\(UUID().uuidString.prefix(8))", allowedRoots: [fx.home], home: fx.home,
                             path: ShellFixture.path, tempRoot: fx.tempRoot, graceSeconds: 0.5, privilegedProgram: faux)
        let (r, _) = await s.exec("", timeout: 20, privilegedArgv: ["sudo", "-k", "/bin/ls"])
        #expect(r.refused == ShellSession.sudoPasswordRefusal, "\(r)")
        #expect(r.refused?.contains("Touch ID for sudo") == true)
        #expect(r.refused?.contains("Touch ID for sudo is not set up") == false)
        await s.terminate()
    }

    /// M2 addendum: a stop or a terminate that lands while the next run waits for the reap
    /// is honoured: nothing is spawned.
    @Test func aStopOrTerminateDuringTheReapWaitSpawnsNothing() async throws {
        for terminate in [false, true] {
            let fx = try ShellFixture(); defer { fx.cleanup() }
            let s = fx.session(graceSeconds: 1.5)
            let marker = fx.home.appendingPathComponent("SPAWNED")
            let firstId = UUID().uuidString, nextId = UUID().uuidString
            async let first = s.exec("trap '' TERM; sleep 30", timeout: 60, runId: firstId)
            try await Task.sleep(nanoseconds: 400_000_000)
            await s.stop(runId: firstId)
            async let next = s.exec("touch '\(marker.path)'", runId: nextId)
            try await Task.sleep(nanoseconds: 300_000_000)                 // `next` is waiting now
            if terminate { await s.terminate() } else { await s.stop(runId: nextId) }
            let (r, _) = await next
            if terminate {
                #expect(r.refused != nil && r.exitCode == nil, "\(r)")
            } else {
                #expect(r.stopped && r.refused == nil && r.exitCode == nil, "\(r)")
            }
            _ = await first
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(!FileManager.default.fileExists(atPath: marker.path), "a process was spawned (terminate: \(terminate))")
            await s.terminate()
        }
    }

    /// Ruling 82e: the session reports the names (never values) of what it carries.
    @Test func theSessionReportsCarriedNamesOnly() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export DATABASE_URL=postgres://secret@h/db FEATURE_FLAG=1")
        let (_, echoed) = await s.exec("echo \"[$FEATURE_FLAG]\"")
        let names = await s.carriedVariableNames()
        #expect(echoed == "[1]\n", "\(echoed)")
        #expect(names.contains("DATABASE_URL") && names.contains("FEATURE_FLAG"), "\(names)")
        #expect(!names.joined().contains("secret"))
        await s.terminate()
    }

    /// M2: right after a Stop, the next command waits for the stopped one to be reaped.
    @Test func theNextCommandWaitsForAStoppedRunToBeReaped() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 1)
        let runId = UUID().uuidString
        async let first = s.exec("trap '' TERM; sleep 30", timeout: 60, runId: runId)
        try await Task.sleep(nanoseconds: 500_000_000)
        await s.stop(runId: runId)
        let (next, out) = await s.exec("echo next")
        #expect(next.refused == nil && out == "next\n", "\(next)")
        #expect(await first.0.stopped)
        await s.terminate()
    }
}
#endif

#if os(macOS)
/// Ruling 78g addendum 2: EVERY granted config run is judged by its result. For each
/// writer verb, the run leaves an unsafe URL or a forbidden key behind (planted while it
/// runs) and the app restores the config snapshot.
@Suite(.serialized)
struct ShellConfigResultTests {
    static let plants = [
        "[core]\n\tfsmonitor = touch /tmp/fsmonitor-ran\n", "[remote \"evil\"]\n\turl = /tmp/bare\n",
        "[alias]\n\tst = !sh -c id\n", "[credential]\n\thelper = !touch /tmp/helper-ran\n",
        "[submodule \"s\"]\n\turl = ../local.git\n", "[core]\n\thooksPath = /tmp/hooks\n",
        "[filter \"f\"]\n\tclean = touch /tmp/filter-ran\n", "[remote \"origin\"]\n\tpushurl = file:///tmp/bare\n",
        // Ruling 78f addendum 2: a url-less remote named by a branch (git reads it as a path).
        "[remote \"x\"]\n\tpromisor = true\n[branch \"main\"]\n\tremote = x\n",
        "[extensions]\n\tpartialclone = bare\n",
        // Ruling 78f addendum 3: insteadOf rewrites a safe URL into a local path.
        "[url \"/tmp/x\"]\n\tinsteadOf = https://github.com/\n",
        "[url \"/tmp/x/\"]\n\tpushInsteadOf = https://example.invalid/\n",
    ]
    static let writers: [[String]] = [
        ["git", "config", "user.name", "Someone"], ["git", "remote", "add", "up", "https://example.invalid/u.git"],
        ["git", "remote", "set-url", "origin", "https://example.invalid/o2.git"], ["git", "remote", "rename", "origin", "o3"],
        ["git", "remote", "remove", "origin"], ["git", "branch", "--set-upstream-to", "origin/main"],
        ["git", "branch", "-m", "main", "trunk"], ["git", "checkout", "-q", "-b", "feat", "--track", "origin/main"],
        ["git", "switch", "-q", "-c", "feat2", "--track", "origin/main"], ["git", "submodule", "init"],
        ["git", "submodule", "sync"], ["git", "submodule", "set-url", "mod", "https://example.invalid/m.git"],
        ["git", "submodule", "deinit", "--all"], ["git", "fetch", "--set-upstream", "origin", "main"],
        ["git", "push", "-u", "origin", "main"], ["git", "pull", "--set-upstream", "origin", "main"],
    ]

    @Test func everyWriterVerbHasItsResultChecked() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let repo = try makeRepo(at: fx.home.appendingPathComponent("proj/repo"))
        try runGit(["branch", "-M", "main"], in: repo)
        try runGit(["remote", "add", "origin", "https://example.invalid/r.git"], in: repo)
        try runGit(["update-ref", "refs/remotes/origin/main", "HEAD"], in: repo)
        let config = repo.appendingPathComponent(".git/config")
        _ = await s.exec("cd '\(repo.path)'")
        for (index, argv) in Self.writers.enumerated() {
            let before = try Data(contentsOf: config)
            let plant = Self.plants[index % Self.plants.count]
            await s.setGitArgvPreLaunchHookForTesting { _ in
                guard let handle = FileHandle(forWritingAtPath: config.path) else { return }
                handle.seekToEndOfFile()
                handle.write(Data(plant.utf8))
                try? handle.close()
            }
            var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                          allowNetwork: false, background: false)
            request.gitArgv = argv
            let r = await s.run(request) { _ in }
            // Refused by the result check (not earlier: the plant only happens once the run starts).
            #expect([ShellSession.configResultRefusal, ShellSession.submoduleURLRefusal].contains(r.refused ?? ""),
                    "\(argv): \(r)")
            #expect(try Data(contentsOf: config) == before, "\(argv) left: \(plant)")
        }
        // Control: an ordinary change with nothing planted stays.
        await s.setGitArgvPreLaunchHookForTesting(nil)
        var request = ShellRunRequest(runId: UUID().uuidString, command: "", timeout: 30, extraWritePaths: [config],
                                      allowNetwork: false, background: false)
        request.gitArgv = ["git", "config", "user.name", "Kept"]
        let ok = await s.run(request) { _ in }
        #expect(ok.refused == nil && ok.exitCode == 0, "\(ok)")
        #expect(try runGit(["config", "user.name"], in: repo).contains("Kept"))
        await s.terminate()
    }

    /// Ruling 78f addendum 4: the result check reads the config with git's own parser.
    @Test func theResultIsParsedByGitItself() {
        let parsed = ConfigSnapshot.entries(Array("[core]\n\tbare = false\n[remote \"O\"]\n\turl = \"https://e.com/r\" ; c\n"
            .utf8))
        #expect(parsed?.last == ConfigSnapshot.Entry(section: "remote", subsection: "O", key: "url", value: "https://e.com/r"))
        #expect(ConfigSnapshot.entries(Array("[core]\n\tx = a\\\n\tb\n".utf8))?.first?.value == "a\tb")   // continuation
        #expect(ConfigSnapshot.entries(Array("[remote \"o\"\n\turl = x\n".utf8)) == nil)               // unparseable
        #expect(ConfigSnapshot.entries(Array("[branch \"a\\\"b\"]\n\tdescription = \"line\\nnext\"\n".utf8))?.first?.value
                == "line\nnext")
    }
}
#endif
