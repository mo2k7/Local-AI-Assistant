#if os(macOS)
import AgentVM
import Foundation
import Testing
@testable import AIAgentApp

/// A machine that records what the hidden Mac asked of it.
private final class FakeMachine: HiddenMacMachine, @unchecked Sendable {
    let lock = NSLock()
    var starts = 0
    var stops = 0
    var shares: [[MacMachine.Share]] = []
    var secrets: [Data] = []
    var runs: [(command: String, lane: Int, cwd: String, timeout: Double, runId: String, env: [String: String])] = []
    var failStart: Error?
    var runResult: (stdout: String, stderr: String, code: Int32) = ("", "", 0)
    var runDelay: UInt64 = 0
    var runError: Error?
    var lanes = [0, 1]
    var signals: [(lane: Int, sig: LaneSignal)] = []
    /// What happened, in order: "shares:<names>", "start:<run>", "end:<run>".
    var events: [String] = []

    func start() async throws {
        lock.withLock { starts += 1 }
        if let failStart { throw failStart }
    }

    func setShares(_ value: [MacMachine.Share]) async {
        lock.withLock {
            shares.append(value)
            events.append("shares:" + value.map(\.name).joined(separator: ","))
        }
    }

    func connectLanes(secret: Data, timeout: Double) async throws { lock.withLock { secrets.append(secret) } }

    var idleLanes: [Int] { lock.withLock { lanes } }

    func run(_ command: String, lane: Int, cwd: String, env: [String: String], timeout: Double, runId: String,
             onOutput: (@Sendable (LaneStream, Data) -> Void)?) async throws -> CommandResult {
        lock.withLock {
            runs.append((command, lane, cwd, timeout, runId, env))
            events.append("start:" + runId)
        }
        defer { lock.withLock { events.append("end:" + runId) } }
        if runDelay > 0 { try await Task.sleep(nanoseconds: runDelay) }
        if let runError { throw runError }
        onOutput?(.stdout, Data(runResult.stdout.utf8))
        onOutput?(.stderr, Data(runResult.stderr.utf8))
        return CommandResult(exitCode: runResult.code, output: runResult.stdout + runResult.stderr, seconds: 0.1)
    }

    func signal(lane: Int, _ sig: LaneSignal) { lock.withLock { signals.append((lane, sig)) } }

    var sweepError: Error?
    var sweepDelay: UInt64 = 0
    func sweep() async throws {
        lock.withLock { events.append("sweep") }
        if sweepDelay > 0 { try await Task.sleep(nanoseconds: sweepDelay) }
        if let sweepError { throw sweepError }
    }

    func stop() async { lock.withLock { stops += 1 } }
}

@MainActor
@Suite(.serialized)
final class HiddenMacTests {
    private let base: URL
    private let folder: MacMachine.Folder
    private let machine = FakeMachine()
    private var made: [[MacMachine.Share]] = []

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-mac-\(UUID().uuidString)")
        folder = MacMachine.Folder(base)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private func installed(ready: Bool = true) throws -> Data {
        try Data().write(to: folder.installedMarker)
        let secret = try SecretFile.loadOrCreate(path: folder.agentSecret.path)
        if ready { try Data().write(to: folder.agentReadyMarker) }
        return secret
    }

