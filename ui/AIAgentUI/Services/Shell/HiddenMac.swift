#if os(macOS)
import AgentVM
import Foundation
import Observation

/// The machine operations the hidden Mac needs (`MacMachine` in the app; a fake in tests).
protocol HiddenMacMachine: AnyObject, Sendable {
    func start() async throws
    func setShares(_ shares: [MacMachine.Share]) async
    func connectLanes(secret: Data, timeout: Double) async throws
    var idleLanes: [Int] { get }
    func run(_ command: String, lane: Int, cwd: String, env: [String: String], timeout: Double, runId: String,
             onOutput: (@Sendable (LaneStream, Data) -> Void)?) async throws -> CommandResult
    func signal(lane: Int, _ sig: LaneSignal)
    func stop() async
}

extension MacMachine: HiddenMacMachine {}

/// Runs the agent's `mac <command>` below Full Access (agent environment H3).
@MainActor
protocol HiddenMacRunning: AnyObject {
    func run(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String]) async -> BridgeReply
}

/// The hidden Mac (agent environment H2/H3): boots on the first `mac` command below Full
/// Access, sees the run's granted folders read-only (writes stay with the Linux
/// environment's clone-and-land, which has undo), runs each command as the guest user in a
/// free lane, and stops after `idleSeconds` with nothing to do.
@MainActor
@Observable
final class HiddenMac: HiddenMacRunning {
    enum State: Equatable {
        case notInstalled, needsSetup, ready, running, settingUp
    }

    static let shared = HiddenMac()
    nonisolated static let commandTimeout: Double = 120
    nonisolated static let bootTimeout: Double = 240
    nonisolated static let maxStdin = 128 * 1024
    nonisolated static let maxOutput = 4 << 20

    let folder: MacMachine.Folder
    private(set) var state: State = .notInstalled
    private let idleSeconds: Double
    private let makeMachine: @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine
    private var machine: (any HiddenMacMachine)?
    private var booting: Task<any HiddenMacMachine, Error>?
    private var shareRoots: [String] = []
    private var activeRoots: [String: [String]] = [:]
    private var reservedLanes: Set<Int> = []
    /// The lanes each VM run's `mac` calls hold now (Stop ends them with the run).
    private var lanesOfRun: [String: Set<Int>] = [:]
    private var idleStop: Task<Void, Never>?
    private var settingUp = false

    init(folder: MacMachine.Folder = .standard, idleSeconds: Double = 300,
         makeMachine: @escaping @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine = {
             MacMachine(folder: $0, shares: $1, queue: .main)
         }) {
        self.folder = folder
        self.idleSeconds = idleSeconds
        self.makeMachine = makeMachine
        refresh()
    }

    func refresh() {
        if settingUp {
            state = .settingUp
        } else if !folder.isInstalled {
            state = .notInstalled
        } else if !folder.isAgentReady {
            state = .needsSetup
        } else {
            state = machine == nil ? .ready : .running
        }
    }

    // MARK: Running a command

