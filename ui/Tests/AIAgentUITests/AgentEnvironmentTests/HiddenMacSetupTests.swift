#if os(macOS)
import AgentVM
import Foundation
import Testing
@testable import AIAgentApp

/// A machine for the setup flow: records starts, stops and the lane check.
private final class SetupMachine: HiddenMacMachine, @unchecked Sendable {
    let lock = NSLock()
    var starts = 0
    var stops = 0
    var checks: [Data] = []
    var checkError: Error?

    func start() async throws { lock.withLock { starts += 1 } }
    func setShares(_ shares: [MacMachine.Share]) async {}
    func connectLanes(secret: Data, timeout: Double) async throws {
        lock.withLock { checks.append(secret) }
        if let checkError { throw checkError }
    }
    var idleLanes: [Int] { [0, 1] }
    func run(_ command: String, lane: Int, cwd: String, env: [String: String], timeout: Double, runId: String,
             onOutput: (@Sendable (LaneStream, Data) -> Void)?) async throws -> CommandResult {
        CommandResult(exitCode: 0, output: "", seconds: 0)
    }
    func signal(lane: Int, _ sig: LaneSignal) {}
    func sweep() async throws {}
    func stop() async { lock.withLock { stops += 1 } }
}

@MainActor
@Suite(.serialized)
final class HiddenMacSetupTests {
    private let base: URL
    private let folder: MacMachine.Folder
    private let agent: URL
    private let machine = SetupMachine()
    private var booted: [[MacMachine.Share]] = []

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("hm-setup-\(UUID().uuidString)")
        folder = MacMachine.Folder(base.appendingPathComponent("base"))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data().write(to: folder.installedMarker)
        agent = base.appendingPathComponent("agentd-mac")
        try Data("agent".utf8).write(to: agent)
        chmod(agent.path, 0o755)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private func setup(agentBinary: URL? = nil, hiddenMac: HiddenMac? = nil,
                       developer: (share: MacMachine.Share, developerDir: String)? = nil) -> (HiddenMacSetup, HiddenMac) {
        let mac = hiddenMac ?? HiddenMac(folder: folder, developer: developer) { [machine] _, _ in machine }
        let flow = HiddenMacSetup(hiddenMac: mac, agentBinary: agentBinary ?? agent) { [machine] _, shares in
            self.booted.append(shares)
            return machine
        }
        return (flow, mac)
    }

    @Test func beginningWritesTheKitAndBootsWithOnlyTheKitShared() async throws {
        let (flow, mac) = setup()
        await flow.begin()
        #expect(flow.phase == .waitingForOwner(note: nil))
        #expect(mac.state == .settingUp)
        #expect(booted == [[MacMachine.Share(name: "aiagent-setup", hostURL: folder.setupKit, readOnly: true)]])
        let secret = try SecretFile.load(path: folder.agentSecret.path, owner: getuid())
        #expect(try SecretFile.load(path: folder.setupKit.appendingPathComponent("secret").path, owner: getuid())
                == secret)
        #expect(FileManager.default.fileExists(atPath: folder.setupKit.appendingPathComponent("install.sh").path))
        #expect(machine.starts == 1)
    }

    @Test func setupSharesTheHostsXcodeSoTheInstallerCanPrepareIt() async throws {
        let developer = try #require(MacMachine.developerShare(developerDir: "/Applications/Xcode.app/Contents/Developer"))
        let (flow, _) = setup(developer: developer)
        await flow.begin()
        #expect(booted == [[MacMachine.Share(name: "aiagent-setup", hostURL: folder.setupKit, readOnly: true),
                            developer.share]])
        let script = try String(contentsOf: folder.setupKit.appendingPathComponent("install.sh"), encoding: .utf8)
        #expect(script.contains("export DEVELOPER_DIR='/Volumes/My Shared Files/xcode/Contents/Developer'\nxcodebuild -license accept\n"))
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/bin/sh")
        check.arguments = ["-n", folder.setupKit.appendingPathComponent("install.sh").path]
        try check.run()
        check.waitUntilExit()
        #expect(check.terminationStatus == 0)
    }

    @Test func doneChecksTheAgentProvesTheSecretThenMarksItReadyAndCleansUp() async throws {
        let (flow, mac) = setup()
        await flow.begin()
        await flow.finish()
        #expect(flow.phase == .done)
        let secret = try SecretFile.load(path: folder.agentSecret.path, owner: getuid())
        #expect(machine.checks == [secret])
        #expect(folder.isAgentReady)
        #expect(!FileManager.default.fileExists(atPath: folder.setupKit.path))  // the secret's copy is gone
        #expect(machine.stops == 1)
        #expect(mac.state == .ready)
    }

    @Test func anAgentThatIsntAnsweringYetKeepsTheMachineForAnotherTry() async throws {
        let (flow, _) = setup()
        await flow.begin()
        machine.checkError = MacMachine.MacVMError.failed("lane 0: not listening")
        await flow.finish()
        #expect(flow.phase == .waitingForOwner(note: HiddenMacSetup.notAnsweringNote))
        #expect(!folder.isAgentReady)
        #expect(machine.stops == 0)
        machine.checkError = nil
        await flow.finish()
        #expect(flow.phase == .done)
    }

    @Test func anAgentWithAnotherSecretIsReportedAndNeverMarkedReady() async throws {
        let (flow, _) = setup()
        await flow.begin()
        machine.checkError = AgentVMError.authenticationFailed(lane: 0, why: "authentication failed")
        await flow.finish()
        #expect(flow.phase == .waitingForOwner(note: HiddenMacSetup.wrongSecretNote))
        #expect(!folder.isAgentReady)
    }

    @Test func cancellingStopsTheMachineRemovesTheKitAndFreesIt() async throws {
        let (flow, mac) = setup()
        await flow.begin()
        await flow.cancel()
        #expect(flow.phase == .idle)
        #expect(machine.stops == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.setupKit.path))
        #expect(FileManager.default.fileExists(atPath: folder.agentSecret.path))  // kept for the next try
        #expect(mac.state == .needsSetup)
    }

    @Test func aBuildWithoutTheGuestAgentSaysSoAndTouchesNothing() async {
        let (flow, mac) = setup(agentBinary: base.appendingPathComponent("missing"))
        await flow.begin()
        #expect(flow.phase == .failed(HiddenMacSetup.missingAgentMessage))
        #expect(machine.starts == 0)
        #expect(mac.state == .needsSetup)
    }

    @Test func setupWaitsWhileACommandHasTheMachine() async throws {
        let (flow, mac) = setup()
        #expect(await mac.claimForSetup())  // someone else holds it
        await flow.begin()
        #expect(flow.phase == .failed(HiddenMacSetup.busyMessage))
        #expect(machine.starts == 0)
    }
}

