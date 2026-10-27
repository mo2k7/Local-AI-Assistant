import CryptoKit
import Foundation
import Testing
@testable import HelperCore

private func tempKeyFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)/owner-key.spki")
}

private func signed(_ token: FullToken, with key: P256.Signing.PrivateKey) throws -> (Data, Data) {
    let bytes = try token.encoded()
    return (bytes, try key.signature(for: bytes).derRepresentation)
}

@Test
func requirementPinsIdentifierAndTeam() {
    #expect(HelperIdentity.requirement(identifier: "com.aiagent.AIAgentApp", teamID: "ABCDE12345")
            == "identifier \"com.aiagent.AIAgentApp\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"")
    #expect(HelperIdentity.requirement(identifier: "com.aiagent.AIAgentApp", teamID: nil) == nil)  // ad hoc
    #expect(HelperIdentity.requirement(identifier: "com.aiagent.AIAgentApp", teamID: "abcde12345") == nil)
    #expect(HelperIdentity.requirement(identifier: "com.aiagent.AIAgentApp", teamID: "ABC\" or 1") == nil)
    #expect(HelperIdentity.requirement(identifier: "x\" or anchor", teamID: "ABCDE12345") == nil)
}

@Test
func fullTokensVerifyOnlyFromThePinnedKeyForThisEpochAndProcess() throws {
    let owner = P256.Signing.PrivateKey(), other = P256.Signing.PrivateKey()
    let spki = owner.publicKey.derRepresentation
    let now: Int64 = 1_800_000_000_000
    let token = FullToken(issuedAtMs: now, epoch: 7, appPID: 42, nonce: String(repeating: "a", count: 32))
    let (bytes, signature) = try signed(token, with: owner)
    func verify(_ b: Data? = nil, _ s: Data? = nil, key: Data?? = .some(nil), epoch: Int64 = 7, pid: Int32 = 42,
                at time: Int64 = now) -> Result<FullToken, FullToken.Refusal> {
        let pinned: Data? = key ?? nil
        return FullToken.verify(token: b ?? bytes, signature: s ?? signature,
                                ownerKeySPKI: key == .some(nil) ? spki : pinned,
                                epoch: epoch, peerPID: pid, nowMs: time)
    }
    #expect(try verify().get() == token)
    #expect(FullToken.verify(token: bytes, signature: signature, ownerKeySPKI: nil, epoch: 7, peerPID: 42,
                             nowMs: now) == .failure(.notEnrolled))
    #expect(verify(key: .some(Data([1, 2, 3]))) == .failure(.badKey))
    #expect(verify(key: .some(other.publicKey.derRepresentation)) == .failure(.badSignature))
    var tampered = bytes
    tampered[tampered.count - 3] ^= 1
    #expect(verify(tampered) == .failure(.badSignature))
    #expect(verify(epoch: 8) == .failure(.wrongEpoch))
    #expect(verify(pid: 43) == .failure(.wrongProcess))
    #expect(verify(at: now + 10 * 60 * 1000) == .failure(.stale))
    // Signed, but not the canonical encoding: refused (no second way to say the same thing).
    let loose = Data(#"{"appPID":42,"epoch":7,"issuedAtMs":1800000000000,"mode":"full","nonce":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","v":1} "#.utf8)
    #expect(verify(loose, try owner.signature(for: loose).derRepresentation) == .failure(.malformed))
}

@Test
func stateEnrollsOnceAndRevocationVoidsEveryToken() throws {
    nonisolated(unsafe) var now: Int64 = 1_800_000_000_000
    let state = HelperState(keyFile: tempKeyFile(), clock: { now })
    let owner = P256.Signing.PrivateKey()
    #expect(state.status(peerPID: 42).enrolled == false)
    #expect(state.enroll(ownerKeySPKI: owner.publicKey.derRepresentation) == nil)
    #expect(state.enroll(ownerKeySPKI: owner.publicKey.derRepresentation) == nil)  // same key: fine
    #expect(state.enroll(ownerKeySPKI: P256.Signing.PrivateKey().publicKey.derRepresentation) != nil)
    #expect(state.mayRun(peerPID: 42) != nil)
    let token = FullToken(issuedAtMs: now, epoch: state.currentEpoch, appPID: 42, nonce: UUID().uuidString)
    let (bytes, signature) = try signed(token, with: owner)
    #expect(state.beginFull(token: bytes, signature: signature, peerPID: 99) != nil)  // another process
    #expect(state.beginFull(token: bytes, signature: signature, peerPID: 42) == nil)
    #expect(state.mayRun(peerPID: 42) == nil && state.mayRun(peerPID: 99) != nil)
    #expect(state.status(peerPID: 42).full)
    state.peerEnded(pid: 99)  // not the holder: nothing changes
    #expect(state.mayRun(peerPID: 42) == nil)
    state.revoke()
    #expect(state.mayRun(peerPID: 42) != nil)
    now += 1000
    #expect(state.beginFull(token: bytes, signature: signature, peerPID: 42) != nil)  // the old epoch
    let fresh = FullToken(issuedAtMs: now, epoch: state.currentEpoch, appPID: 42, nonce: UUID().uuidString)
    let (b2, s2) = try signed(fresh, with: owner)
    #expect(state.beginFull(token: b2, signature: s2, peerPID: 42) == nil)
    state.peerEnded(pid: 42)  // the app quit
    #expect(state.mayRun(peerPID: 42) != nil)
}

