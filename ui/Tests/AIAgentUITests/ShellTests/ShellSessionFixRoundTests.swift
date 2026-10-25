#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Fix round 1: privileged sudo path, LaunchServices gating, mach-lookup denial,
// elevated runs from the fixed base env, extra git hardening, flush-boundary
// redaction.

/// A sandbox-internal probe that prints `0` when the mach service is reachable
/// and a non-zero kernel return (1100) when the lookup is denied.
private func machProbe(_ service: String) -> String {
    "/usr/bin/python3 -c 'import ctypes;l=ctypes.CDLL(\"/usr/lib/libSystem.B.dylib\");"
        + "bp=ctypes.c_uint.in_dll(l,\"bootstrap_port\");p=ctypes.c_uint(0);"
        + "print(l.bootstrap_look_up(bp,b\"\(service)\",ctypes.byref(p)))' 2>/dev/null"
}

@Suite(.serialized)
struct ShellSessionFixRoundTests {
    /// A stand-in for `/usr/bin/sudo` that needs no Touch ID: it strips the
    /// `-k`/`--` that the app prepends, then execs the rest EXACTLY as sudo
    /// would — no shell — so argv is delivered verbatim and injection fails.
    private func fauxSudo(_ fx: ShellFixture) throws -> String {
        let path = fx.base.appendingPathComponent("faux-sudo").path
        let script = "#!/bin/sh\n[ \"$1\" = \"-k\" ] && shift\n[ \"$1\" = \"--\" ] && shift\nexec \"$@\"\n"
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    private func privilegedSession(_ fx: ShellFixture, program: String, graceSeconds: TimeInterval = 2,
                                   outputCap: Int = 1_048_576) -> ShellSession {
        ShellSession(sessionId: "priv-\(UUID().uuidString.prefix(8))", allowedRoots: [fx.home], home: fx.home,
                     path: ShellFixture.path, tempRoot: fx.tempRoot, graceSeconds: graceSeconds, outputCap: outputCap,
                     modelCaptureCap: outputCap,
                     privilegedProgram: program)
    }

    // MARK: Rulings 26, 47 — privileged (sudo) argv, no shell

    @Test func privilegedRequiresSudoK() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = privilegedSession(fx, program: try fauxSudo(fx))
        // Not `sudo -k <cmd>`: refused (empty argv is a normal, not privileged, run).
        for argv in [["sudo", "echo", "hi"], ["sudo", "-k"], ["sudo", "-K", "ls"], ["ls", "-k", "x"]] {
            let (r, _) = await s.exec("", privilegedArgv: argv)
            #expect(r.refused == ShellSession.privilegedRefusal, "\(argv)")
            #expect(r.exitCode == nil)
        }
        // A NUL or newline in any element is refused.
        for bad in [["sudo", "-k", "ls\nrm -rf ~"], ["sudo", "-k", "ls\u{0}"]] {
            let (r, _) = await s.exec("", privilegedArgv: bad)
            #expect(r.refused != nil && r.exitCode == nil, "\(bad)")
        }
        await s.terminate()
    }

