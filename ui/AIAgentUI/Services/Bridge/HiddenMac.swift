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
    /// Ends every process of the guest user (between calls; a root guest agent only).
    func sweep() async throws
    func stop() async
}

extension MacMachine: HiddenMacMachine {}

/// Runs the agent's `mac <command>` below Full Access (agent environment H3).
@MainActor
protocol HiddenMacRunning: AnyObject {
    /// `roots`: the folders this call may see; `clones`: an edit run's writable clones of
    /// some of them (folder → clone), whose changes land with the run's other edits.
    func run(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String],
             clones: [String: String]) async -> BridgeReply
}

/// The hidden Mac (agent environment H2/H3): boots on the first `mac` command below Full
/// Access and stops after `idleSeconds` with nothing to do. A call sees exactly its own
/// folders: the run's granted folders read-only, or its edit run's clones writable (they
/// land through the run's lander, with undo). Calls overlap only when they share the very
/// same folders, read-only or for the same run; any other call waits for the machine.
/// Before the machine shows other folders (or one run's clones to another run), every
/// process an earlier call left behind is ended (a sweep; else a fresh boot), and a
/// writable clone is unmounted as soon as its last call ends. A call whose VM command has
/// ended never runs.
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
    /// How long a call waits for the machine to be free of other calls' folders.
    nonisolated static let admitTimeout: Double = 150

    let folder: MacMachine.Folder
    /// The host's Xcode (or Command Line Tools), shared read-only with every call, and its
    /// developer folder in the guest; nil when this Mac has none.
    let developer: (share: MacMachine.Share, developerDir: String)?
    private(set) var state: State = .notInstalled
    private let idleSeconds: Double
    private let makeMachine: @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine
    private var machine: (any HiddenMacMachine)?
    private var booting: Task<any HiddenMacMachine, Error>?
    /// The folders the machine shares now, and the run whose writable clones they are.
    private var currentShares: [MacMachine.Share] = []
    private var currentOwner: String?
    /// A command ran since the last boot or sweep: something may be left behind.
    private var dirty = false
    /// VM commands that have ended: their waiting calls are refused (kept 10 minutes).
    private var endedRuns: [String: Date] = [:]
    /// Held while the machine's folders change (boot, show, unmount): one change at a time,
    /// so what `currentShares` says is what the machine shows.
    private var shareGateHeld = false
    /// Calls admitted to the machine: their run and folders.
    private var admitted: [UUID: (runId: String, shares: [MacMachine.Share])] = [:]
    /// Calls in flight, admitted or waiting (the idle stop waits for none).
    private var inFlight = 0
    /// Calls waiting for the machine to be free of other calls' folders.
    private(set) var waiting = 0
    private var reservedLanes: Set<Int> = []
    /// The lanes each VM run's `mac` calls hold now (Stop ends them with the run).
    private var lanesOfRun: [String: Set<Int>] = [:]
    private var idleStop: Task<Void, Never>?
    private var settingUp = false

    init(folder: MacMachine.Folder = .standard, idleSeconds: Double = 300,
         developer: (share: MacMachine.Share, developerDir: String)? = HiddenMac.developerTools(
             selected: HiddenMac.selectedDeveloperDir()),
         makeMachine: @escaping @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine = {
             MacMachine(folder: $0, shares: $1, queue: .main)
         }) {
        self.folder = folder
        self.developer = developer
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

    func run(runId: String, argv: [String], cwd: String?, stdin: Data, roots: [String],
             clones: [String: String] = [:]) async -> BridgeReply {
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
        let shares = (developer.map { [$0.share] } ?? []) + MacMachine.shares(forRoots: roots, clones: clones)
        idleStop?.cancel()
        inFlight += 1
        defer {
            inFlight -= 1
            scheduleIdleStop()
        }
        let call = UUID()
        switch await admit(call, runId: runId, shares: shares) {
        case .admitted: break
        case .ended: return Self.endedReply
        case .busy: return .refused("mac: the hidden Mac is busy with other commands; try again", code: 75)
        }
        let reply = await runAdmitted(runId: runId, argv: argv, cwd: cwd, stdin: stdin, shares: shares,
                                      secret: secret)
        admitted[call] = nil
        if shares.contains(where: { !$0.readOnly }) {
            // The last call with these clones clears the guest and unmounts them before it
            // answers: nothing it left behind writes into them after it (and so after its run's
            // changes are collected).
            await retireWritableShares()
        }
        return reply
    }

    /// One admitted call: the machine, a lane, the command.
    private func runAdmitted(runId: String, argv: [String], cwd: String?, stdin: Data,
                             shares: [MacMachine.Share], secret: Data) async -> BridgeReply {
        let ready: any HiddenMacMachine
        do {
            ready = try await prepare(secret: secret, shares: shares, runId: runId)
        } catch {
            return .refused("mac: the hidden Mac didn't start: \(error)", code: 127)
        }
        guard let lane = await reserveLane(on: ready) else {
            return .refused("mac: the hidden Mac is busy with other commands; try again", code: 75)
        }
        guard endedRuns[runId] == nil else {  // its VM command ended while this call waited
            reservedLanes.remove(lane)
            return Self.endedReply
        }
        dirty = true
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
                                             env: developer.map { ["DEVELOPER_DIR": $0.developerDir] } ?? [:],
                                             timeout: Self.commandTimeout, runId: runId,
                                             onOutput: { output.add($0, $1) })
            return BridgeReply(stdout: output.stdout, stderr: output.stderr, code: result.exitCode)
        } catch {
            return .refused("mac: the hidden Mac couldn't run it: \(error)", code: 127)
        }
    }

    private static let endedReply = BridgeReply.refused("mac: the command this call belongs to has ended")

    private enum Admission { case admitted, ended, busy }

    /// Waits until the machine can show exactly `shares`: no other call, or only calls with
    /// the very same folders, all read-only or all for this run (never another run's clone).
    private func admit(_ call: UUID, runId: String, shares: [MacMachine.Share]) async -> Admission {
        waiting += 1
        defer { waiting -= 1 }
        let deadline = Date().addingTimeInterval(Self.admitTimeout)
        let writes = shares.contains { !$0.readOnly }
        while true {
            if endedRuns[runId] != nil { return .ended }
            let others = admitted.values
            if others.allSatisfy({ $0.shares == shares && (!writes || $0.runId == runId) }) {
                admitted[call] = (runId, shares)
                return .admitted
            }
            guard Date() < deadline, !Task.isCancelled else { return .busy }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func stillRetiring(_ running: any HiddenMacMachine) -> Bool {
        machine === running && currentShares.contains(where: { !$0.readOnly })
            && !admitted.values.contains(where: { $0.shares.contains { !$0.readOnly } })
    }

    private func gated<T>(_ body: () async throws -> T) async rethrows -> T {
        while shareGateHeld { try? await Task.sleep(nanoseconds: 10_000_000) }
        shareGateHeld = true  // no suspension since the check: the main actor makes this atomic
        defer { shareGateHeld = false }
        return try await body()
    }

    /// The running machine showing exactly `shares` for `runId` (booting it if needed).
    private func prepare(secret: Data, shares: [MacMachine.Share], runId: String) async throws -> any HiddenMacMachine {
        try await gated { try await prepareGated(secret: secret, shares: shares, runId: runId) }
    }

    private func prepareGated(secret: Data, shares: [MacMachine.Share], runId: String) async throws -> any HiddenMacMachine {
        if let booting {
            let ready = try await booting.value
            return try await show(shares, for: runId, on: ready, secret: secret)
        }
        if let machine {
            return try await show(shares, for: runId, on: machine, secret: secret)
        }
        return try await boot(shares, for: runId, secret: secret)
    }

    private func boot(_ shares: [MacMachine.Share], for runId: String,
                      secret: Data) async throws -> any HiddenMacMachine {
        let fresh = makeMachine(folder, shares)
        currentShares = shares
        currentOwner = shares.contains { !$0.readOnly } ? runId : nil
        dirty = false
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
            return ready
        } catch {
            booting = nil
            currentShares = []
            currentOwner = nil
            await fresh.stop()
            throw error
        }
    }

    private func show(_ shares: [MacMachine.Share], for runId: String, on ready: any HiddenMacMachine,
                      secret: Data) async throws -> any HiddenMacMachine {
        let writes = shares.contains { !$0.readOnly }
        if shares != currentShares || (writes && currentOwner != runId) {
            // Only when no other call has the machine (`admit`): nobody's folders change mid-run.
            if dirty {
                do {
                    try await ready.sweep()
                    dirty = false
                } catch {
                    // Can't clear what earlier calls left: start over (a fresh boot has nothing).
                    await shutDown()
                    return try await boot(shares, for: runId, secret: secret)
                }
            }
            if shares != currentShares {
                currentShares = shares
                await ready.setShares(shares)
            }
            currentOwner = writes ? runId : nil
        }
        try await ready.connectLanes(secret: secret, timeout: 30)  // reconnects a lane that closed
        return ready
    }

    /// A writable clone is shown only while a call that owns it runs: once the last one
    /// ends, the guest is cleared and the clone unmounted (nothing writes after its run's
    /// changes were collected).
    private func retireWritableShares() async {
        await gated {
            // Re-checked with the gate held, and again after the sweep: nothing else may have
            // changed the machine or admitted a call that uses these clones meanwhile.
            guard let running = machine, stillRetiring(running) else { return }
            if dirty {
                do {
                    try await running.sweep()
                    dirty = false
                } catch {
                    await shutDown()
                    return
                }
            }
            guard stillRetiring(running) else { return }
            currentShares = []
            currentOwner = nil
            await running.setShares([])
        }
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
        guard inFlight == 0, machine != nil else { return }
        let delay = UInt64(idleSeconds * 1_000_000_000)
        idleStop = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.inFlight == 0 else { return }
            await self.shutDown()
        }
    }

    /// The VM command ended (or was stopped): the hidden Mac commands its `mac` calls
    /// started end with it.
    func stop(vmRunId: String) async {
        let now = Date()
        endedRuns = endedRuns.filter { now.timeIntervalSince($0.value) < 600 }
        endedRuns[vmRunId] = now
        guard let lanes = lanesOfRun[vmRunId], let running = machine else { return }
        for lane in lanes { running.signal(lane: lane, .kill) }
    }

    /// Stops the machine now (Settings › Stop, setup, or the idle timeout).
    func shutDown() async {
        idleStop?.cancel()
        guard let running = machine else { return }
        machine = nil
        currentShares = []
        currentOwner = nil
        dirty = false
        refresh()  // Ready at once: nothing runs on it from here
        await running.stop()
    }

    // MARK: Setup

    /// The one-time setup takes the machine's disk: nothing else may run it meanwhile.
    func claimForSetup() async -> Bool {
        guard inFlight == 0, booting == nil, !settingUp else { return false }
        await shutDown()
        settingUp = true
        refresh()
        return true
    }

    func releaseFromSetup() {
        settingUp = false
        refresh()
    }

    // MARK: The host's developer tools

    /// What `xcode-select -p` names on this Mac, or nil, read the way it reads it:
    /// DEVELOPER_DIR, else the /var/db/xcode_select_link symlink, else the Command Line Tools.
    /// Never by running it: this runs when `HiddenMac.shared` is made, which Settings ›
    /// Agent Environment does while SwiftUI builds the pane, and waiting for a process spins
    /// the run loop there, so SwiftUI re-entered its own update and the app aborted
    /// (AttributeGraph "value set during update", Session 2's smoke suite).
    nonisolated static func selectedDeveloperDir(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        link: String = "/var/db/xcode_select_link",
        commandLineTools: String = "/Library/Developer/CommandLineTools"
    ) -> String? {
        if let dir = environment["DEVELOPER_DIR"], dir.hasPrefix("/") { return dir }
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link), target.hasPrefix("/") {
            return target
        }
        return FileManager.default.fileExists(atPath: commandLineTools) ? commandLineTools : nil
    }

    /// The share for `selected` when it is a toolchain that exists on this Mac.
    nonisolated static func developerTools(selected: String?) -> (share: MacMachine.Share, developerDir: String)? {
        guard let selected, let tools = MacMachine.developerShare(developerDir: selected),
              FileManager.default.fileExists(atPath: tools.share.hostURL.path) else { return nil }
        return tools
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