@Test
func requestsAreValidatedAndTheEnvironmentIsFixed() {
    var request = HostRunRequest(runId: "run-1", argv: ["ls", "-la"], cwd: "/tmp", asRoot: false)
    #expect(request.problem() == nil)
    request.env = ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]
    #expect(request.problem() != nil)
    request.env = ["PATH": "/tmp/evil"]
    #expect(request.problem() != nil)
    request.env = ["LANG": "C"]
    #expect(request.problem() == nil)
    for bad in [HostRunRequest(runId: "", argv: ["x"], cwd: "/", asRoot: false),
                HostRunRequest(runId: "r; rm", argv: ["x"], cwd: "/", asRoot: false),
                HostRunRequest(runId: "r", argv: [], cwd: "/", asRoot: false),
                HostRunRequest(runId: "r", argv: ["a\0b"], cwd: "/", asRoot: false),
                HostRunRequest(runId: "r", argv: ["x"], cwd: "relative", asRoot: false),
                HostRunRequest(runId: "r", argv: ["x"], cwd: "/", asRoot: false, timeoutS: 0),
                HostRunRequest(runId: "r", argv: ["x"], cwd: "/", asRoot: false, timeoutS: .infinity)] {
        #expect(bad.problem() != nil)
    }
    let env = HostEnvironment.compose(["LANG": "C", "DYLD_X": "y", "BASH_ENV": "/tmp/x"], user: "o",
                                      home: "/Users/o", root: false)
    #expect(env["LANG"] == "C" && env["DYLD_X"] == nil && env["BASH_ENV"] == nil && env["HOME"] == "/Users/o")
    #expect(HostEnvironment.compose([:], user: "o", home: "/Users/o", root: true)["HOME"] == "/var/root")
    #expect(HostEnvironment.resolve("ls", path: "/usr/bin:/bin") == "/bin/ls")
    #expect(HostEnvironment.resolve("no-such-program-x", path: "/usr/bin:/bin") == nil)
    #expect(HostEnvironment.resolve("relative/ls", path: "/bin") == nil)
}

@Test
func runnerCapturesOutputExitAndInput() {
    let runner = ProcessRunner()
    let echo = runner.run(.init(executable: "/bin/sh", argv: ["sh", "-c", "echo out; echo err >&2; exit 3"],
                                environment: ["PATH": "/usr/bin:/bin"], cwd: "/tmp", timeout: 10), runId: "a")
    #expect(echo.exitCode == 3 && echo.stdout == Data("out\n".utf8) && echo.stderr == Data("err\n".utf8))
    let cat = runner.run(.init(executable: "/bin/cat", argv: ["cat"], environment: [:], cwd: nil,
                               stdin: Data("piped".utf8), timeout: 10), runId: "b")
    #expect(cat.stdout == Data("piped".utf8))
    let big = runner.run(.init(executable: "/usr/bin/yes", argv: ["yes"], environment: [:], cwd: nil,
                               timeout: 0.5), runId: "c", cap: 1000)
    #expect(big.timedOut && big.stdout.count == 1000)
    let pwd = runner.run(.init(executable: "/bin/pwd", argv: ["pwd"], environment: [:], cwd: "/usr", timeout: 10),
                         runId: "d")
    #expect(pwd.stdout == Data("/usr\n".utf8))
}

private final class Box: @unchecked Sendable {
    var reply = HostRunReply()
}