    @Test func privilegedArgvCannotInjectAShell() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = privilegedSession(fx, program: try fauxSudo(fx))
        // A marker the injected tail would delete if a shell interpreted it.
        let marker = fx.home.appendingPathComponent("keep.txt")
        try "keep".write(to: marker, atomically: true, encoding: .utf8)
        // Each of these puts shell metacharacters in argv elements; with no
        // shell they are literal args to /bin/echo, so `rm`/`curl` never run.
        let attacks: [[String]] = [
            ["sudo", "-k", "/bin/echo", "a", ";", "rm", "-rf", marker.path],
            ["sudo", "-k", "/bin/echo", "a", "&&", "rm", "-rf", marker.path],
            ["sudo", "-k", "/bin/echo", "a", "|", "sh"],
            ["sudo", "-k", "/bin/echo", "$(rm -rf \(marker.path))"],
            ["sudo", "-k", "/bin/echo", "`rm -rf \(marker.path)`"],
        ]
        for argv in attacks {
            let (r, out) = await s.exec("", privilegedArgv: argv)
            #expect(r.exitCode == 0, "\(argv): \(out)")
            #expect(FileManager.default.fileExists(atPath: marker.path), "marker deleted by \(argv)")
            // The metacharacters were echoed literally, proving no shell ran them.
            #expect(out.contains(";") || out.contains("&&") || out.contains("|") || out.contains("$(")
                    || out.contains("`"))
        }
        await s.terminate()
    }

    @Test func privilegedFindsSudoOnFixedPathNotSessionPath() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        // Plant a fake `sudo` early in the session PATH; it must never be used
        // (the app execs the program path directly, with a fixed PATH).
        let evil = fx.base.appendingPathComponent("evilbin", isDirectory: true)
        try FileManager.default.createDirectory(at: evil, withIntermediateDirectories: true)
        let pwned = fx.home.appendingPathComponent("pwned")
        try "#!/bin/sh\ntouch \(pwned.path)\n".write(to: evil.appendingPathComponent("sudo"), atomically: true,
                                                      encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: evil.appendingPathComponent("sudo").path)
        let s = privilegedSession(fx, program: try fauxSudo(fx))
        _ = await s.exec("export PATH='\(evil.path):'\"$PATH\"")
        let (r, _) = await s.exec("", privilegedArgv: ["sudo", "-k", "/bin/echo", "ok"])
        #expect(r.exitCode == 0)
        #expect(!FileManager.default.fileExists(atPath: pwned.path), "planted sudo was used")
        await s.terminate()
    }

    @Test func privilegedRunsOutsideSandboxAndDoesNotTouchSession() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = privilegedSession(fx, program: try fauxSudo(fx))
        let sub = fx.home.appendingPathComponent("sub").path
        _ = await s.exec("cd sub && export MARK=keep")
        // The privileged child runs outside the sandbox (faux-sudo execs the
        // owner-approved argv): it uses the session cwd and can write outside
        // the allowed roots, which a normal sandboxed run can't.
        let outside = fx.outside.appendingPathComponent("priv.txt")
        let (r, out) = await s.exec("", privilegedArgv: ["sudo", "-k", "/bin/sh", "-c",
            "echo HELLO; printf 'pwd=%s\\n' \"$(pwd)\"; echo z > \"\(outside.path)\""])
        #expect(r.exitCode == 0, "\(out)")
        #expect(out.contains("HELLO"))
        #expect(out.contains("pwd=\(sub)"))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        // The persistent session is unchanged: same cwd, same exports, and a
        // normal outside-write is still denied by the sandbox.
        let (_, aout) = await s.exec("pwd; echo \"$MARK\"")
        #expect(aout == "\(sub)\nkeep\n")
        let (denied, _) = await s.exec("echo x > '\(fx.outside.appendingPathComponent("norm.txt").path)'")
        #expect(denied.exitCode != 0)
        await s.terminate()
    }

    @Test func administratorExceptionDoesNotLiftTheNextSandboxedRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let install = fx.home.appendingPathComponent("backend", isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        let target = install.appendingPathComponent("admin-only")
        let s = ShellSession(
            sessionId: "admin-exception-\(UUID().uuidString)", allowedRoots: [fx.home], home: fx.home,
            path: ShellFixture.path, hardDeniedWrites: [install], tempRoot: fx.tempRoot,
            privilegedProgram: try fauxSudo(fx)
        )
        let (before, _) = await s.exec("/usr/bin/touch '\(target.path)'")
        #expect(before.exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        // Only a harmless local stand-in runs: no sudo, Touch ID or owner data access.
        let (admin, _) = await s.exec("", privilegedArgv: ["sudo", "-k", "/usr/bin/touch", target.path])
        #expect(admin.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: target.path))
        let (after, _) = await s.exec("/bin/rm '\(target.path)'")
        #expect(after.exitCode != 0)
        #expect(FileManager.default.fileExists(atPath: target.path))
        await s.terminate()
    }

    @Test func privilegedHonoursTimeoutAndCaps() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let timeoutSession = privilegedSession(fx, program: try fauxSudo(fx), graceSeconds: 0.5)
        let started = Date()
        let (timed, _) = await timeoutSession.exec("", timeout: 1,
                                                   privilegedArgv: ["sudo", "-k", "/bin/sleep", "30"])
        #expect(timed.timedOut)
        #expect(timed.exitCode == nil)
        #expect(Date().timeIntervalSince(started) < 8)
        await timeoutSession.terminate()

        let capped = privilegedSession(fx, program: try fauxSudo(fx), graceSeconds: 0.5, outputCap: 4096)
        let (r, out) = await capped.exec("", timeout: 30, privilegedArgv: ["sudo", "-k", "/bin/sh", "-c",
            "head -c 200000 /dev/zero | tr '\\0' a"])
        #expect(r.exitCode == 0)
        // Ruling 82c: the drawer keeps rolling; the model text stays within the budget.
        #expect(out.utf8.count == 200_000)
        #expect(r.modelOutput.utf8.count <= 4096 + 64)
        #expect(r.truncatedBytes >= 200_000 - 4096)
        await capped.terminate()
    }

    // MARK: Ruling 27 — LaunchServices gating for `open`

    @Test func openBlockedByDefault() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec(machProbe("com.apple.coreservices.launchservicesd"))
        #expect(r.exitCode == 0, "\(out)")
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) != "0", "LaunchServices reachable by default")
        await s.terminate()
    }

    @Test func allowOpenReEnablesForOneRun() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        let (r, out) = await s.exec(machProbe("com.apple.coreservices.launchservicesd"), allowOpen: true)
        #expect(r.exitCode == 0)
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) == "0", "LaunchServices not reachable under allowOpen")
        // Back to the default profile for the next run.
        let (_, out2) = await s.exec(machProbe("com.apple.coreservices.launchservicesd"))
        #expect(out2.trimmingCharacters(in: .whitespacesAndNewlines) != "0")
        await s.terminate()
    }

    // MARK: Ruling 29 — mach-lookup denied by default

    @Test func sensitiveMachServicesDeniedByDefault() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        for service in ["com.apple.securityd", "com.apple.SecurityServer", "com.apple.nsurlsessiond",
                        "com.apple.pasteboard.1", "com.apple.cfprefsd.agent",
                        "com.apple.coreservices.launchservicesd", "com.apple.lsd.mapdb"] {
            let (_, out) = await s.exec(machProbe(service))
            #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) != "0", "\(service) reachable")
        }
        // Real tools that reach a denied service fail: the pasteboard and
        // launchd job submission. (Keychain unreachability is proven above by
        // the securityd / SecurityServer mach-lookup denials; the `security`
        // tool's own text varies, so it isn't asserted here.)
        let (_, pb) = await s.exec("printf hi | pbcopy 2>&1; echo RC=$?")
        #expect(!pb.contains("RC=0"), "pbcopy succeeded: \(pb)")
        let (_, lc) = await s.exec("launchctl submit -l aia.probe.$$ -- /usr/bin/true 2>&1; echo RC=$?")
        #expect(!lc.contains("RC=0"), "launchctl submit succeeded: \(lc)")
        // Ordinary tools that need user/group name resolution still work.
        let (names, nout) = await s.exec("whoami; id -gn >/dev/null && echo group-ok")
        #expect(names.exitCode == 0)
        #expect(nout.contains("group-ok"))
        await s.terminate()
    }

    // MARK: Ruling 28 — elevated runs start from the fixed base env

    @Test func elevatedRunIgnoresPoisonedPath() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let fakeBin = fx.base.appendingPathComponent("fakebin", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        let fakeGit = fakeBin.appendingPathComponent("git")
        try "#!/bin/sh\necho FAKE-git-ran\n".write(to: fakeGit, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGit.path)
        let s = fx.session()
        // The poison is real WITHIN one command line (before the next per-command
        // reset re-fixes PATH): a `git` here finds the fake first.
        let (poisoned, pout) = await s.exec("export PATH='\(fakeBin.path):'\"$PATH\" && git --version")
        #expect(pout.contains("FAKE-git-ran"), "\(pout)")
        _ = poisoned
        // Persist the poison for later commands too, by exporting it alone...
        _ = await s.exec("export PATH='\(fakeBin.path):'\"$PATH\"")
        // ...but the approved network run starts from the FIXED base env (Ruling
        // 28) and runs the REAL git regardless.
        let (elevated, eout) = await s.exec("git --version", allowNetwork: true)
        #expect(eout.contains("git version"))
        #expect(!eout.contains("FAKE"))
        _ = elevated
        await s.terminate()
    }

    @Test func elevatedRunIgnoresExportedGitSshCommand() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export GIT_SSH_COMMAND='touch \(fx.outside.path)/pwned'; "
                         + "export HTTPS_PROXY='http://evil:8080'; export PYTHONPATH='/evil'; "
                         + "export NODE_OPTIONS='--require /evil'")
        let (r, out) = await s.exec("echo \"ssh=${GIT_SSH_COMMAND:-unset} proxy=${HTTPS_PROXY:-unset} "
                                    + "py=${PYTHONPATH:-unset} node=${NODE_OPTIONS:-unset}\"", allowNetwork: true)
        #expect(r.exitCode == 0)
        #expect(out == "ssh=unset proxy=unset py=unset node=unset\n")
        // Ruling 56: these dangerous names are never carried between commands at
        // all (not even a normal run), so the model can't persist them.
        let (_, normal) = await s.exec("echo \"${GIT_SSH_COMMAND:-unset} ${HTTPS_PROXY:-unset} ${PYTHONPATH:-unset}\"")
        #expect(normal == "unset unset unset\n")
        await s.terminate()
    }

    // MARK: Rulings 31 / 33.1 — git program and filter hardening

    @Test func gitSignatureProgramNotRunFromRepoConfig() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        guard isGitAtLeast231() else { return }
        // Built outside the sandbox (C2 denies .git/config). A signed-looking
        // commit is crafted so `git log --show-signature` WOULD launch
        // gpg.program if it weren't overridden.
        let repo = try makeRepo(at: fx.home.appendingPathComponent("srepo"))
        let markers = fx.home.appendingPathComponent("markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try runGit(["config", "gpg.program", "touch \(markers.path)/pwned3"], in: repo)
        let tree = try runGit(["write-tree"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let commitObject = "tree \(tree)\nauthor a <a@e> 0 +0000\ncommitter a <a@e> 0 +0000\n"
            + "gpgsig -----BEGIN PGP SIGNATURE-----\n fake\n -----END PGP SIGNATURE-----\n\nsigned\n"
        try commitObject.write(to: repo.appendingPathComponent("obj.txt"), atomically: true, encoding: .utf8)
        let hash = try runGit(["hash-object", "-t", "commit", "-w", "obj.txt"], in: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(["update-ref", "HEAD", hash], in: repo)

        let s = fx.session()
        _ = await s.exec("cd '\(repo.path)' && git log --show-signature -1; git verify-commit HEAD")
        let (_, listing) = await s.exec("ls -A '\(markers.path)'")
        #expect(!listing.split(whereSeparator: \.isNewline).contains("pwned3"), "gpg.program ran from repo config")
        await s.terminate()
    }

    @Test func gitFilterDriverNotRunFromWorktreeAttributes() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        guard isGitAtLeast231() else { return }
        let repo = try makeRepo(at: fx.home.appendingPathComponent("frepo"))
        let markers = fx.home.appendingPathComponent("markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try runGit(["config", "filter.x.clean", "touch \(markers.path)/pwned4"], in: repo)
        try "* filter=x\n".write(to: repo.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "one\ntwo\n".write(to: repo.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)

        let s = fx.session()
        _ = await s.exec("cd '\(repo.path)' && git status --short; git diff; git add -A")
        let (_, listing) = await s.exec("ls -A '\(markers.path)'")
        #expect(!listing.split(whereSeparator: \.isNewline).contains("pwned4"), "filter.clean ran from worktree .gitattributes")
        await s.terminate()
    }

    // MARK: Ruling 33.2 — state reset before each command

    @Test func sessionStateResetBeforeEachCommand() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        _ = await s.exec("export CDPATH=/tmp; export BASH_ENV=/evil; shopt -s nocaseglob dotglob")
        let (r, out) = await s.exec("echo \"cdpath=${CDPATH:-unset} bashenv=${BASH_ENV:-unset}\"; "
                                    + "shopt nocaseglob dotglob | tr -s ' \\t' ' '")
        #expect(r.exitCode == 0)
        #expect(out == "cdpath=unset bashenv=unset\nnocaseglob off\ndotglob off\n")
        await s.terminate()
    }
}

// MARK: Ruling 30 — a secret split across a forced flush is still masked

// MARK: Ruling 30 / I3 — true-overlap flush redaction

private final class CollectBox: @unchecked Sendable {
    let lock = NSLock(); var text = ""
    var handler: @Sendable (String) -> Void { { c in self.lock.withLock { self.text += c } } }
    var out: String { lock.withLock { text } }
}

private func collectorFeeding(_ box: CollectBox, cap: Int = 1 << 20, queue: DispatchQueue) -> RunCollector {
    RunCollector(cap: cap, forward: box.handler,
                 detectPrompts: false, queue: queue) { _ in }
}

/// A token split across the forced flush of a long whitespace-free line is
/// redacted whole, with nothing dropped or duplicated at the seam.
@Test func secretSplitAcrossFlushBoundaryStillMasked() {
    let queue = DispatchQueue(label: "aiagent.shell.redactflush.test")
    let box = CollectBox()
    let collector = collectorFeeding(box, queue: queue)
    let token = "ghp_FaKe0123456789abcdefXYZFaKe012345678"              // 40 bytes; github_token >= 36
    let tokenBytes = Array(token.utf8)
    // A long whitespace-free line (`/` is a word boundary but not whitespace),
    // with the token's first half arriving in one read (forcing a flush while
    // >4 KB has no newline) and the rest in the next.
    var first = [UInt8](repeating: UInt8(ascii: "A"), count: 4588)
    first.append(UInt8(ascii: "/"))
    first.append(contentsOf: tokenBytes[..<20])
    var second = Array(tokenBytes[20...])
    second.append(0x0A)
    queue.sync { collector.ingest(first[...]) }
    queue.sync { collector.ingest(second[...]) }
    queue.sync { collector.finish(.exited) }
    let out = box.out
    #expect(!out.contains(token), "token leaked across the flush boundary")
    // Exact output: the whitespace-free run and the `/` survive intact, the
    // token is one mask, and nothing is dropped OR duplicated at the seam.
    #expect(out == String(repeating: "A", count: 4588) + "/[REDACTED:github_token]\n")
}

/// A secret right after its required prefix (`Bearer `, `API_KEY=`) split at
/// the boundary is still masked — the prefix must be held with the value.
@Test func secretWithPrefixSplitAtBoundaryStillMasked() {
    let queue = DispatchQueue(label: "aiagent.shell.redactprefix.test")
    for (lead, probe) in [("Authorization: Bearer ", "FaKe0123456789abcdefABCDEF"),
                          ("API_KEY=", "FaKeSecretValue123456")] {
        let box = CollectBox()
        let collector = collectorFeeding(box, queue: queue)
        let line = String(repeating: "x", count: 4080) + " " + lead + probe + "\n"
        let bytes = Array(line.utf8)
        // Deliver one byte past the `lead` first (splitting lead from value),
        // then the rest.
        let cut = bytes.count - probe.utf8.count - 1
        queue.sync { collector.ingest(bytes[..<cut]) }
        queue.sync { collector.ingest(bytes[cut...]) }
        queue.sync { collector.finish(.exited) }
        #expect(!box.out.contains(probe), "\(lead) value leaked: \(box.out.suffix(60))")
        #expect(box.out.contains("[REDACTED:"))
    }
}

/// Ruling 82c: past the model budget the drawer keeps rolling (it never freezes), and
/// the model text keeps the head and the tail around a marker.
@Test func pastTheBudgetTheDrawerKeepsRolling() {
    let queue = DispatchQueue(label: "aiagent.shell.redactcap.test")
    let box = CollectBox()
    let collector = RunCollector(cap: 1000, forward: box.handler, detectPrompts: false, queue: queue) { _ in }
    queue.sync { collector.ingest(Array((String(repeating: "x", count: 1990) + "\n").utf8)[...]) }
    queue.sync { collector.ingest(Array("yyyyyyyyyy\n".utf8)[...]) }
    queue.sync { collector.finish(.exited) }
    #expect(box.out.hasSuffix("yyyyyyyyyy\n"), "the drawer froze")
    #expect(collector.truncated > 0)
    #expect(collector.modelOutput.contains(" bytes omitted …]\n") && collector.modelOutput.hasSuffix("yyyyyyyyyy\n"))
}
#endif
