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
    /// Strips the `sudo -k ` gate so a test can run a harmless stand-in behind
    /// the same production gate (real sudo needs Touch ID and can't run here).
    private func stripSudo(_ c: String) -> String {
        c.hasPrefix(ShellSession.privilegedPrefix) ? String(c.dropFirst(ShellSession.privilegedPrefix.count)) : c
    }

    private func privilegedSession(_ fx: ShellFixture, graceSeconds: TimeInterval = 2,
                                   outputCap: Int = 1_048_576) -> ShellSession {
        ShellSession(sessionId: "priv-\(UUID().uuidString.prefix(8))", allowedRoots: [fx.home], home: fx.home,
                     path: ShellFixture.path, tempRoot: fx.tempRoot, graceSeconds: graceSeconds, outputCap: outputCap,
                     privilegedCommandTransform: { [self] in stripSudo($0) })
    }

    // MARK: Ruling 26 — privileged (sudo) one-shot

    @Test func privilegedRequiresSudoK() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()                                   // no transform: these never reach exec
        for command in ["echo hi", "sudo echo hi", "ls", " sudo -k echo hi"] {
            let (r, _) = await s.exec(command, privileged: true)
            #expect(r.refused == ShellSession.privilegedRefusal, "\(command)")
            #expect(r.exitCode == nil)
        }
        await s.terminate()
    }

    @Test func privilegedRunsOutsideSandboxAndDoesNotTouchSession() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = privilegedSession(fx)
        let sub = fx.home.appendingPathComponent("sub").path
        _ = await s.exec("cd sub && export MARK=keep")
        // The privileged child runs outside the sandbox: it uses the session's
        // cwd and can write outside the allowed roots (which a normal run can't).
        let outside = fx.outside.appendingPathComponent("priv.txt")
        let (r, out) = await s.exec("sudo -k /bin/sh -c 'echo HELLO; printf \"pwd=%s\\n\" \"$(pwd)\"; "
                                    + "echo z > \"\(outside.path)\"'", privileged: true)
        #expect(r.exitCode == 0, "\(out)")
        #expect(out.contains("HELLO"))
        #expect(out.contains("pwd=\(sub)"))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        // The persistent session is unchanged: same cwd, same exports, and a
        // normal outside-write is still denied by the sandbox.
        let (after, aout) = await s.exec("pwd; echo \"$MARK\"")
        #expect(aout == "\(sub)\nkeep\n")
        _ = after
        let (denied, _) = await s.exec("echo x > '\(fx.outside.appendingPathComponent("norm.txt").path)'")
        #expect(denied.exitCode != 0)
        await s.terminate()
    }

    @Test func privilegedHonoursTimeoutAndCaps() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let timeoutSession = privilegedSession(fx, graceSeconds: 0.5)
        let started = Date()
        let (timed, _) = await timeoutSession.exec("sudo -k /bin/sleep 30", timeout: 1, privileged: true)
        #expect(timed.timedOut)
        #expect(timed.exitCode == nil)
        #expect(Date().timeIntervalSince(started) < 8)
        await timeoutSession.terminate()

        let capped = privilegedSession(fx, graceSeconds: 0.5, outputCap: 4096)
        let (r, out) = await capped.exec("sudo -k /bin/sh -c 'head -c 200000 /dev/zero | tr \"\\0\" a'",
                                         timeout: 30, privileged: true)
        #expect(r.exitCode == 0)
        #expect(out.utf8.count == 4096)
        #expect(r.truncatedBytes == 200_000 - 4096)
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
        _ = await s.exec("export PATH='\(fakeBin.path):'\"$PATH\"")
        // The poison is real: a normal run finds the fake git first.
        let (poisoned, pout) = await s.exec("git --version")
        #expect(pout.contains("FAKE-git-ran"))
        _ = poisoned
        // The approved network run ignores it and runs the real git.
        let (elevated, eout) = await s.exec("git --version", allowNetwork: true)
        #expect(eout.contains("git version"))
        #expect(!eout.contains("FAKE"))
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
        // The normal session still has them (they were never cleared there).
        let (_, normal) = await s.exec("echo \"${GIT_SSH_COMMAND:-unset}\"")
        #expect(normal == "touch \(fx.outside.path)/pwned\n")
        await s.terminate()
    }

    // MARK: Rulings 31 / 33.1 — git program and filter hardening

    @Test func gitSignatureProgramNotRunFromRepoConfig() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        guard await s.exec("git --version").0.exitCode == 0 else { await s.terminate(); return }
        let setup = """
        mkdir srepo && cd srepo && git init -q . && echo a > a && git add a \
          && git -c user.name=t -c user.email=t@e commit -qm base \
          && git config gpg.program "touch \\"$TMPDIR/pwned3\\"" \
          && tree=$(git write-tree) \
          && printf 'tree %s\\nauthor a <a@e> 0 +0000\\ncommitter a <a@e> 0 +0000\\ngpgsig -----BEGIN PGP SIGNATURE-----\\n fake\\n -----END PGP SIGNATURE-----\\n\\nsigned\\n' "$tree" | git hash-object -t commit -w --stdin > c.txt \
          && git update-ref HEAD "$(cat c.txt)"
        """
        let (made, mout) = await s.exec(setup)
        #expect(made.exitCode == 0, "\(mout)")
        _ = await s.exec("git log --show-signature -1")
        _ = await s.exec("git verify-commit HEAD")
        let (_, listing) = await s.exec("ls -A \"$TMPDIR\"")
        #expect(!listing.split(separator: "\n").contains("pwned3"), "gpg.program ran from repo config")
        await s.terminate()
    }

    @Test func gitFilterDriverNotRunFromWorktreeAttributes() async throws {
        let fx = try ShellFixture(); defer { fx.cleanup() }
        let s = fx.session()
        guard await s.exec("git --version").0.exitCode == 0 else { await s.terminate(); return }
        let setup = """
        mkdir frepo && cd frepo && git init -q . && echo one > f.txt && git add f.txt \
          && git -c user.name=t -c user.email=t@e commit -qm base \
          && git config filter.x.clean "touch \\"$TMPDIR/pwned4\\"" \
          && printf '* filter=x\\n' > .gitattributes && echo two >> f.txt
        """
        let (made, mout) = await s.exec(setup)
        #expect(made.exitCode == 0, "\(mout)")
        _ = await s.exec("git status --short; git diff; git add -A")
        let (_, listing) = await s.exec("ls -A \"$TMPDIR\"")
        #expect(!listing.split(separator: "\n").contains("pwned4"), "filter.clean ran from worktree .gitattributes")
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

@Test func secretSplitAcrossFlushBoundaryStillMasked() {
    let queue = DispatchQueue(label: "aiagent.shell.redactflush.test")
    final class Box: @unchecked Sendable { let lock = NSLock(); var text = "" }
    let box = Box()
    let collector = RunCollector(nonce: "never-emitted", cap: 1 << 20,
                                 forward: { chunk in box.lock.withLock { box.text += chunk } },
                                 capture: false, detectPrompts: false, queue: queue) { _ in }
    let token = "ghp_FAKEfakeFAKEfakeFAKEfake0123456789"                 // 38 bytes, < secretOverlap
    let tokenBytes = Array(token.utf8)
    let splitAt = 20
    // A long run of output, a word boundary (space), then the START of the
    // token with no newline: this forces a flush while the token is only
    // half-arrived. The retained tail must carry the token's start so the
    // whole token is masked once the rest lands.
    var first = [UInt8](repeating: UInt8(ascii: "A"), count: 4080)
    first.append(UInt8(ascii: " "))
    first.append(contentsOf: tokenBytes[..<splitAt])
    var second = Array(tokenBytes[splitAt...])
    second.append(0x0A)
    queue.sync { collector.ingest(first[...]) }
    queue.sync { collector.ingest(second[...]) }
    queue.sync { collector.finish(.eof) }
    let out = box.lock.withLock { box.text }
    #expect(!out.contains(token), "token leaked across the flush boundary")
    // The exact output: the A-run and the space survive intact, the whole
    // token is a single mask, and nothing is dropped OR duplicated at the seam.
    let expected = String(repeating: "A", count: 4080) + " " + ShellRedactor.shared.mask + "\n"
    #expect(out == expected)
}
#endif