    func run(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String]) async -> BridgeReply {
        refresh()
        switch state {
        case .notInstalled:
            return .refused("mac: the hidden Mac isn't installed yet (Settings › Agent Environment › Hidden Mac)",
                            code: 127)
        case .needsSetup:
            return .refused("mac: the hidden Mac needs its one-time setup (Settings › Agent Environment › Hidden Mac)",
                            code: 127)
        case .settingUp:
            return .refused("mac: the hidden Mac is being set up; try again when it's done", code: 127)
        case .ready, .running:
            break
        }
        guard !argv.isEmpty else { return .refused("usage: mac <command> [args...]", code: 2) }
        guard stdin.count <= Self.maxStdin else {
            return .refused("mac: the hidden Mac takes at most 128 KB on stdin", code: 1)
        }
        let secret: Data
        do {
            secret = try SecretFile.load(path: folder.agentSecret.path, owner: getuid())
        } catch {
            return .refused("mac: the hidden Mac's secret can't be used: \(error)", code: 127)
        }
        idleStop?.cancel()
        activeRoots[runId] = roots
        defer {
            activeRoots[runId] = nil
            scheduleIdleStop()
        }
        let shares: [MacMachine.Share]
        let ready: any HiddenMacMachine
        do {
            (ready, shares) = try await prepare(secret: secret)
        } catch {
            return .refused("mac: the hidden Mac didn't start: \(error)", code: 127)
        }
        guard let lane = await reserveLane(on: ready) else {
            return .refused("mac: the hidden Mac is busy with other commands; try again", code: 75)
        }
        lanesOfRun[runId, default: []].insert(lane)
        defer {
            reservedLanes.remove(lane)
            lanesOfRun[runId]?.remove(lane)
            if lanesOfRun[runId]?.isEmpty == true { lanesOfRun[runId] = nil }
        }
        let guestCwd = cwd.flatMap { MacMachine.guestPath(forHostPath: $0, shares: shares) }
            ?? "/Users/\(MacSetupKit.guestUser)"
        let output = Output(limit: Self.maxOutput)
        do {
            let result = try await ready.run(Self.command(argv: argv, stdin: stdin), lane: lane, cwd: guestCwd,
                                             env: [:], timeout: Self.commandTimeout, runId: runId,
                                             onOutput: { output.add($0, $1) })
            return BridgeReply(stdout: output.stdout, stderr: output.stderr, code: result.exitCode)
        } catch {
            return .refused("mac: the hidden Mac couldn't run it: \(error)", code: 127)
        }
    }

    /// The running machine with every active run's folders shared (booting it if needed).
    /// While other commands run, folders are only added, so theirs never disappear.
    private func prepare(secret: Data) async throws -> (any HiddenMacMachine, [MacMachine.Share]) {
        let wanted = Array(Set(activeRoots.values.flatMap { $0 } + (activeRoots.count > 1 ? shareRoots : []))).sorted()
        if let booting {
            let ready = try await booting.value
            return try await share(wanted, on: ready, secret: secret)
        }
        if let machine {
            return try await share(wanted, on: machine, secret: secret)
        }
        let shares = MacMachine.readOnlyShares(forRoots: wanted)
        let fresh = makeMachine(folder, shares)
        shareRoots = wanted
        let boot = Task { @MainActor in
            try await fresh.start()
            try await fresh.connectLanes(secret: secret, timeout: Self.bootTimeout)
            return fresh
        }
        booting = boot
        do {
            let ready = try await boot.value
            booting = nil
            machine = ready
            refresh()
            return (ready, shares)
        } catch {
            booting = nil
            await fresh.stop()
            throw error
        }
    }

    private func share(_ roots: [String], on ready: any HiddenMacMachine,
                       secret: Data) async throws -> (any HiddenMacMachine, [MacMachine.Share]) {
        if roots != shareRoots {
            shareRoots = roots
            await ready.setShares(MacMachine.readOnlyShares(forRoots: roots))
        }
        try await ready.connectLanes(secret: secret, timeout: 30)  // reconnects a lane that closed
        return (ready, MacMachine.readOnlyShares(forRoots: shareRoots))
    }

    private func reserveLane(on ready: any HiddenMacMachine) async -> Int? {
        for _ in 0..<600 {
            if let lane = ready.idleLanes.first(where: { !reservedLanes.contains($0) }) {
                reservedLanes.insert(lane)
                return lane
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    private func scheduleIdleStop() {
        idleStop?.cancel()
        guard activeRoots.isEmpty, machine != nil else { return }
        let delay = UInt64(idleSeconds * 1_000_000_000)
        idleStop = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.activeRoots.isEmpty else { return }
            await self.shutDown()
        }
    }

    /// The VM command ended (or was stopped): the hidden Mac commands its `mac` calls
    /// started end with it.
    func stop(vmRunId: String) async {
        guard let lanes = lanesOfRun[vmRunId], let running = machine else { return }
        for lane in lanes { running.signal(lane: lane, .kill) }
    }

    /// Stops the machine now (Settings › Stop, setup, or the idle timeout).
    func shutDown() async {
        idleStop?.cancel()
        guard let running = machine else { return }
        machine = nil
        shareRoots = []
        await running.stop()
        refresh()
    }

    // MARK: Setup

    /// The one-time setup takes the machine's disk: nothing else may run it meanwhile.
    func claimForSetup() async -> Bool {
        guard activeRoots.isEmpty, booting == nil, !settingUp else { return false }
        await shutDown()
        settingUp = true
        refresh()
        return true
    }

    func releaseFromSetup() {
        settingUp = false
        refresh()
    }

    // MARK: The command

    /// `argv` as one `/bin/sh -c` command, every word quoted; stdin (small) is piped in.
    nonisolated static func command(argv: [String], stdin: Data) -> String {
        let words = argv.map(quote).joined(separator: " ")
        guard !stdin.isEmpty else { return "exec " + words }
        return "printf '%s' '\(stdin.base64EncodedString())' | /usr/bin/base64 -D | " + words
    }

    nonisolated static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}

/// A command's stdout and stderr, each kept up to `limit` bytes.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var out = Data()
    private var err = Data()

    init(limit: Int) { self.limit = limit }

    func add(_ stream: LaneStream, _ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        if stream == .stderr {
            err.append(chunk.prefix(max(0, limit - err.count)))
        } else {
            out.append(chunk.prefix(max(0, limit - out.count)))
        }
    }

    var stdout: Data { lock.withLock { out } }
    var stderr: Data { lock.withLock { err } }
}
#endif
