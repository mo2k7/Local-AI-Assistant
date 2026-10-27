#if os(macOS)
import AgentVM
import CryptoKit
import Foundation
import HelperCore
import Testing
@testable import AIAgentApp

private final class FakeRegistration: HelperRegistering, @unchecked Sendable {
    var current: FullAccessHelper.Registration
    init(_ status: FullAccessHelper.Registration) { current = status }
    var status: FullAccessHelper.Registration { current }
    func register() throws { current = .needsApproval }
    func unregister() async throws { current = .off }
}

/// The helper's state machine (HelperState), reached directly instead of over XPC.
private final class FakeLink: HelperLink, @unchecked Sendable {
    let state: HelperState
    var requests: [HostRunRequest] = []
    var stops: [String] = []
    var reply = HostRunReply(exitCode: 0, stdout: Data("done\n".utf8))

    init() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fah-\(UUID().uuidString)/key")
        state = HelperState(keyFile: file)
    }

    func status() async -> HelperState.Status? { state.status(peerPID: getpid()) }
    func enroll(_ spki: Data) async -> String? { state.enroll(ownerKeySPKI: spki) }
    func beginFull(token: Data, signature: Data) async -> String? {
        state.beginFull(token: token, signature: signature, peerPID: getpid())
    }
    func revoke() async { state.revoke() }
    var hold: CheckedContinuation<Void, Never>?
    var holding = false

    func run(_ request: HostRunRequest) async -> HostRunReply? {
        if let refusal = state.mayRun(peerPID: getpid()) { return .refused(refusal) }
        requests.append(request)
        if holding { await withCheckedContinuation { hold = $0 } }
        return reply
    }
    func stop(runId: String) async {
        stops.append(runId)
        hold?.resume()
        hold = nil
    }
}

/// A software key in place of the Secure Enclave; counts the Touch ID prompts.
private final class FakeSigner: OwnerTokenSigning, @unchecked Sendable {
    let key = P256.Signing.PrivateKey()
    var prompts = 0
    var cancel = false
    func publicKeySPKI() throws -> Data { key.publicKey.derRepresentation }
    func sign(_ data: Data, reason: String) async throws -> Data {
        prompts += 1
        if cancel { throw OwnerTokenError.cancelled }
        return try key.signature(for: data).derRepresentation
    }
}

@MainActor
private func helper(_ status: FullAccessHelper.Registration, link: FakeLink? = FakeLink(),
                    signer: FakeSigner = FakeSigner()) -> FullAccessHelper {
    FullAccessHelper(registration: FakeRegistration(status), connect: { link }, signer: signer)
}

@Test @MainActor
func theHelperMustBeOnAndApproved() async {
    for (status, words) in [(FullAccessHelper.Registration.off, "turn it on in Settings"),
                            (.needsApproval, "Login Items"), (.unavailable("x"), "turn it on")] {
        let reply = await helper(status).run(runId: "r1", argv: ["ls"], asRoot: false, cwd: nil, stdin: Data())
        #expect(reply.code == 127 && String(decoding: reply.stderr, as: UTF8.self).contains(words))
    }
    let noTeam = await helper(.on, link: nil).run(runId: "r1", argv: ["ls"], asRoot: false, cwd: nil, stdin: Data())
    #expect(noTeam.code == 127)
}

@Test @MainActor
func oneTouchIDStartsFullThenCommandsRunUntilRevoked() async {
    let link = FakeLink(), signer = FakeSigner()
    let full = helper(.on, link: link, signer: signer)
    let first = await full.run(runId: "vm-1", argv: ["brew", "list"], asRoot: false, cwd: "/tmp", stdin: Data())
    #expect(first.code == 0 && first.stdout == Data("done\n".utf8))
    #expect(signer.prompts == 1 && link.state.status(peerPID: getpid()).enrolled)
    _ = await full.run(runId: "vm-1", argv: ["ls"], asRoot: true, cwd: nil, stdin: Data())
    #expect(signer.prompts == 1)  // still Full: no second prompt
    #expect(link.requests.map(\.asRoot) == [false, true] && link.requests[0].cwd == "/tmp")
    #expect(link.requests[0].runId != link.requests[1].runId && link.requests[0].runId.hasPrefix("vm-1-"))
    await full.revoke()
    _ = await full.run(runId: "vm-2", argv: ["ls"], asRoot: false, cwd: nil, stdin: Data())
    #expect(signer.prompts == 2)  // Full was turned off: Touch ID again
}

@Test @MainActor
func noTouchIDNoCommand() async {
    let link = FakeLink(), signer = FakeSigner()
    signer.cancel = true
    let reply = await helper(.on, link: link, signer: signer).run(runId: "r", argv: ["ls"], asRoot: false, cwd: nil,
                                                                stdin: Data())
    #expect(reply.code == 126 && String(decoding: reply.stderr, as: UTF8.self).contains("Touch ID"))
    #expect(link.requests.isEmpty)
}

@Test @MainActor
func repliesMapToExitCodesAndHelperErrors() async {
    let link = FakeLink()
    let full = helper(.on, link: link)
    link.reply = HostRunReply(signal: 15, stderr: Data("killed\n".utf8))
    #expect(await full.run(runId: "r", argv: ["sleep", "9"], asRoot: false, cwd: nil, stdin: Data()).code == 143)
    link.reply = HostRunReply(exitCode: 3)
    #expect(await full.run(runId: "r", argv: ["false"], asRoot: false, cwd: nil, stdin: Data()).code == 3)
    link.reply = .refused("too many Mac commands at once")
    let busy = await full.run(runId: "r", argv: ["x"], asRoot: false, cwd: nil, stdin: Data())
    #expect(busy.code == 126 && String(decoding: busy.stderr, as: UTF8.self).contains("too many"))
}

@Test @MainActor
func leavingFullVoidsTheToken() {
    func event(_ domain: String, _ mode: String) -> IPCSystemEvent {
        IPCSystemEvent(domain: domain, action: "changed", payload: ["workspace_id": "site", "mode": mode], seq: nil)
    }
    #expect(FullAccessHelper.voidsFull(event("access", "edit")))
    #expect(FullAccessHelper.voidsFull(event("access", "read_only")))
    #expect(!FullAccessHelper.voidsFull(event("access", "full")))
    #expect(!FullAccessHelper.voidsFull(event("shell", "edit")))
    #expect(FullAccessHelper.safe("run/../x y") == "runxy")
}

@Test @MainActor
func theVMRunsEndStopsItsHostCommands() async {
    let link = FakeLink()
    let full = helper(.on, link: link)
    link.holding = true
    let running = Task { await full.run(runId: "vm-9", argv: ["sleep", "60"], asRoot: false, cwd: nil, stdin: Data()) }
    for _ in 0..<200 where link.requests.isEmpty { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
    await full.stop(vmRunId: "vm-9")
    #expect(link.stops.count == 1 && link.stops[0].hasPrefix("vm-9-"))
    _ = await running.value
    await full.stop(vmRunId: "vm-9")
    #expect(link.stops.count == 1)  // nothing left for it
}
#endif