    private func hiddenMac(idle: Double = 60,
                           developer: (share: MacMachine.Share, developerDir: String)? = nil) -> HiddenMac {
        HiddenMac(folder: folder, idleSeconds: idle, developer: developer) { [machine] _, shares in
            self.made.append(shares)
            return machine
        }
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func aMachineThatIsntInstalledRefusesWithTheWayToInstallIt() async {
        let reply = await hiddenMac().run(runId: "r1", argv: ["sw_vers"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr) == "mac: the hidden Mac isn't installed yet (Settings › Agent Environment › Hidden Mac)\n")
        #expect(machine.starts == 0)
    }

    @Test func anInstalledMachineWithoutItsSetupRefuses() async throws {
        _ = try installed(ready: false)
        let reply = await hiddenMac().run(runId: "r1", argv: ["sw_vers"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr).contains("one-time setup"))
        #expect(machine.starts == 0)
    }

    @Test func aCommandRunsInTheGuestWithItsFolderSharedReadOnly() async throws {
        let secret = try installed()
        machine.runResult = ("Xcode 26.1\n", "warning\n", 0)
        let mac = hiddenMac()
        let reply = await mac.run(runId: "run-7", argv: ["xcodebuild", "-version"], cwd: "/Users/o/Projects/site/src",
                                  stdin: Data(), roots: ["/Users/o/Projects/site"])
        #expect(reply == BridgeReply(stdout: Data("Xcode 26.1\n".utf8), stderr: Data("warning\n".utf8), code: 0))
        let shares = MacMachine.readOnlyShares(forRoots: ["/Users/o/Projects/site"])
        #expect(made == [shares])
        #expect(shares[0].readOnly && shares[0].hostURL.path == "/Users/o/Projects/site")
        #expect(machine.starts == 1)
        #expect(machine.secrets == [secret])
        let run = try #require(machine.runs.first)
        #expect(run.command == "exec 'xcodebuild' '-version'")
        #expect(run.cwd == "/Volumes/My Shared Files/\(shares[0].name)/src")
        #expect(run.timeout == HiddenMac.commandTimeout)
        #expect(run.runId == "run-7")
        #expect(mac.state == .running)
    }

    @Test func aFolderOutsideTheSharesStartsInTheGuestUsersHome() async throws {
        _ = try installed()
        _ = await hiddenMac().run(runId: "r1", argv: ["pwd"], cwd: "/Users/o/Elsewhere", stdin: Data(),
                                  roots: ["/Users/o/Projects/site"])
        #expect(machine.runs.first?.cwd == "/Users/aiagent")
    }

    @Test func argumentsAreQuotedSoNothingIsReinterpreted() {
        #expect(HiddenMac.command(argv: ["echo", "it's", "$HOME", "a b;rm -rf /"], stdin: Data())
                == #"exec 'echo' 'it'\''s' '$HOME' 'a b;rm -rf /'"#)
    }

    @Test func stdinReachesTheCommandThroughAPipe() async throws {
        _ = try installed()
        _ = await hiddenMac().run(runId: "r1", argv: ["wc", "-c"], cwd: nil, stdin: Data("hello".utf8), roots: [])
        #expect(machine.runs.first?.command == "printf '%s' 'aGVsbG8=' | /usr/bin/base64 -D | 'wc' '-c'")
    }

    @Test func tooMuchStdinIsRefusedBeforeTheMachineStarts() async throws {
        _ = try installed()
        let reply = await hiddenMac().run(runId: "r1", argv: ["cat"], cwd: nil,
                                          stdin: Data(count: HiddenMac.maxStdin + 1), roots: [])
        #expect(reply.code == 1)
        #expect(text(reply.stderr) == "mac: the hidden Mac takes at most 128 KB on stdin\n")
        #expect(machine.starts == 0)
    }

    @Test func theMachineBootsOnceAndTwoCommandsUseTwoLanes() async throws {
        _ = try installed()
        machine.runDelay = 150_000_000
        let mac = hiddenMac()
        async let first = mac.run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        async let second = mac.run(runId: "b", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        _ = await (first, second)
        #expect(machine.starts == 1)
        #expect(Set(machine.runs.map(\.lane)) == [0, 1])
    }

    @Test func aFailedBootStopsTheMachineAndTheNextCommandTriesAgain() async throws {
        _ = try installed()
        machine.failStart = MacMachine.MacVMError.failed("no memory")
        let mac = hiddenMac()
        let reply = await mac.run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr) == "mac: the hidden Mac didn't start: the hidden Mac failed: no memory\n")
        #expect(machine.stops == 1)
        machine.failStart = nil
        let again = await mac.run(runId: "b", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(again.code == 0)
        #expect(machine.starts == 2)
    }

    @Test func aLaneThatFailsMidRunIsReportedNotHidden() async throws {
        _ = try installed()
        machine.runError = AgentVMError.laneClosed(lane: 0)
        let reply = await hiddenMac().run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr) == "mac: the hidden Mac couldn't run it: Lane 0's connection to the agent closed.\n")
    }

    @Test func anUnreadableSecretRefusesWithoutBooting() async throws {
        _ = try installed()
        chmod(folder.agentSecret.path, 0o644)
        let reply = await hiddenMac().run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr).hasPrefix("mac: the hidden Mac's secret can't be used: "))
        #expect(machine.starts == 0)
    }

    @Test func itStopsAfterBeingIdle() async throws {
        _ = try installed()
        let mac = hiddenMac(idle: 0.1)
        _ = await mac.run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(mac.state == .running)
        #expect(machine.stops == 0)  // not before the idle time
        let deadline = Date().addingTimeInterval(5)
        while (machine.stops == 0 || mac.state != .ready), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(machine.stops == 1)
        #expect(mac.state == .ready)
    }

    @Test func nothingRunsWhileTheOneTimeSetupHasTheMachine() async throws {
        _ = try installed()
        let mac = hiddenMac()
        #expect(await mac.claimForSetup())
        let reply = await mac.run(runId: "a", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(reply.code == 127)
        #expect(text(reply.stderr) == "mac: the hidden Mac is being set up; try again when it's done\n")
        mac.releaseFromSetup()
        #expect(await mac.run(runId: "b", argv: ["true"], cwd: nil, stdin: Data(), roots: []).code == 0)
    }

    @Test func stoppingTheVMCommandKillsItsHiddenMacCommand() async throws {
        _ = try installed()
        machine.runDelay = 300_000_000
        let mac = hiddenMac()
        async let reply = mac.run(runId: "vm-run-1", argv: ["sleep", "100"], cwd: nil, stdin: Data(), roots: [])
        let deadline = Date().addingTimeInterval(5)
        while !machine.events.contains("start:vm-run-1"), Date() < deadline {  // the command is running
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await mac.stop(vmRunId: "vm-run-2")  // another run: untouched
        #expect(machine.signals.isEmpty)
        await mac.stop(vmRunId: "vm-run-1")
        _ = await reply
        #expect(machine.signals.count == 1 && machine.signals[0].lane == 0 && machine.signals[0].sig == .kill)
        await mac.stop(vmRunId: "vm-run-1")  // ended: nothing more to stop
        #expect(machine.signals.count == 1)
    }

    @Test func callsWithOtherFoldersWaitAndNothingCarriesOver() async throws {
        _ = try installed()
        machine.runDelay = 200_000_000
        let mac = hiddenMac()
        let a = MacMachine.readOnlyShares(forRoots: ["/r/a"])
        let b = MacMachine.readOnlyShares(forRoots: ["/r/b"])
        async let first = mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/a"])
        try await Task.sleep(nanoseconds: 50_000_000)
        async let second = mac.run(runId: "B", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/b"])
        let (ra, rb) = await (first, second)
        #expect(ra.code == 0 && rb.code == 0)
        #expect(made == [a])
        // B's folders replace A's only after A ends and what A left behind is gone.
        #expect(machine.events == ["start:A", "end:A", "sweep", "shares:" + b[0].name, "start:B", "end:B"])
    }

    @Test func oneRunsWritableCloneIsNeverSharedWithAnotherRun() async throws {
        _ = try installed()
        machine.runDelay = 200_000_000
        let mac = hiddenMac()
        let clone = ["/r/site": "/caches/workspaces/req-A/0"]
        async let edit = mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/site"],
                                 clones: clone)
        try await Task.sleep(nanoseconds: 50_000_000)
        async let sameRun = mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/site"],
                                    clones: clone)
        async let otherRun = mac.run(runId: "B", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/site"],
                                     clones: clone)
        _ = await (edit, sameRun, otherRun)
        let writable = MacMachine.shares(forRoots: ["/r/site"], clones: clone)
        #expect(made == [writable] && !writable[0].readOnly)
        // A's two calls overlap; B waits until neither holds the machine.
        let order = machine.events
        let lastA = try #require(order.lastIndex(of: "end:A"))
        let startB = try #require(order.firstIndex(of: "start:B"))
        #expect(order.prefix(2) == ["start:A", "start:A"])
        #expect(startB > lastA)
        #expect(order[lastA..<startB].contains("sweep"))  // nothing of A's reaches B's clone
    }

    @Test func aWritableCloneIsUnmountedOnceItsLastCallEnds() async throws {
        _ = try installed()
        let mac = hiddenMac()
        let reply = await mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/site"],
                                  clones: ["/r/site": "/caches/workspaces/req-A/0"])
        #expect(reply.code == 0)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(machine.events == ["start:A", "end:A", "sweep", "shares:"])
    }

    /// Regression: unmounting a clone awaited its sweep while a new call showed its own
    /// folders, then unmounted those too, mid-run.
    @Test func unmountingAClonesNeverTakesAwayTheNextCallsFolders() async throws {
        _ = try installed()
        machine.sweepDelay = 300_000_000
        let mac = hiddenMac()
        _ = await mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/site"],
                          clones: ["/r/site": "/caches/workspaces/req-A/0"])
        try await Task.sleep(nanoseconds: 50_000_000)  // A's unmount is sweeping now
        let reply = await mac.run(runId: "B", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/b"])
        #expect(reply.code == 0)
        let b = MacMachine.readOnlyShares(forRoots: ["/r/b"])[0].name
        #expect(machine.events == ["start:A", "end:A", "sweep", "shares:", "shares:" + b, "start:B", "end:B"])
    }

    @Test func aWaitingCallWhoseRunEndsIsRefusedAndNeverMounts() async throws {
        _ = try installed()
        machine.runDelay = 300_000_000
        let mac = hiddenMac()
        async let other = mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/a"])
        try await Task.sleep(nanoseconds: 50_000_000)
        async let edit = mac.run(runId: "B", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/b"],
                                 clones: ["/r/b": "/caches/workspaces/req-B/0"])
        try await Task.sleep(nanoseconds: 50_000_000)
        await mac.stop(vmRunId: "B")
        let (ra, rb) = await (other, edit)
        #expect(ra.code == 0)
        #expect(text(rb.stderr) == "mac: the command this call belongs to has ended\n")
        let cloneShare = MacMachine.shares(forRoots: ["/r/b"], clones: ["/r/b": "/caches/workspaces/req-B/0"])[0]
        #expect(!machine.events.contains { $0.contains(cloneShare.name) })
        #expect(!machine.events.contains("start:B"))
    }

    @Test func aCallForARunThatAlreadyEndedIsRefused() async throws {
        _ = try installed()
        let mac = hiddenMac()
        await mac.stop(vmRunId: "C")
        let reply = await mac.run(runId: "C", argv: ["true"], cwd: nil, stdin: Data(), roots: [])
        #expect(text(reply.stderr) == "mac: the command this call belongs to has ended\n")
        #expect(machine.starts == 0)
    }

    @Test func whenTheGuestCantBeClearedItStartsOverInstead() async throws {
        _ = try installed()
        machine.sweepError = AgentVMError.agentRefused(code: "unsupported", message: "not root")
        let mac = hiddenMac()
        _ = await mac.run(runId: "A", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/a"])
        let reply = await mac.run(runId: "B", argv: ["true"], cwd: nil, stdin: Data(), roots: ["/r/b"])
        #expect(reply.code == 0)
        #expect(machine.stops == 1 && machine.starts == 2)  // a fresh boot has nothing left behind
        #expect(made == [MacMachine.readOnlyShares(forRoots: ["/r/a"]), MacMachine.readOnlyShares(forRoots: ["/r/b"])])
    }

    @Test func everyCallSeesTheHostsXcodeAndUsesIt() async throws {
        _ = try installed()
        let developer = try #require(MacMachine.developerShare(developerDir: "/Applications/Xcode.app/Contents/Developer"))
        let mac = hiddenMac(developer: developer)
        _ = await mac.run(runId: "A", argv: ["xcodebuild", "-version"], cwd: nil, stdin: Data(), roots: ["/r/site"])
        #expect(made == [[developer.share] + MacMachine.readOnlyShares(forRoots: ["/r/site"])])
        #expect(machine.runs.first?.env == ["DEVELOPER_DIR": "/Volumes/My Shared Files/xcode/Contents/Developer"])
    }

    @Test func withoutXcodeOnTheHostOnlyTheFoldersAreShared() async throws {
        _ = try installed()
        _ = await hiddenMac().run(runId: "A", argv: ["sw_vers"], cwd: nil, stdin: Data(), roots: ["/r/site"])
        #expect(made == [MacMachine.readOnlyShares(forRoots: ["/r/site"])])
        #expect(machine.runs.first?.env == [:])
    }

    @Test func theHostsDeveloperToolsAreFoundOnlyWhenTheyExist() {
        #expect(HiddenMac.developerTools(selected: "/nonexistent/Xcode.app/Contents/Developer") == nil)
        #expect(HiddenMac.developerTools(selected: "/etc") == nil)
        #expect(HiddenMac.developerTools(selected: nil) == nil)
    }

    @Test func theStateFollowsTheFolder() throws {
        let mac = hiddenMac()
        #expect(mac.state == .notInstalled)
        _ = try installed(ready: false)
        mac.refresh()
        #expect(mac.state == .needsSetup)
        try Data().write(to: folder.agentReadyMarker)
        mac.refresh()
        #expect(mac.state == .ready)
    }
}
#endif