/// The in-app macOS install: its phases, with the fetch, download and install steps injected.
@MainActor
@Suite(.serialized)
struct HiddenMacInstallerTests {
    @Test func theInstallGoesThroughDownloadThenInstallAndRemovesTheImage() async throws {
        let folder = MacMachine.Folder(FileManager.default.temporaryDirectory
            .appendingPathComponent("hm-install-\(UUID().uuidString)/base"))
        var seen: [HiddenMacInstaller.Phase] = []
        var removed: [URL] = []
        let installer = HiddenMacInstaller(folder: folder, steps: .init(
            latestImage: { URL(string: "https://updates.example/restore.ipsw")! },
            download: { remote, local, progress in
                #expect(remote.absoluteString == "https://updates.example/restore.ipsw")
                #expect(local == folder.url.deletingLastPathComponent().appendingPathComponent("restore.ipsw"))
                progress(0.5)
            },
            install: { image, target, progress in
                #expect(image.lastPathComponent == "restore.ipsw" && target.url == folder.url)
                progress(0.25)
            },
            remove: { removed.append($0) }))
        installer.onPhase = { seen.append($0) }
        await installer.install()
        #expect(seen == [.downloading(0), .downloading(0.5), .installing(0), .installing(0.25), .done])
        #expect(removed.map(\.lastPathComponent) == ["restore.ipsw"])
    }

    @Test func aFailedDownloadIsReportedAndNothingIsInstalled() async {
        let folder = MacMachine.Folder(URL(fileURLWithPath: "/tmp/never/base"))
        var installs = 0
        struct Offline: Error, CustomStringConvertible { var description: String { "the network is offline" } }
        let installer = HiddenMacInstaller(folder: folder, steps: .init(
            latestImage: { URL(string: "https://updates.example/r.ipsw")! },
            download: { _, _, _ in throw Offline() },
            install: { _, _, _ in installs += 1 },
            remove: { _ in }))
        await installer.install()
        #expect(installer.phase == .failed("The download didn't finish: the network is offline"))
        #expect(installs == 0)
    }
}
#endif

#if os(macOS)
@Test @MainActor
func theInstallRowSaysWhatHappensAtEachStep() {
    #expect(AgentEnvironmentModel.installText(.idle) == "Install downloads macOS (about 15 GB) and takes about "
            + "30 minutes. Its disk grows only as needed, up to 80 GB.")
    #expect(AgentEnvironmentModel.installText(.downloading(0.4267)) == "Downloading macOS… 42%")
    #expect(AgentEnvironmentModel.installText(.installing(0.999)) == "Installing macOS… 99%")
    #expect(AgentEnvironmentModel.installText(.failed("The download didn't finish: offline"))
            == "The download didn't finish: offline")
}
#endif
