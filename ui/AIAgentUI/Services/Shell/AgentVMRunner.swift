#if os(macOS)
import AgentVM
import Darwin
import Foundation

/// Runs card-free, read-only shell commands in the agent's Linux VM (agent environment,
/// "safe now"). The granted folders are mounted read-only at their own absolute paths, so
/// commands and the working directory need no translation. Commands that write the owner's
/// folders, use the network, run in the background or need macOS stay on the sandboxed host
/// engine; so does everything when the VM or its image is unavailable (`run` returns nil).
actor AgentVMRunner {
    static let shared = AgentVMRunner()

    struct Output: Sendable, Equatable {
        let exitCode: Int32?
        let output: String
        let timedOut: Bool
        let stopped: Bool
    }

    /// The guest image (`Image`, `agent-rootfs.cpio.gz`), built by
    /// runtime/AgentVM/scripts/build-guest-image.sh.
    static var assetDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIAgent/agentvm", isDirectory: true)
    }

    private var machine: LinuxMachine?
    private var mountedRoots: [String] = []
    private var lanesByRun: [String: Int] = [:]
    private var stoppedRuns: Set<String> = []
    private var startFailure: String?

    /// The resolved roots to mount when `cwd` lies inside one of them, else nil.
    nonisolated static func eligibleRoots(cwd: String, allowedRoots: [URL]) -> [String]? {
        let roots = Set(allowedRoots.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
            .filter { LaneProtocol.isValidMountPoint($0) }
            .sorted()
        guard roots.contains(where: { cwd == $0 || cwd.hasPrefix($0 + "/") }) else { return nil }
        return roots
    }

    /// The lane command: start in the session's cwd (the same path inside the guest).
    nonisolated static func framed(command: String, cwd: String) -> String {
        "cd " + LaneProtocol.shellQuote(cwd) + " && " + command
    }

    func run(runId: String, command: String, cwd: String, allowedRoots: [URL],
             timeout: TimeInterval) async -> Output? {
        guard startFailure == nil,
              let roots = Self.eligibleRoots(cwd: cwd, allowedRoots: allowedRoots),
              let machine = await machine(for: roots) else { return nil }
        let lane = await machine.acquireLane()
        lanesByRun[runId] = lane
        let output: Output?
        do {
            let result = try await machine.run(Self.framed(command: command, cwd: cwd), lane: lane,
                                               timeout: timeout)
            output = Output(exitCode: result.exitCode, output: result.output, timedOut: false,
                            stopped: stoppedRuns.contains(runId))
        } catch AgentVMError.timedOut {
            output = Output(exitCode: nil, output: "", timedOut: true, stopped: stoppedRuns.contains(runId))
        } catch {
            output = nil  // a read-only command; the host engine runs it instead
        }
        lanesByRun[runId] = nil
        stoppedRuns.remove(runId)
        await machine.releaseLane(lane)
        return output
    }

    /// Owner Stop: Ctrl-C to the run's lane.
    func stop(runId: String) {
        guard let lane = lanesByRun[runId], let machine else { return }
        stoppedRuns.insert(runId)
        machine.interrupt(lane: lane)
    }

    /// The running machine for exactly these roots, booting (or rebooting when idle) as needed.
    private func machine(for roots: [String]) async -> LinuxMachine? {
        if let machine, mountedRoots == roots { return machine }
        if let current = machine {
            guard lanesByRun.isEmpty else { return nil }  // busy with other folders: host engine
            await current.stop()
            machine = nil
        }
        let kernel = Self.assetDirectory.appendingPathComponent("Image")
        let rootfs = Self.assetDirectory.appendingPathComponent("agent-rootfs.cpio.gz")
        guard FileManager.default.isReadableFile(atPath: kernel.path),
              FileManager.default.isReadableFile(atPath: rootfs.path) else { return nil }
        var config = LinuxMachine.Configuration(kernel: kernel, initialRamdisk: rootfs)
        config.cpuCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount - 2, 6))
        config.memoryBytes = 2 << 30
        config.laneCount = 4
        config.mountAtHostPaths = true
        config.readOnlyShares = true
        config.laneUID = Int(getuid())
        config.sharedFolders = Dictionary(uniqueKeysWithValues: roots.enumerated().map {
            ("root\($0.offset)", URL(fileURLWithPath: $0.element))
        })
        let next = LinuxMachine(config)
        do {
            try await next.start()
        } catch {
            startFailure = String(describing: error)  // sticky: don't retry a broken setup per command
            return nil
        }
        machine = next
        mountedRoots = roots
        return next
    }
}
#endif
