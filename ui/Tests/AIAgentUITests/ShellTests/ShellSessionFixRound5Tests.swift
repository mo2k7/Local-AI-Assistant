#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 5 (verifier B + Rulings 62f/62g/62h): pid reuse, env families,
// state-report hardening, signal deaths, and the model text end to end
// (real sandbox-exec + bash, hermetic fixture, fake secrets only).

@Suite(.serialized)
struct ShellSessionFixRound5Tests {

    // MARK: Ruling 62g — pid reuse

    /// An outside process group leader with a child in its own group: pid == pgid.
    private func spawnOutsideGroup() throws -> pid_t {
        let r = DisclaimedSpawn.spawn(path: "/bin/sh", arguments: ["/bin/sh", "-c", "sleep 30 & exec sleep 30"],
                                      environment: ["PATH=/usr/bin:/bin"], stdio: .devNull, disclaim: { _ in 0 })
        guard case .success(let pid) = r else { throw POSIXError(.EAGAIN) }
        return pid
    }

    private func reap(_ pid: pid_t) {
        _ = kill(-pid, SIGKILL)
        var st: Int32 = 0
        _ = waitpid(pid, &st, 0)
    }

    /// B-I1 / 62g: a job whose recorded pgid was REUSED by an unrelated group
    /// (a live leader with a different start time) — Stop and terminate signal
    /// nothing outside, and the dead job is not listed.
    @Test func reusedGroupIdIsNeverSignalled() async throws {
        let outside = try spawnOutsideGroup()
        defer { reap(outside) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let child = ProcessTree.liveGroupMembers(pgid: outside, excluding: outside).first
        let jobs = BackgroundJobs()
        // The job's own leader (pid == pgid) as recorded at launch: same pid
        // number, a different start time — i.e. the number was handed out again.
        let staleLeader = ProcessTree.Identity(pid: outside, pgid: outside, startSeconds: 1, startMicroseconds: 2)
        let staleMember = ProcessTree.Identity(pid: 99_999, pgid: outside, startSeconds: 1, startMicroseconds: 3)
        jobs.add(BackgroundJobs.Job(runId: "stale", pid: staleMember.pid, pgid: outside, command: "sleep",
                                    startedAt: Date(), logPath: "/dev/null", identity: staleMember, leader: staleLeader),
                 members: [staleMember])
        #expect(jobs.list().isEmpty, "a job whose group id was reused is listed as alive")
        jobs.add(BackgroundJobs.Job(runId: "stale2", pid: staleMember.pid, pgid: outside, command: "sleep",
                                    startedAt: Date(), logPath: "/dev/null", identity: staleMember, leader: staleLeader),
                 members: [staleMember])
        _ = await jobs.stop(runId: "stale2", grace: 0.3)
        jobs.add(BackgroundJobs.Job(runId: "stale3", pid: staleMember.pid, pgid: outside, command: "sleep",
                                    startedAt: Date(), logPath: "/dev/null", identity: staleMember, leader: nil),
                 members: [])
        await jobs.stopAll(grace: 0.3)
        #expect(kill(outside, 0) == 0, "the outside group leader was signalled")
        if let child { #expect(ProcessTree.isAlive(child), "the outside group's member was signalled") }
    }

    /// 62g: when no process owns pid == pgid and none of the job's recorded
    /// members is alive in the group, the group is not signalled — even if a
    /// group with that id has members (an outsider whose leader exited).
    @Test func groupWithoutALiveRecordedMemberIsNotSignalled() async throws {
        let outside = try spawnOutsideGroup()
        defer { reap(outside) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let jobs = BackgroundJobs()
        let job = BackgroundJobs.Job(runId: "j", pid: 99_998, pgid: 99_997, command: "x", startedAt: Date(),
                                     logPath: "/dev/null", identity: nil, leader: nil)
        #expect(!jobs.groupIsVerified(job))
        // And a group with a live leader that is NOT the recorded one.
        let mismatched = BackgroundJobs.Job(runId: "k", pid: outside, pgid: outside, command: "x", startedAt: Date(),
                                            logPath: "/dev/null", identity: nil,
                                            leader: ProcessTree.Identity(pid: outside, pgid: outside, startSeconds: 7,
                                                                         startMicroseconds: 7))
        #expect(!jobs.groupIsVerified(mismatched))
    }

    /// The normal path still kills the whole job tree, and B-M4: a job member
    /// that left the group (setsid) after it was registered is still stopped.
    @Test func stopKillsTheJobTreeIncludingAMemberThatLeftTheGroup() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        let pidFile = fx.home.appendingPathComponent("p")
        let (r, _) = await s.exec("sleep 0.6; exec perl -e 'use POSIX; open(my $f, \">\", \"\(pidFile.path)\"); "
                                  + "print $f $$; close $f; POSIX::setsid(); sleep 300'",
                                  background: true, runId: "bg-setsid")
        #expect(r.backgroundPid != nil)
        let pid = try #require(await readPid(pidFile))
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(getpgid(pid) == pid, "the job did not leave its group (setsid)")
        #expect(s.backgroundJobs.list().contains { $0.runId == "bg-setsid" })
        await s.stop(runId: "bg-setsid")
        #expect(await processGone(pid), "a member that left the group survived Stop")
        // A plain tree (grandchildren in the group) is still killed whole.
        let (t, _) = await s.exec("sleep 301 & sleep 302 & wait", background: true, runId: "bg-tree")
        let rep = try #require(t.backgroundPid)
        try await Task.sleep(nanoseconds: 200_000_000)
        let members = ProcessTree.liveGroupMembers(pgid: getpgid(rep), excluding: -1)
        #expect(members.count >= 3, "\(members)")
        await s.terminate()
        for m in members { #expect(await processGone(m.pid), "job member \(m.pid) survived terminate") }
    }

    // MARK: Ruling 62f — env families

    @Test func programPickingFamiliesFromFinalVerificationAreNotCarried() {
        for n in ["GH_PAGER", "BAT_PAGER", "DELTA_PAGER", "GH_BROWSER", "CLOUDSDK_PYTHON",
                  "PIPX_DEFAULT_PYTHON", "VIRTUALENV_PYTHON", "POETRY_PYTHON", "PYENV_VERSION",
                  "GHC_ENVIRONMENT", "COVERAGE_PROCESS_START", "SUDO_ASKPASS", "SSH_ASKPASS",
                  "EXTERNAL_DIFF", "NODE_VERSION"] {
            #expect(!ShellSession.isCarriableEnvName(n), "\(n) is carriable")
        }
        for ok in ["FOO", "MY_SETTING", "AWS_REGION", "PORT", "DEBUG", "APP_ENV_NAME"] {
            #expect(ShellSession.isCarriableEnvName(ok), "\(ok) dropped")
        }
    }

    @Test func publicRedactUsesTheFullModelTextPipeline() {
        let token = "sk-proj-FaKe" + String(repeating: "Ab3", count: 16)
        for prefix in ["\u{1B} ", "\u{1B}(", "\u{1B}7", ""] {
            let out = ShellRedactor.shared.redact("key: \(prefix)\(token) done")
            #expect(!out.contains(String(token.dropFirst(3).prefix(12))), "raw tail after \(prefix.debugDescription)")
        }
        #expect(ShellRedactor.shared.redact("nothing secret here") == "nothing secret here")
    }

    @Test func codeLoadingFamiliesFromRuling62fAreNotCarried() async throws {
        let names = ["RM", "AR", "AS", "LD", "NM", "CC", "CXX", "CPP", "FC", "F77", "STRIP", "RANLIB", "OBJCOPY",
                     "OBJDUMP", "LEX", "YACC", "M4", "MAKE", "INSTALL", "PKG_CONFIG", "PKG_CONFIG_LIBDIR",
                     "TCL_LIBRARY", "TK_LIBRARY", "VIMINIT", "EXINIT", "VIMRUNTIME", "GVIMINIT", "EMACSLOADPATH",
                     "UV_PYTHON", "RUSTC", "RUSTC_WRAPPER", "SWIFT_EXEC", "TOOLCHAINS", "SDKROOT",
                     "CMAKE_C_COMPILER_LAUNCHER", "BROWSER", "SVN_EDITOR", "FCEDIT", "CONDA_EXE", "R_PROFILE_USER",
                     "FZF_DEFAULT_COMMAND", "TEXINPUTS", "DOTNET_STARTUP_HOOKS", "TMOUT", "MY_TOOL",
                     "FOO_INTERPRETER", "X_PROGRAM", "Y_BINARY", "Z_BIN", "W_CMD", "V_COMMAND", "Q_RUNTIME"]
        for n in names { #expect(!ShellSession.isCarriableEnvName(n), "\(n) is carriable") }
        for ok in ["FOO", "MY_SETTING", "AWS_REGION", "VIRTUAL_ENV_PROMPT", "PORT", "DEBUG"] {
            #expect(ShellSession.isCarriableEnvName(ok), "\(ok) dropped")
        }
        // End to end: the verifier's proved code-loading cases don't reach the next command.
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let hit = fx.home.appendingPathComponent("viminit.hit")
        _ = await s.exec("export RM='echo HIJ-RM' TCL_LIBRARY=\"$PWD\" VIMINIT=\"call writefile([], '\(hit.path)')\" "
                         + "EXINIT=\"call writefile([], '\(hit.path)')\" VIMRUNTIME=\"$PWD\" KEEP=1")
        let (r, out) = await s.exec("echo \"rm=${RM:-unset} tcl=${TCL_LIBRARY:-unset} vi=${VIMINIT:-unset} "
                                    + "ex=${EXINIT:-unset} rt=${VIMRUNTIME:-unset} keep=$KEEP\"; "
                                    + "/usr/bin/vim -es -u DEFAULTS -c q </dev/null >/dev/null 2>&1; true")
        #expect(r.exitCode == 0)
        #expect(out.contains("rm=unset tcl=unset vi=unset ex=unset rt=unset keep=1"), "\(out)")
        #expect(!FileManager.default.fileExists(atPath: hit.path), "VIMINIT/EXINIT ran in the next command")
        await s.terminate()
    }

    // MARK: B minors — the state report

    /// B-M1: an oversized report is discarded whole (the previous env and cwd
    /// are kept), never truncated and adopted.
    @Test func oversizedStateReportKeepsThePreviousState() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export ZZZ=old")
        _ = await s.exec("export AAA=1 MMM=$(head -c 300000 /dev/zero | tr '\\0' a) ZZZ=new; cd sub")
        let (_, out) = await s.exec("echo \"zzz=$ZZZ aaa=${AAA:-unset}\"; pwd")
        #expect(out == "zzz=old aaa=unset\n\(fx.home.path)\n", "\(out)")
        await s.terminate()
    }

    /// B-M2: a relative cwd in a (forged) report is rejected.
    @Test func relativeCwdInTheReportIsRejected() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("cd sub")
        for forged in ["../..", ".", "..", "sub"] {
            let (r, _) = await s.exec("trap - EXIT; builtin printf 'AIA1\\0PWD=\(forged)\\0FOO=x\\0' >&3")
            #expect(r.cwd.hasPrefix("/"), "\(forged): \(r.cwd)")
            let (_, out) = await s.exec("pwd; echo \"foo=${FOO:-unset}\"")
            #expect(out == "\(fx.home.appendingPathComponent("sub").path)\nfoo=unset\n", "\(forged): \(out)")
        }
        await s.terminate()
    }

    /// B-M3: the command's own shell state (IFS, functions named like the
    /// report's helpers) can't corrupt the report.
    @Test func reportSurvivesIFSAndShadowingFunctions() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export FOO=1")
        _ = await s.exec("export IFS=x FOO=2")
        var (_, out) = await s.exec("echo \"foo=$FOO\"")
        #expect(out == "foo=2\n", "\(out)")
        _ = await s.exec("IFS=,; printf() { :; }; compgen() { :; }; env() { :; }; export BAR=3")
        (_, out) = await s.exec("echo \"foo=$FOO bar=$BAR\"")
        #expect(out == "foo=2 bar=3\n", "\(out)")
        await s.terminate()
    }

    // MARK: B-M5 — signal deaths

    @Test func signalDeathIsReported() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        for (cmd, sig) in [("kill -TERM $$", SIGTERM), ("kill -KILL $$", SIGKILL), ("exec sh -c 'kill -USR1 $$'", SIGUSR1)] {
            let (r, _) = await s.exec(cmd)
            #expect(r.exitCode == nil, "\(cmd)")
            #expect(r.signal == sig, "\(cmd): signal \(String(describing: r.signal))")
        }
        let (ok, _) = await s.exec("exit 3")
        #expect(ok.exitCode == 3 && ok.signal == nil)
        await s.terminate()
    }

