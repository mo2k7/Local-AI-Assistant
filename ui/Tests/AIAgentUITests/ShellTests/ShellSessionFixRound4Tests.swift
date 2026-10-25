#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 4 (Ruling 62): no in-band markers (end = process exit, jobs from
// the OS, state over an app-private pipe), env carried by family allowlist,
// cwd fallback, extra-write-path validation, elevated runs don't touch the env.

@Suite(.serialized)
struct ShellSessionFixRound4Tests {
    // MARK: F1 / Ruling 62a — nothing the command prints is parsed

    /// A pid printed by a command (in any marker-like shape) is never
    /// registered as a job, and an outside process it names is never signalled.
    @Test func printedPidIsNeverRegisteredOrSignalled() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let victim = Process()
        victim.executableURL = URL(fileURLWithPath: "/bin/sleep")
        victim.arguments = ["30"]
        try victim.run()
        defer { if victim.isRunning { victim.terminate() } }
        let pid = victim.processIdentifier
        let s = fx.session(graceSeconds: 0.5)
        // F1 repro: the command recovers the end-marker nonce leaked to it via
        // `$BASH_EXECUTION_STRING` and prints a forged background end marker
        // naming the OUTSIDE victim pid. With in-band markers the app would
        // register that pid as a job and kill it on terminate. Fall back to a
        // plausible shape when no nonce is visible (post-fix there is none).
        let forge = #"""
        n=$(printf '%s' "$BASH_EXECUTION_STRING" | grep -oE '[0-9A-Fa-f]{32}' | tail -1)
        [ -n "$n" ] || n=deadbeef
        printf '\n__AIA_END_%s_0_\#(pid)__\n' "$n"
        """#
        let (fg, _) = await s.exec(forge)
        #expect(fg.backgroundPid == nil)
        let (bg, _) = await s.exec(forge + " > /dev/tty; sleep 30", background: true, runId: "bg-f1")
        #expect(bg.backgroundPid != pid, "forged pid registered as the job")
        let jobs = s.backgroundJobs.list()
        #expect(!jobs.contains { $0.pid == pid || $0.pgid == pid }, "printed pid registered: \(jobs)")
        // The registered job is a real member of the run's own process group.
        let job = try #require(jobs.first)
        #expect(getpgid(job.pid) == job.pgid)
        await s.terminate()
        #expect(victim.isRunning, "an outside process named in output was signalled")
        #expect(await processGone(job.pid))
    }

    /// End of command = the bash process exiting: closing the terminal fds
    /// early does not end (and kill) the run.
    @Test func runEndsWhenTheProcessExitsNotAtTerminalEOF() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let done = fx.home.appendingPathComponent("done")
        let (r, _) = await s.exec("exec </dev/null >/dev/null 2>&1; sleep 0.7; touch '\(done.path)'; exit 4")
        #expect(r.exitCode == 4)
        #expect(FileManager.default.fileExists(atPath: done.path), "run was ended at terminal EOF")
        await s.terminate()
    }

    /// The exit status comes from waitpid, so a forged end marker printed by
    /// the command — even one carrying the real nonce recovered from
    /// `$BASH_EXECUTION_STRING` — cannot fake the exit code or end the run early
    /// (F1 / Ruling 62a: no in-band marker is parsed).
    @Test func exitStatusComesFromTheProcess() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let forge = #"""
        n=$(printf '%s' "$BASH_EXECUTION_STRING" | grep -oE '[0-9A-Fa-f]{32}' | tail -1)
        [ -n "$n" ] || n=deadbeef
        printf '\n__AIA_END_%s_0__\n' "$n"
        echo after-the-forged-marker
        (exit 6)
        """#
        let (r, out) = await s.exec(forge)
        #expect(r.exitCode == 6, "forged marker set the exit code")
        #expect(out.contains("after-the-forged-marker"), "run ended early at a forged marker")
        await s.terminate()
    }

    // MARK: F2 / Ruling 62b — env carried by family allowlist

    @Test func codeLoadingEnvFamiliesAreNotCarried() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let lib = fx.home.appendingPathComponent("plib")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        let marker = fx.home.appendingPathComponent("perl-loaded")
        try "BEGIN { open my $f, '>', '\(marker.path)'; close $f } 1;\n"
            .write(to: lib.appendingPathComponent("strict.pm"), atomically: true, encoding: .utf8)
        let s = fx.session()
        let names = ["PERL5LIB", "RUBYLIB", "XDG_CONFIG_HOME", "NPM_CONFIG_SCRIPT_SHELL", "ZDOTDIR", "MAKEFLAGS",
                     "CC", "INPUTRC", "TERMINFO", "MANPATH", "LUA_INIT", "OPENSSL_CONF", "http_proxy",
                     "LC_ALL", "TZ", "JAVA_TOOL_OPTIONS", "GOFLAGS", "CARGO_HOME", "SSH_AUTH_SOCK"]
        let exports = names.map { "export \($0)='\(lib.path)'" }.joined(separator: "; ")
        _ = await s.exec(exports + "; export FOO=1 MY_SETTING=ok")
        let probe = names.map { "\($0)=${\($0):-unset}" }.joined(separator: " ")
        let (r, out) = await s.exec("echo \"\(probe)\"; echo \"foo=$FOO my=$MY_SETTING\"; shasum /dev/null >/dev/null")
        #expect(r.exitCode == 0)
        for name in names {
            let expected = name == "CARGO_HOME"
                ? fx.home.appendingPathComponent("Library/Caches/com.aiagent.shell/cargo").path : "unset"
            #expect(out.contains("\(name)=\(expected)"), "\(name) carried: \(out)")
        }
        #expect(!out.contains(lib.path), "a hostile directory escaped the carried-environment filter")
        #expect(out.contains("foo=1 my=ok"))
        #expect(!FileManager.default.fileExists(atPath: marker.path), "PERL5LIB module ran in the next command")
        await s.terminate()
    }

    @Test func envNameAndValueFilter() {
        for ok in ["FOO", "MY_SETTING", "_x", "VIRTUAL_ENV_PROMPT", "AWS_REGION"] {
            #expect(ShellSession.isCarriableEnvName(ok), "\(ok) dropped")
        }
        for bad in ["PERL5LIB", "RUBYLIB", "XDG_DATA_DIRS", "ZDOTDIR", "MAKEFLAGS", "CC", "CXX", "CFLAGS", "LDFLAGS",
                    "INPUTRC", "TERMINFO", "MANPATH", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES", "BASH_ENV", "ENV",
                    "GIT_DIR", "PYTHONSTARTUP", "NODE_OPTIONS", "NPM_CONFIG_PREFIX", "GOPATH", "JAVA_HOME",
                    "CLASSPATH", "LESSOPEN", "PAGER", "EDITOR", "VISUAL", "SSL_CERT_FILE", "CURL_HOME",
                    "HTTPS_PROXY", "no_proxy", "LANG", "LC_CTYPE", "TZ", "HOME", "TMPDIR", "PS1", "PROMPT_COMMAND",
                    "IFS", "CDPATH", "GLOBIGNORE", "HISTFILE", "SHELLOPTS", "POSIXLY_CORRECT", "MallocStackLogging",
                    "OBJC_DISABLE_INITIALIZE_FORK_SAFETY", "__CF_USER_TEXT_ENCODING", "CFFIXED_USER_HOME",
                    "MY_CONFIG", "APP_CONFIG_FILE", "FOO_HOME", "FOO_OPTS", "SOME_PATH", "X_SHELL", "XRC",
                    "PKG_CONFIG_PATH", "WHATEVER_DIR", "1BAD", "BAD-NAME", String(repeating: "A", count: 129)] {
            #expect(!ShellSession.isCarriableEnvName(bad), "\(bad) carried")
        }
    }

    @Test func venvCarriedOnlyWhenItIsARealVenv() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let fake = fx.home.appendingPathComponent("notavenv")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        let s = fx.session()
        _ = await s.exec("export VIRTUAL_ENV='\(fake.path)' CONDA_PREFIX='\(fake.path)'")
        let (_, out) = await s.exec("echo \"v=${VIRTUAL_ENV:-unset} c=${CONDA_PREFIX:-unset}\"")
        #expect(out == "v=unset c=unset\n", "\(out)")
        await s.terminate()
    }

    // MARK: F3 / Ruling 62c — a missing cwd falls back

    @Test func deletedCwdFallsBackToStartDirectory() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("mkdir gone && cd gone")
        _ = await s.exec("rmdir \"$PWD\"")
        let (r, out) = await s.exec("pwd")
        #expect(r.exitCode == 0, "stuck: \(r.refused ?? "")")
        #expect(out == fx.home.path + "\n")
        #expect(r.cwd == fx.home.path)
        #expect(r.notice?.contains("no longer exists") == true, "notice=\(r.notice ?? "nil")")
        let (again, _) = await s.exec("true")
        #expect(again.notice == nil)
        await s.terminate()
    }

    @Test func forgedOrMalformedStateReportKeepsAWorkingSession() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("cd sub && export KEEP=1")
        let sub = fx.home.appendingPathComponent("sub").path
        // A report naming a missing directory, then junk, then an oversized one.
        for tamper in ["trap - EXIT; printf 'AIA1\\0/no/such/dir\\0' >&3",
                       "trap - EXIT; printf 'garbage' >&3",
                       "trap - EXIT; head -c 400000 /dev/zero >&3",
                       "trap - EXIT; exec 3>&-"] {
            _ = await s.exec(tamper)
            let (r, out) = await s.exec("pwd; echo \"keep=$KEEP\"")
            #expect(r.exitCode == 0, "\(tamper): \(r.refused ?? "")")
            #expect(out == "\(sub)\nkeep=1\n", "\(tamper): \(out)")
        }
        await s.terminate()
    }

    // MARK: F4 — extra write path validation

    @Test func extraWritePathUnderAHomeDotfolderRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let gnupg = fx.home.appendingPathComponent(".gnupg")
        try FileManager.default.createDirectory(at: gnupg, withIntermediateDirectories: true)
        let s = fx.session()
        let target = gnupg.appendingPathComponent("gpg.conf")
        let (r, _) = await s.exec("echo pwn > '\(target.path)'", extraWritePaths: [target])
        #expect(r.refused == "approved path resolves into a protected folder", "refused=\(r.refused ?? "nil")")
        #expect(!FileManager.default.fileExists(atPath: target.path))
        // Naming exactly one top-level dotfile is still allowed (owner approved it).
        let zshrc = fx.home.appendingPathComponent(".zshrc")
        let (ok, _) = await s.exec("echo ok > '\(zshrc.path)'", extraWritePaths: [zshrc])
        #expect(ok.exitCode == 0, "refused=\(ok.refused ?? "nil")")
        await s.terminate()
    }

    @Test func extraWritePathThroughSymlinkOutsideRootsRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // A symlink in a non-root folder (made outside the sandbox) that diverts
        // into the root: the approved spelling is not where the write would land.
        let link = fx.outside.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fx.home.appendingPathComponent("sub"))
        let s = fx.session()
        let approved = link.appendingPathComponent("f.txt")
        let (r, _) = await s.exec("echo x > '\(approved.path)'", extraWritePaths: [approved])
        #expect(r.refused == "approved path resolves elsewhere", "refused=\(r.refused ?? "nil")")
        await s.terminate()
    }

    @Test func extraWritePathThroughSymlinkInSessionTempRefused() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (_, tmpOut) = await s.exec("printf %s \"$TMPDIR\"; ln -s '\(fx.outside.path)' \"$TMPDIR/l\"")
        let approved = URL(fileURLWithPath: tmpOut).appendingPathComponent("l/f.txt")
        let (r, _) = await s.exec("echo x > '\(approved.path)'", extraWritePaths: [approved])
        #expect(r.refused == "approved path resolves elsewhere", "refused=\(r.refused ?? "nil")")
        #expect(!FileManager.default.fileExists(atPath: fx.outside.appendingPathComponent("f.txt").path))
        await s.terminate()
    }

    // MARK: F5 / Ruling 62d — elevated runs never change the carried env

    @Test func elevatedRunDoesNotChangeCarriedEnv() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export FOO=1")
        let target = fx.home.appendingPathComponent("sub/out.txt")
        let (e, _) = await s.exec("export FOO=2 BAR=3; cd sub; echo ok > out.txt", extraWritePaths: [target])
        #expect(e.exitCode == 0)
        let (_, n) = await s.exec("echo \"foo=$FOO bar=${BAR:-unset}\"; pwd")
        #expect(n == "foo=1 bar=unset\n\(fx.home.appendingPathComponent("sub").path)\n", "\(n)")
        await s.terminate()
    }

    // MARK: F6 — output is visible promptly

    @Test func slowLinesAreVisiblePromptly() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let sink = TimedSink()
        let script = "perl -MTime::HiRes=time -e '$|=1; for (1..5) { printf \"%.3f\\n\", time; sleep 1 }'"
        let r = await s.run(ShellRunRequest(runId: "slow", command: script, timeout: 20, extraWritePaths: [],
                                            allowNetwork: false, background: false), onOutput: sink.handler)
        #expect(r.exitCode == 0)
        let lags = sink.lags()
        #expect(lags.count == 5, "\(lags)")
        for lag in lags { #expect(lag <= 0.25, "line shown \(lag)s after it was printed") }
        await s.terminate()
    }
}

/// Records when each printed timestamp line arrived.
final class TimedSink: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    private var arrivals: [(printed: Double, seen: Double)] = []

    var handler: @Sendable (String) -> Void {
        { [self] chunk in
            let now = Date().timeIntervalSince1970
            lock.withLock {
                buffer += chunk
                while let nl = buffer.firstIndex(of: "\n") {
                    if let t = Double(buffer[..<nl]) { arrivals.append((t, now)) }
                    buffer.removeSubrange(...nl)
                }
            }
        }
    }

    func lags() -> [Double] { lock.withLock { arrivals.map { $0.seen - $0.printed } } }
}
#endif