@Test
func timeoutAndStopEndTheWholeGroup() throws {
    let runner = ProcessRunner(grace: 0.3)
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent("helper-orphan-\(UUID().uuidString)")
    // A child that would outlive its parent: the group kill must take it too.
    let started = Date()
    let slow = runner.run(.init(executable: "/bin/sh",
                                argv: ["sh", "-c", "(sleep 2; touch \(marker.path)) & sleep 30"],
                                environment: ["PATH": "/usr/bin:/bin"], cwd: nil, timeout: 0.4), runId: "slow")
    #expect(slow.timedOut && Date().timeIntervalSince(started) < 3)
    Thread.sleep(forTimeInterval: 2.5)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    let done = DispatchSemaphore(value: 0)
    let box = Box()
    Thread {
        box.reply = runner.run(.init(executable: "/bin/sleep", argv: ["sleep", "30"], environment: [:], cwd: nil,
                                     timeout: 60), runId: "stop-me")
        done.signal()
    }.start()
    Thread.sleep(forTimeInterval: 0.3)
    runner.stop(runId: "stop-me")
    #expect(done.wait(timeout: .now() + 5) == .success)
    #expect(box.reply.stopped && box.reply.signal == SIGTERM)
    runner.stop(runId: "never-started")
    #expect(runner.run(.init(executable: "/bin/echo", argv: ["echo"], environment: [:], cwd: nil, timeout: 5),
                       runId: "never-started").stopped)  // a stop before the start wins
}

@Test
func hostRunsNeedFullAccessForThisProcess() throws {
    let owner = P256.Signing.PrivateKey()
    let state = HelperState(keyFile: tempKeyFile())
    _ = state.enroll(ownerKeySPKI: owner.publicKey.derRepresentation)
    let service = HelperService(state: state, runner: ProcessRunner(), peerPID: 42, peerUID: getuid())
    let request = try JSONEncoder().encode(HostRunRequest(runId: "r1", argv: ["echo", "hi"], cwd: "/tmp",
                                                          asRoot: true))
    #expect(service.handle(request).error?.contains("Full Access") == true)
    let token = FullToken(issuedAtMs: Int64(Date().timeIntervalSince1970 * 1000), epoch: state.currentEpoch,
                          appPID: 42, nonce: UUID().uuidString)
    let (bytes, signature) = try signed(token, with: owner)
    #expect(state.beginFull(token: bytes, signature: signature, peerPID: 42) == nil)
    let ran = service.handle(request)
    #expect(ran.exitCode == 0 && ran.stdout == Data("hi\n".utf8))
    #expect(service.handle(Data("not json".utf8)).error == "malformed request")
    let missing = try JSONEncoder().encode(HostRunRequest(runId: "r2", argv: ["no-such-program-x"], cwd: "/tmp",
                                                          asRoot: true))
    #expect(service.handle(missing).exitCode == 127)
}

@Test
func droppingToAnAccountForksWithoutAnyReExecAndFailsClosed() {
    // Not root here: setgroups is refused in the child, which must report it and never exec.
    let runner = ProcessRunner()
    let me = ProcessRunner.Account(uid: getuid(), gid: getgid(), groups: [getgid()])
    let reply = runner.run(.init(executable: "/usr/bin/touch", argv: ["touch", "/tmp/helper-should-not-exist"],
                                 environment: [:], cwd: "/tmp", timeout: 5, account: me), runId: "drop")
    if getuid() != 0 {
        #expect(reply.error?.contains("couldn't start") == true)
        #expect(!FileManager.default.fileExists(atPath: "/tmp/helper-should-not-exist"))
    }
    let root = ProcessRunner.Account(uid: 0, gid: 0, groups: [0])
    let refused = runner.run(.init(executable: "/usr/bin/true", argv: ["true"], environment: [:], cwd: "/",
                                   timeout: 5, account: root), runId: "root")
    #expect(refused.error != nil)  // the drop path never "drops" to root
}

@Test
func restorePointNamesComeFromTmutil() {
    #expect(RestorePoints.name(fromOutput: "NOTE: ...\nCreated local snapshot with date: 2026-10-27-010203\n")
            == "com.apple.TimeMachine.2026-10-27-010203.local")
    #expect(RestorePoints.name(fromOutput: "Failed to create APFS snapshot") == nil)
    #expect(RestorePoints.name(fromOutput: "Created local snapshot with date: $(x)") == nil)
}
