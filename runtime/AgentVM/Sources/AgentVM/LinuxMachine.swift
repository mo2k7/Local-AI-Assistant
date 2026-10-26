import Foundation
import Virtualization

public enum AgentVMError: Error, CustomStringConvertible {
    case invalidConfiguration(String)
    case startFailed(String)
    case notRunning
    case timedOut(lane: Int, seconds: Double, tail: String = "")
    case laneOutOfRange(Int)

    public var description: String {
        switch self {
        case .invalidConfiguration(let why): return "VM configuration invalid: \(why)"
        case .startFailed(let why): return "VM failed to start: \(why)"
        case .notRunning: return "The agent's Linux machine isn't running."
        case .timedOut(let lane, let s, let tail):
            return "Lane \(lane) timed out after \(s) s." + (tail.isEmpty ? "" : " Last output: \(tail.debugDescription)")
        case .laneOutOfRange(let lane): return "No lane \(lane)."
        }
    }
}

/// One serial channel to a shell in the guest. Commands on a lane run one at a time;
/// different lanes run at the same time.
final class LaneChannel: @unchecked Sendable {
    let toGuest = Pipe()
    let fromGuest = Pipe()
    private let lock = NSLock()
    private var buffer = ""
    private var waiter: (nonce: String, resume: (String, Int32) -> Void)?

    init() {
        fromGuest.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.receive(String(decoding: data, as: UTF8.self))
        }
    }

    private func receive(_ text: String) {
        lock.lock()
        buffer += text
        var finished: ((String, Int32) -> Void, String, Int32)?
        if let waiter, let result = LaneProtocol.parse(buffer, nonce: waiter.nonce) {
            finished = (waiter.resume, result.output, result.exitCode)
            self.waiter = nil
            buffer = ""
        } else if waiter == nil, buffer.count > 1_000_000 {
            buffer.removeFirst(buffer.count - 100_000)  // idle chatter: keep the tail only
        }
        lock.unlock()
        if let (resume, output, code) = finished { resume(output, code) }
    }

    /// Types `line` and waits for the marker with `nonce`.
    func exchange(_ line: String, nonce: String, timeout: Double) async throws -> (String, Int32) {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(String, Int32), Error>) in
            var done = false
            let once = NSLock()
            let finish: (Result<(String, Int32), Error>) -> Void = { result in
                once.lock(); defer { once.unlock() }
                guard !done else { return }
                done = true
                cont.resume(with: result)
            }
            lock.lock()
            buffer = ""
            waiter = (nonce, { output, code in finish(.success((output, code))) })
            lock.unlock()
            toGuest.fileHandleForWriting.write(Data(line.utf8))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                // Only this command's own waiter: a stale timer must never clear a newer one.
                var tail = ""
                if let self {
                    self.lock.lock()
                    if self.waiter?.nonce == nonce {
                        self.waiter = nil
                        tail = String(self.buffer.suffix(400))
                    }
                    self.lock.unlock()
                }
                finish(.failure(AgentVMError.timedOut(lane: -1, seconds: timeout, tail: tail)))
            }
        }
    }
}

