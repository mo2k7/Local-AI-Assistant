#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Task S3: the chat shell's execution engine. Real /bin/bash under real
// sandbox-exec, in temp folders (hermetic: the only network is a 127.0.0.1
// listener these tests open themselves).

@Suite(.serialized)
struct ShellSessionTests {
    // MARK: Session state

    @Test func persistsCwdAndExports() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let sub = fx.home.appendingPathComponent("sub").path
        let (r1, out1) = await s.exec("cd sub && export FOO='bar baz'")
        #expect(r1.exitCode == 0)
        #expect(out1 == "")
        #expect(r1.cwd == sub)
        let (r2, out2) = await s.exec("pwd; printf '%s\\n' \"$FOO\"")
        #expect(r2.exitCode == 0)
        #expect(out2 == "\(sub)\nbar baz\n")           // exact: no echo, no framing, no marker
        #expect(r2.cwd == sub)
        await s.terminate()
    }

    @Test func pagerDisabledInEnvironment() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec("echo \"$PAGER|$GIT_PAGER|$GIT_TERMINAL_PROMPT|$TERM\"")
        #expect(r.exitCode == 0)
        #expect(out == "cat|cat|0|dumb\n")
        // Nothing else from the app's environment leaks in.
        let (_, names) = await s.exec("env | cut -d= -f1 | grep -v '^_$' | sort | tr '\\n' ' '")
        let gitKeys = (0...8).map { "GIT_CONFIG_KEY_\($0)" }.joined(separator: " ")
        let gitValues = (0...8).map { "GIT_CONFIG_VALUE_\($0)" }.joined(separator: " ")
        let baseExpected = "CFFIXED_USER_HOME CLICOLOR DIRHELPER_USER_DIR_SUFFIX GIT_ATTR_NOSYSTEM GIT_ATTR_SOURCE GIT_CONFIG_COUNT \(gitKeys) GIT_CONFIG_NOSYSTEM "
            + "\(gitValues) GIT_NO_LAZY_FETCH GIT_PAGER GIT_TEMPLATE_DIR GIT_TERMINAL_PROMPT GREP_COLORS HISTFILE HOME LANG "
            + "NO_COLOR PAGER PATH PWD SHLVL TERM TMPDIR __CFPREFERENCES_AVOID_DAEMON "
        let caches = "CARGO_HOME CLANG_MODULE_CACHE_PATH GOCACHE GOMODCACHE HOMEBREW_CACHE PIP_CACHE_DIR PNPM_STORE_DIR "
            + "POETRY_CACHE_DIR SWIFTPM_MODULECACHE_OVERRIDE UV_CACHE_DIR XDG_CACHE_HOME YARN_CACHE_FOLDER npm_config_cache"
        let expected = (baseExpected + caches).split(separator: " ").sorted().joined(separator: " ") + " "
        #expect(names == expected)
        await s.terminate()
    }

    @Test func historyExpansionDisabled() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec("echo hi; echo !!")
        #expect(r.exitCode == 0)
        #expect(out == "hi\n!!\n")
        let (opts, oout) = await s.exec("set -o | grep -E '^(histexpand|history) ' | tr -s ' \t' ' '; "
                                        + "shopt extglob dotglob nullglob failglob | tr -s ' \t' ' '; "
                                        + "alias | wc -l | tr -d ' '; echo \"HISTFILE=$HISTFILE\"")
        #expect(opts.exitCode == 0)
        #expect(oout == "histexpand off\nhistory off\nextglob off\ndotglob off\nnullglob off\nfailglob off\n0\n"
                + "HISTFILE=/dev/null\n")
        await s.terminate()
    }

    @Test func noAnsiColorInGrepOutput() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec("printf 'alpha\\nbeta\\n' > f.txt; mkdir -p d; grep --color=auto alpha f.txt; ls -G; "
                                    + "echo \"[$NO_COLOR|$CLICOLOR|$GREP_COLORS]\"")
        #expect(r.exitCode == 0)
        #expect(!out.contains("\u{1B}["), "ANSI escape in: \(out.debugDescription)")
        #expect(out.contains("alpha\n"))
        #expect(out.contains("[1|0|]\n"))
        await s.terminate()
    }

    /// Ruling 20a: a repository's own .git/config can't make "read-only" git
    /// commands run code (core.fsmonitor, diff.external, core.pager, hooks).
    @Test func gitConfigHardenedInEnvironment() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        guard isGitAtLeast231() else { return }
        // The attack repo is built OUTSIDE the sandbox (the default profile
        // denies git init / .git/config / .git/hooks writes — see C2). Markers
        // point into a sandbox-WRITABLE dir, so their absence proves the env
        // hardening, not the sandbox, neutralised the repo config.
        let repo = try makeRepo(at: fx.home.appendingPathComponent("repo"))
        let markers = fx.home.appendingPathComponent("markers")        // writable from the sandbox
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try runGit(["config", "core.fsmonitor", "touch \(markers.path)/pwned"], in: repo)
        try runGit(["config", "diff.external", "touch \(markers.path)/pwned2"], in: repo)
        try runGit(["config", "core.pager", "touch \(markers.path)/pwned3; cat"], in: repo)
        let hook = repo.appendingPathComponent(".git/hooks/post-checkout")
        try "#!/bin/sh\ntouch \(markers.path)/pwned4\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try "one\ntwo\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)

        let s = fx.session()
        let (status, _) = await s.exec("cd '\(repo.path)' && git status --short")
        #expect(status.exitCode == 0)
        let (diff, dout) = await s.exec("cd '\(repo.path)' && git diff; git log --oneline; git checkout -q -b other")
        #expect(diff.exitCode == 0)
        #expect(dout.contains("+two"))                         // git's own diff ran, not the external one
        let (_, listing) = await s.exec("ls -A '\(markers.path)'")
        for marker in ["pwned", "pwned2", "pwned3", "pwned4"] {
            #expect(!listing.split(whereSeparator: \.isNewline).contains(Substring(marker)), "\(marker) was created")
        }
        let (_, gitEnv) = await s.exec("env | grep '^GIT_' | sort | tr '\\n' ' '")
        for pair in ["GIT_ATTR_SOURCE=4b825dc642cb6eb9a060e54bf8d69288fbee4904", "GIT_ATTR_NOSYSTEM=1",
                     "GIT_NO_LAZY_FETCH=1", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_KEY_8=core.attributesFile",
                     "GIT_CONFIG_VALUE_8=/dev/null"] {
            #expect(gitEnv.contains(pair), "missing \(pair)")
        }
        await s.terminate()
    }

    @Test func exitCodeParsed() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        #expect(await s.exec("(exit 7)").0.exitCode == 7)
        #expect(await s.exec("false").0.exitCode == 1)
        let (ok, out) = await s.exec("echo hi # a trailing comment must not swallow the frame")
        #expect(ok.exitCode == 0)
        #expect(out == "hi\n")
        let (heredoc, hout) = await s.exec("cat <<'EOF'\nline one\nEOF\n(exit 4)")
        #expect(heredoc.exitCode == 4)
        #expect(hout == "line one\n")
        // A command that reads stdin can't steal the frame: it waits (here: hits the timeout).
        let (reader, _) = await s.exec("read -r line; echo \"stolen:$line\"", timeout: 1)
        #expect(reader.timedOut)
        // `exit` ends the shell; its status is reported and a fresh shell takes over.
        #expect(await s.exec("exit 3").0.exitCode == 3)
        let (alive, aout) = await s.exec("echo alive")
        #expect(alive.exitCode == 0)
        #expect(aout == "alive\n")
        #expect(!aout.contains("__AIA_END_"))
        await s.terminate()
    }

    @Test func forgedMarkerDoesNotEndTheRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec("printf '\\n__AIA_END_00000000_0__\\n'; echo after; (exit 5)")
        #expect(r.exitCode == 5)
        #expect(out.contains("after"))
        await s.terminate()
    }

    // MARK: Sandbox: writes

    @Test func writeOutsideRootsDeniedBySandbox() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let target = fx.outside.appendingPathComponent("f.txt")
        let (r, out) = await s.exec("echo pwned > '\(target.path)'")
        #expect(r.exitCode != 0)
        #expect(out.contains("Operation not permitted"))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        // Through a symlink inside the root.
        let (r2, _) = await s.exec("ln -s '\(fx.outside.path)' link && echo pwned > link/g.txt")
        #expect(r2.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: fx.outside.appendingPathComponent("g.txt").path))
        // Through constructs a classifier can't parse.
        let (r3, _) = await s.exec("eval \"$(printf 'echo x > %s/h.txt' '\(fx.outside.path)')\"")
        #expect(r3.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: fx.outside.appendingPathComponent("h.txt").path))
        // A hard link to an outside file is refused too.
        let victim = fx.outside.appendingPathComponent("victim.txt")
        try "orig".write(to: victim, atomically: true, encoding: .utf8)
        _ = await s.exec("ln '\(victim.path)' hl && echo pwned >> hl")
        #expect(try String(contentsOf: victim, encoding: .utf8) == "orig")
        // A nested, permissive sandbox can't loosen the outer one.
        let (r4, _) = await s.exec("sandbox-exec -p '(version 1)(allow default)' /usr/bin/touch '\(fx.outside.path)/n.txt'")
        #expect(r4.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: fx.outside.appendingPathComponent("n.txt").path))
        // Writes inside the root and to $TMPDIR work.
        let (ok, _) = await s.exec("echo fine > inside.txt && echo t > \"$TMPDIR/t.txt\" && cat \"$TMPDIR/t.txt\"")
        #expect(ok.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: fx.home.appendingPathComponent("inside.txt").path))
        await s.terminate()
    }

    /// The session's control folder (command files, the git diff wrapper)
    /// sits next to $TMPDIR but is never writable from the shell.
    @Test func controlFolderNotWritable() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec("""
            c="$(dirname "$TMPDIR")/ctrl"; ls "$c" >/dev/null && echo listed
            echo 'touch /tmp/x' > "$c/evil.sh" || echo denied-new
            echo 'exit 0' >> "$c/git-external-diff.sh" || echo denied-wrapper
            rm -f "$c/git-external-diff.sh" || echo denied-rm
            """)
        #expect(r.refused == nil)
        #expect(out.contains("listed"))
        for word in ["denied-new", "denied-wrapper", "denied-rm"] { #expect(out.contains(word), "\(word)") }
        await s.terminate()
    }

    @Test func writeToDeniedDotfileBlockedInsideRoot() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let zshrc = fx.home.appendingPathComponent(".zshrc")
        try "orig".write(to: zshrc, atomically: true, encoding: .utf8)
        let s = fx.session()
        for command in ["echo pwned >> ~/.zshrc",
                        "mkdir -p ~/.ssh && echo key >> ~/.ssh/authorized_keys",
                        "mkdir -p ~/.config/evil",
                        "mkdir -p ~/Library/LaunchAgents",
                        "echo x > sub/a && mv sub/a ~/.bash_profile",
                        "ln -s /tmp ~/.evil-link",
                        "mv ~/.zshrc moved-out",
                        "rm -f ~/.zshrc",
                        "chmod 000 ~/.zshrc"] {
            let (r, _) = await s.exec(command)
            #expect(r.exitCode != 0, "\(command) succeeded")
        }
        let fm = FileManager.default
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "orig")
        #expect((try FileManager.default.attributesOfItem(atPath: zshrc.path)[.posixPermissions] as? Int) != 0)
        for name in [".ssh", ".config", "Library/LaunchAgents", ".bash_profile", ".evil-link"] {
            #expect(!fm.fileExists(atPath: fx.home.appendingPathComponent(name).path), "\(name) was created")
        }
        // The app creates only its fixed cache before a run; the attempted LaunchAgent
        // directory is still denied, and no other Library subtree appeared.
        #expect(try fm.contentsOfDirectory(atPath: fx.home.appendingPathComponent("Library").path) == ["Caches"])
        #expect(try fm.contentsOfDirectory(atPath: fx.home.appendingPathComponent("Library/Caches").path) == ["com.aiagent.shell"])
        // Dot entries deeper inside the root are ordinary files.
        let (ok, _) = await s.exec("mkdir -p notes && echo n > notes/.hidden")
        #expect(ok.exitCode == 0)
        await s.terminate()
    }

    @Test func extraWritePathAllowsOnlyThatPath() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let a = fx.outside.appendingPathComponent("a.txt")
        let b = fx.outside.appendingPathComponent("b.txt")
        let (r, _) = await s.exec("echo approved > '\(a.path)'", extraWritePaths: [a])
        #expect(r.exitCode == 0)
        #expect(try String(contentsOf: a, encoding: .utf8) == "approved\n")
        let (rb, _) = await s.exec("echo nope > '\(b.path)'", extraWritePaths: [a])
        #expect(rb.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: b.path))
        // Back to the default profile: the approval was for that one run.
        let (again, _) = await s.exec("echo again >> '\(a.path)'")
        #expect(again.exitCode != 0)
        #expect(try String(contentsOf: a, encoding: .utf8) == "approved\n")
        // An approved path re-allows one denied dotfile, and only it.
        let zshrc = fx.home.appendingPathComponent(".zshrc")
        let (dot, _) = await s.exec("echo alias >> ~/.zshrc && echo x >> ~/.bashrc", extraWritePaths: [zshrc])
        #expect(dot.exitCode != 0)                                  // .bashrc still denied
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "alias\n")
        #expect(!FileManager.default.fileExists(atPath: fx.home.appendingPathComponent(".bashrc").path))
        await s.terminate()
    }

    @Test func hostilePathCannotBreakOutOfProfile() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // If this name were embedded unescaped it would add a blanket allow rule.
        let hostile = fx.base.appendingPathComponent("r\")(allow file-write*)(deny file-write* (literal \"x\\q",
                                                     isDirectory: true)
        try FileManager.default.createDirectory(at: hostile, withIntermediateDirectories: true)
        let s = ShellSession(sessionId: "hostile", allowedRoots: [hostile], home: fx.home, path: ShellFixture.path,
                             tempRoot: fx.tempRoot)
        let (inside, _) = await s.exec("echo ok > '\(hostile.path)/in.txt'")      // the name has no single quote
        #expect(inside.exitCode == 0)
        let target = fx.outside.appendingPathComponent("escaped.txt")
        let (out, _) = await s.exec("echo pwned > '\(target.path)'")
        #expect(out.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await s.terminate()
    }

    @Test func defaultsWriteCannotEscapeThroughCfprefsd() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // Check the actual service capability without sending a preferences request.
        // Even a regression must never read, write or delete the owner's preferences.
        let source = fx.home.appendingPathComponent("lookup.c")
        let binary = fx.home.appendingPathComponent("lookup")
        try """
        #include <servers/bootstrap.h>
        #include <mach/mach.h>
        int main(void) {
            mach_port_t service = MACH_PORT_NULL;
            kern_return_t result = bootstrap_look_up(bootstrap_port,
                "com.apple.cfprefsd.agent", &service);
            if (result == KERN_SUCCESS) {
                mach_port_deallocate(mach_task_self(), service);
                return 0;
            }
            return 77;
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        compiler.arguments = [source.path, "-o", binary.path]
        try compiler.run(); compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
        let control = Process()
        control.executableURL = binary
        try control.run(); control.waitUntilExit()
        try #require(control.terminationStatus == 0, "The preferences service must exist for this denial test")
        let s = fx.session()
        let (ran, _) = await s.exec("'\(binary.path)'")
        #expect(ran.refused == nil)
        #expect(ran.exitCode == 77)
        await s.terminate()
    }

    // MARK: Sandbox: network

    @Test func networkDeniedByDefault() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let listener = try LoopbackListener(); defer { listener.close() }
        let s = fx.session()
        let (r, out) = await s.exec("exec 3<>/dev/tcp/127.0.0.1/\(listener.port) && echo CONNECTED")
        #expect(r.refused == nil)                              // it ran ...
        #expect(r.exitCode != nil && r.exitCode != 0)          // ... and the connect failed
        #expect(out.contains("Operation not permitted"))       // denied by the sandbox, not refused
        #expect(!out.contains("CONNECTED"))
        await s.terminate()
    }

    @Test func networkAllowedWhenApproved() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let listener = try LoopbackListener(); defer { listener.close() }
        let s = fx.session()
        let connect = "(exec 3<>/dev/tcp/127.0.0.1/\(listener.port)) && echo CONNECTED"
        _ = await s.exec("export CARRIED=in; export PATH=\"/tmp/evil:$PATH\"")
        let (r, out) = await s.exec("\(connect); echo \"carried=${CARRIED:-unset}\"; echo \"path=$PATH\"; "
                                    + "cd sub; export BACK=out", allowNetwork: true)
        #expect(r.exitCode == 0)
        #expect(out.contains("CONNECTED"))
        // Ruling 28: the elevated run starts from the session's FIXED clean
        // environment — a variable the session exported is NOT carried in, and
        // PATH is the session's own, never one a default-sandbox command planted.
        #expect(out.contains("carried=unset"))
        #expect(out.contains("path=\(ShellFixture.path)\n"))
        #expect(r.cwd == fx.home.appendingPathComponent("sub").path)
        // Back on the default profile. Ruling 62d (F5): an elevated run never
        // modifies the carried env — its `export BACK=out` is NOT carried — but
        // its cwd change IS carried.
        let (after, aout) = await s.exec("\(connect); echo \"back=${BACK:-unset}\"; pwd")
        #expect(!aout.contains("CONNECTED"))
        #expect(aout.contains("back=unset"))
        #expect(aout.contains(fx.home.appendingPathComponent("sub").path))
        #expect(after.cwd == fx.home.appendingPathComponent("sub").path)
        await s.terminate()
    }

    // MARK: Timeouts, stop, caps, prompts

    @Test func timeoutKillsGroupAndSessionRecovers() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let sub = fx.home.appendingPathComponent("sub").path
        _ = await s.exec("cd sub && export KEEP=1")
        let pidFile = fx.home.appendingPathComponent("child.pid")
        let started = Date()
        let (r, _) = await s.exec("sleep 30 & echo $! > '\(pidFile.path)'; sleep 30", timeout: 1)
        #expect(r.timedOut)
        #expect(r.exitCode == nil)
        #expect(Date().timeIntervalSince(started) < 8)
        let child = try #require(await readPid(pidFile))
        #expect(await processGone(child), "child \(child) survived the timeout")
        let (next, out) = await s.exec("pwd; echo alive")
        #expect(next.exitCode == 0)
        #expect(out == "\(sub)\nalive\n")                      // fresh shell, same cwd
        await s.terminate()
    }

    @Test func timeoutEscapeAttemptsAreKilled() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 1)
        let p1 = fx.home.appendingPathComponent("p1"), p2 = fx.home.appendingPathComponent("p2")
        let p3 = fx.home.appendingPathComponent("p3")
        let command = """
        nohup sleep 30 >/dev/null 2>&1 & echo $! > '\(p1.path)'
        set -m; sleep 31 & echo $! > '\(p2.path)'; set +m
        perl -MPOSIX -e '$p = fork(); if ($p == 0) { POSIX::setsid(); sleep 30; exit } open F, ">", $ARGV[0]; print F $p; close F; sleep 30' '\(p3.path)' &
        trap '' TERM HUP INT
        sleep 30
        """
        let (r, _) = await s.exec(command, timeout: 1.5)
        #expect(r.timedOut)
        for file in [p1, p2, p3] {
            let pid = try #require(await readPid(file), "\(file.lastPathComponent) missing")
            #expect(await processGone(pid), "\(file.lastPathComponent) (\(pid)) survived")
        }
        await s.terminate()
    }

    @Test func stopKillsForegroundRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        let started = Date()
        let running = Task { await s.exec("sleep 30", timeout: 60, runId: "fg-1") }
        try await Task.sleep(nanoseconds: 700_000_000)
        await s.stop(runId: "fg-1")
        let (r, _) = await running.value
        #expect(r.stopped)
        #expect(!r.timedOut)
        #expect(Date().timeIntervalSince(started) < 6)
        #expect(await s.exec("echo ok").1 == "ok\n")
        await s.terminate()
    }

    @Test func infiniteOutputCapped() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        // Ruling 82c: the drawer keeps rolling; the model text keeps 64 KiB of head and
        // 192 KiB of tail around a marker, and everything else is counted.
        let budget = ShellSession.modelOutputBudget
        let (r, _) = await s.exec("yes", timeout: 2)
        #expect(r.timedOut)
        #expect(r.truncatedBytes > 0 && r.modelOutput.utf8.count <= budget + 64)
        // A finite flood: everything past the budget is counted, the exit status is found
        // behind it, and the end reaches the model.
        let (f, fout) = await s.exec("head -c 3000000 /dev/zero | tr '\\0' a; echo; echo END-OF-FLOOD; (exit 2)",
                                     timeout: 60)
        #expect(f.exitCode == 2)
        #expect(!f.timedOut)
        #expect(fout.hasSuffix("END-OF-FLOOD\n") && f.modelOutput.hasSuffix("END-OF-FLOOD\n"))
        #expect(f.truncatedBytes >= 3_000_000 - budget)
        #expect(await s.exec("echo ok").1 == "ok\n")
        await s.terminate()
    }

    @Test func passwordPromptStopsRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        for command in ["read -r -p 'Password: ' secret; echo \"got $secret\"",
                        "printf 'Password for alice@example.com: ' > /dev/tty; read -r x < /dev/tty",
                        "printf 'Overwrite existing file? [y/N] '; read -r answer"] {
            let started = Date()
            let (r, _) = await s.exec(command, timeout: 30)
            #expect(r.refused == "Interactive prompt detected", "\(command)")
            #expect(r.exitCode == nil)
            #expect(Date().timeIntervalSince(started) < 10)
        }
        // Not a prompt: the word on a finished line.
        let (plain, out) = await s.exec("echo 'Password:'; echo next")
        #expect(plain.refused == nil)
        #expect(plain.exitCode == 0)
        #expect(out == "Password:\nnext\n")
        await s.terminate()
    }

    // MARK: Background jobs

    @Test func backgroundJobListedAndKilledOnTerminate() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        let (r, _) = await s.exec("sleep 30", background: true, runId: "bg-1")
        #expect(r.exitCode == nil) // The real job has not exited yet.
        let jobs = s.backgroundJobs.list()
        #expect(jobs.count == 1)
        let job = try #require(jobs.first)
        #expect(job.runId == "bg-1")
        #expect(job.command == "sleep 30")
        #expect(kill(job.pid, 0) == 0)
        #expect(getpgid(job.pid) == job.pgid)                 // the run's own group
        // A foreground timeout leaves the job alone.
        let (fg, _) = await s.exec("sleep 10", timeout: 0.5)
        #expect(fg.timedOut)
        #expect(kill(job.pid, 0) == 0)
        await s.terminate()
        #expect(await processGone(job.pid))
        #expect(s.backgroundJobs.list().isEmpty)
        let (after, _) = await s.exec("echo hi")
        #expect(after.refused != nil)                         // the session has ended
    }

    @Test func backgroundJobStoppedByRunId() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session(graceSeconds: 0.5)
        _ = await s.exec("trap '' TERM; sleep 30", background: true, runId: "bg-2")
        let job = try #require(s.backgroundJobs.list().first)
        await s.stop(runId: "bg-2")
        #expect(await processGone(job.pid))
        #expect(s.backgroundJobs.list().isEmpty)
        await s.terminate()
    }

    // MARK: Redaction

    @Test func secretsMaskedForDisplay() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let command = """
        echo "token ghp_FaKe0123456789abcdefXYZFaKe012345678"
        echo 'export API_KEY=FAKEapiKEYvalue42'
        printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\nb3BlbnNzaC1rZXktdjEAAAAAFaKeKEYBODY\\n-----END OPENSSH PRIVATE KEY-----\\n'
        echo visible
        """
        let (r, out) = await s.exec(command)
        #expect(r.exitCode == 0)
        for secret in ["ghp_FaKe0123456789abcdefXYZFaKe012345678", "FAKEapiKEYvalue42", "b3BlbnNzaC1rZXktdjEAAAAAFaKeKEYBODY"] {
            #expect(!out.contains(secret), "\(secret) leaked")
        }
        #expect(out.contains("[\(ShellRedactor.tag):"))                   // [REDACTED:<name>]
        #expect(out.contains("visible"))
        await s.terminate()
    }

    // MARK: TCC hint

    @Test func tccHintOnlyForProtectedFolders() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let denied = "ls: /Users/someone/Desktop: Operation not permitted\n"
        #expect(ShellSession.tccHint(output: denied, command: "ls ~/Desktop", cwd: "/Users/someone",
                                     home: home, exitCode: 1) != nil)
        #expect(ShellSession.tccHint(output: "touch: x: Operation not permitted", command: "touch x",
                                     cwd: "/Users/someone/Documents/p", home: home, exitCode: 1) != nil)
        #expect(ShellSession.tccHint(output: "touch: x: Operation not permitted", command: "touch x",
                                     cwd: "/Users/someone/code", home: home, exitCode: 1) == nil)
        #expect(ShellSession.tccHint(output: "no such file", command: "ls ~/Downloads", cwd: "/",
                                     home: home, exitCode: 1) == nil)
        #expect(ShellSession.tccHint(output: denied, command: "ls ~/Desktop", cwd: "/", home: home, exitCode: 0) == nil)
    }
}
#endif