    // MARK: Ruling 62h — the model text end to end

    /// The model text is one redaction of the raw output: a value printed after
    /// a pause longer than the drawer's hold is masked whole in the model text,
    /// colours are stripped, progress overwrites collapse; the drawer never
    /// shows the value.
    @Test func modelOutputIsRedactedFromTheRawOutput() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, drawer) = await s.exec("printf 'API_KEY=FaKeValue0123456789\\n\\033[31mred\\033[0m\\n'; "
                                       + "printf 'step 1\\rstep 2\\rdone\\n'; printf 'tok sk-proj-'; sleep 1.3; "
                                       + "printf 'AbCdEfGhIjKlMnOpQrStUvWx end\\n'")
        #expect(r.exitCode == 0)
        #expect(r.modelOutput == "API_KEY=[REDACTED:generic_secret_assignment]\nred\ndone\n"
                + "tok [REDACTED:openai_api_key] end\n", "\(r.modelOutput.debugDescription)")
        #expect(r.modelOutputTruncatedBytes == 0)
        #expect(!drawer.contains("AbCdEfGh") && !drawer.contains("FaKeValue"), "\(drawer.debugDescription)")
        await s.terminate()
    }

    @Test func modelOutputReportsTruncation() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(outputCap: 4096)
        let (r, _) = await s.exec("printf 'first\\n'; head -c 20000 /dev/zero | tr '\\0' x")
        #expect(r.truncatedBytes > 0)
        #expect(r.modelOutputTruncatedBytes == 20_000, "\(r.modelOutputTruncatedBytes)")
        #expect(r.modelOutput == "first\n[… 20000 bytes omitted …]\n", "\(r.modelOutput.debugDescription)")  // Ruling 82c
        await s.terminate()
    }

    /// The privileged path carries a model text too.
    @Test func privilegedRunHasModelOutput() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(privilegedProgram: "/bin/echo")
        let (r, _) = await s.exec("", privilegedArgv: ["sudo", "-k", "token=FaKeValue0123456789"])
        #expect(r.modelOutput == "-k -- token=[REDACTED:generic_secret_assignment]\n", "\(r.modelOutput.debugDescription)")
        await s.terminate()
    }
}
#endif