/// The agent's Linux machine: one VM, one kernel, `laneCount` independent lanes.
public final class LinuxMachine: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var kernel: URL
        public var initialRamdisk: URL
        public var cpuCount: Int = 2
        public var memoryBytes: UInt64 = 1 << 30
        public var laneCount: Int = 4
        public var sharedFolders: [String: URL] = [:]  // tag -> host folder (VirtioFS)
        public var readOnlyShares: Bool = true
        /// NAT networking. Used to build the guest image; lanes get no network by default.
        public var networkEnabled: Bool = false
        /// Mount each share at its host path (same absolute paths inside the guest), else
        /// at /mac/<tag>.
        public var mountAtHostPaths: Bool = false
        /// The unprivileged lane user's uid.
        public var laneUID: Int = 1000

        public init(kernel: URL, initialRamdisk: URL) {
            self.kernel = kernel
            self.initialRamdisk = initialRamdisk
        }
    }

    public let configuration: Configuration
    private var vm: VZVirtualMachine?
    private var lanes: [LaneChannel] = []
    private let queue = DispatchQueue(label: "agentvm.machine")
    private let pool = LanePool()
    public private(set) var bootSeconds: Double = 0

    public init(_ configuration: Configuration) {
        self.configuration = configuration
    }

    public var laneCount: Int { lanes.count }

    func makeConfiguration() throws -> VZVirtualMachineConfiguration {
        let boot = VZLinuxBootLoader(kernelURL: configuration.kernel)
        boot.initialRamdiskURL = configuration.initialRamdisk
        boot.commandLine = "console=hvc0 rdinit=/bin/sh quiet"
        let config = VZVirtualMachineConfiguration()
        config.bootLoader = boot
        config.cpuCount = max(1, min(configuration.cpuCount,
                                     VZVirtualMachineConfiguration.maximumAllowedCPUCount))
        config.memorySize = max(configuration.memoryBytes,
                                VZVirtualMachineConfiguration.minimumAllowedMemorySize)
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        if configuration.networkEnabled {
            let nic = VZVirtioNetworkDeviceConfiguration()
            nic.attachment = VZNATNetworkDeviceAttachment()
            config.networkDevices = [nic]
        }
        lanes = (0..<max(1, configuration.laneCount)).map { _ in LaneChannel() }
        config.serialPorts = lanes.map { lane in
            let port = VZVirtioConsoleDeviceSerialPortConfiguration()
            port.attachment = VZFileHandleSerialPortAttachment(
                fileHandleForReading: lane.toGuest.fileHandleForReading,
                fileHandleForWriting: lane.fromGuest.fileHandleForWriting)
            return port
        }
        config.directorySharingDevices = configuration.sharedFolders.sorted { $0.key < $1.key }
            .map { tag, url in
                let device = VZVirtioFileSystemDeviceConfiguration(tag: tag)
                device.share = VZSingleDirectoryShare(directory: VZSharedDirectory(
                    url: url, readOnly: configuration.readOnlyShares))
                return device
            }
        do { try config.validate() } catch {
            throw AgentVMError.invalidConfiguration(String(describing: error))
        }
        return config
    }

    /// Boots the VM and opens every lane. Returns once all lanes answer.
    public func start(timeout: Double = 20) async throws {
        let started = Date()
        let config = try makeConfiguration()
        let machine: VZVirtualMachine = queue.sync { VZVirtualMachine(configuration: config, queue: queue) }
        vm = machine
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                machine.start { result in
                    switch result {
                    case .success: cont.resume()
                    case .failure(let error):
                        cont.resume(throwing: AgentVMError.startFailed(String(describing: error)))
                    }
                }
            }
        }
        // Lane 0's shell appears once the kernel hands over: probe (idempotent) until it
        // answers, then bootstrap exactly once (twice would start two shells on a port).
        let probeNonce = LaneProtocol.newNonce()
        var answered = false
        while !answered, Date().timeIntervalSince(started) < timeout {
            answered = (try? await lanes[0].exchange(
                LaneProtocol.probe(nonce: probeNonce), nonce: probeNonce, timeout: 0.5)) != nil
        }
        guard answered else { throw AgentVMError.timedOut(lane: 0, seconds: timeout) }
        let nonce = LaneProtocol.newNonce()
        _ = try await lanes[0].exchange(
            LaneProtocol.bootstrap(lanes: lanes.count, nonce: nonce,
                                   shares: mountPoints(),
                                   readOnlyShares: configuration.readOnlyShares,
                                   network: configuration.networkEnabled,
                                   laneUID: configuration.laneUID),
            nonce: nonce,
            timeout: max(1, timeout - Date().timeIntervalSince(started)))
        for index in 1..<lanes.count {
            var ready = false
            while !ready, Date().timeIntervalSince(started) < timeout {
                ready = (try? await run("true", lane: index, timeout: 0.75, isolate: false)) != nil
            }
            guard ready else { throw AgentVMError.timedOut(lane: index, seconds: timeout) }
        }
        await pool.reset(count: lanes.count)
        bootSeconds = Date().timeIntervalSince(started)
    }

    func mountPoints() -> [String: String] {
        Dictionary(uniqueKeysWithValues: configuration.sharedFolders.map { tag, url in
            (tag, configuration.mountAtHostPaths ? url.resolvingSymlinksInPath().path : "/mac/\(tag)")
        })
    }

    /// A free lane, waiting for one if all are busy. Pair with `releaseLane`.
    public func acquireLane() async -> Int { await pool.acquire() }
    public func releaseLane(_ lane: Int) async { await pool.release(lane) }

    /// Ctrl-C to the lane's foreground command (owner Stop, or a timed-out command).
    public func interrupt(lane: Int) {
        guard lanes.indices.contains(lane) else { return }
        lanes[lane].toGuest.fileHandleForWriting.write(Data([0x03]))
    }

    /// Runs `command` in `lane` (root inside the guest, isolated namespaces by default).
    public func run(_ command: String, lane: Int, timeout: Double = 60,
                    isolate: Bool = true, privileged: Bool = false) async throws -> CommandResult {
        guard vm != nil else { throw AgentVMError.notRunning }
        guard lanes.indices.contains(lane) else { throw AgentVMError.laneOutOfRange(lane) }
        let nonce = LaneProtocol.newNonce()
        let started = Date()
        do {
            let (output, code) = try await lanes[lane].exchange(
                LaneProtocol.frame(command, nonce: nonce, isolate: isolate, privileged: privileged),
                nonce: nonce, timeout: timeout)
            return CommandResult(exitCode: code, output: output,
                                 seconds: Date().timeIntervalSince(started))
        } catch AgentVMError.timedOut(_, _, let tail) {
            interrupt(lane: lane)  // free the lane for the next command
            throw AgentVMError.timedOut(lane: lane, seconds: timeout, tail: tail)
        }
    }

    /// Stops the VM at once (the kill switch path).
    public func stop() async {
        guard let machine = vm else { return }
        vm = nil
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                if machine.canStop {
                    machine.stop { _ in cont.resume() }
                } else {
                    cont.resume()
                }
            }
        }
    }
}
