import Foundation
import Virtualization

public enum AgentVMError: Error, CustomStringConvertible {
    case invalidConfiguration(String)
    case startFailed(String)
    case notRunning
    case timedOut(lane: Int, seconds: Double, tail: String = "")
    case laneOutOfRange(Int)
    case laneClosed(lane: Int)
    case authenticationFailed(lane: Int, why: String)
    case agentRefused(code: String, message: String)

    public var description: String {
        switch self {
        case .invalidConfiguration(let why): return "VM configuration invalid: \(why)"
        case .startFailed(let why): return "VM failed to start: \(why)"
        case .notRunning: return "The agent's Linux machine isn't running."
        case .timedOut(let lane, let s, let tail):
            return "Lane \(lane) timed out after \(s) s." + (tail.isEmpty ? "" : " Last output: \(tail.debugDescription)")
        case .laneOutOfRange(let lane): return "No lane \(lane)."
        case .laneClosed(let lane): return "Lane \(lane)'s connection to the agent closed."
        case .authenticationFailed(let lane, let why): return "Lane \(lane) failed to authenticate: \(why)."
        case .agentRefused(let code, let message): return "The agent refused the command (\(code)): \(message)"
        }
    }
}

/// The result of one command run in a lane.
public struct CommandResult: Equatable, Sendable {
    /// The exit code, or 128 + the signal that ended the command.
    public let exitCode: Int32
    /// stdout and stderr in arrival order, decoded as UTF-8.
    public let output: String
    public let seconds: Double
    public var signal: Int32? = nil
    public var timedOut: Bool = false
    /// The raw bytes behind `output` (for one redaction pass over the exact capture).
    public var outputData: Data = Data()

    public init(exitCode: Int32, output: String, seconds: Double, signal: Int32? = nil,
                timedOut: Bool = false, outputData: Data = Data()) {
        self.exitCode = exitCode
        self.output = output
        self.seconds = seconds
        self.signal = signal
        self.timedOut = timedOut
        self.outputData = outputData
    }
}

/// The host's end of the boot console (hvc0): kernel and agent-init messages arrive here,
/// and the boot secret and guest config go out once.
final class BootConsole: @unchecked Sendable {
    let toGuest = Pipe()
    let fromGuest = Pipe()
    private let lock = NSLock()
    private var text = ""

    init() {
        fromGuest.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.lock.lock()
            self.text += String(decoding: data, as: UTF8.self)
            if self.text.count > 200_000 { self.text = String(self.text.suffix(64_000)) }
            self.lock.unlock()
        }
    }

    var log: String {
        lock.lock(); defer { lock.unlock() }
        return text
    }

    /// Waits until `marker` appears; throws as soon as agent-init reports a failure.
    func waitFor(_ marker: String, timeout: Double) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let current = log
            if current.contains(marker) { return }
            if let failed = current.range(of: "AGENT-INIT-FAILED") {
                let line = current[failed.lowerBound...].prefix { $0 != "\n" }
                throw AgentVMError.startFailed(String(line))
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw AgentVMError.startFailed("no \(marker) from the guest within \(timeout) s; console: "
                                       + String(log.suffix(600)).debugDescription)
    }

    func write(_ text: String) {
        toGuest.fileHandleForWriting.write(Data(text.utf8))
    }

    func stopReading() {
        fromGuest.fileHandleForReading.readabilityHandler = nil
    }
}

/// One serial channel to a shell in the guest (console mode: the image builder only).
/// Commands on a lane run one at a time; different lanes run at the same time.
final class LaneChannel: @unchecked Sendable {
    let toGuest = Pipe()
    let fromGuest = Pipe()
    private let lock = NSLock()
    private var buffer = ""
    private var rawTail = ""  // everything the guest printed, last 4 KB (diagnostics)
    private var waiter: (nonce: String, resume: (String, Int32) -> Void)?

    init() {
        fromGuest.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.receive(String(decoding: data, as: UTF8.self))
        }
    }

    var recentOutput: String {
        lock.lock(); defer { lock.unlock() }
        return rawTail
    }

    private func receive(_ text: String) {
        // Busybox's line editor asks the terminal where the cursor is (ESC [ 6 n) and reads
        // the next input as the answer, swallowing our probes; answer it so it goes on.
        // The query may arrive split across reads: look at the last 3 characters seen too.
        lock.lock()
        let window = String(rawTail.suffix(3)) + text
        lock.unlock()
        for _ in window.components(separatedBy: "\u{1B}[6n").dropFirst() {
            toGuest.fileHandleForWriting.write(Data("\u{1B}[1;1R".utf8))
        }
        lock.lock()
        rawTail = String((rawTail + text).suffix(4096))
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
///
/// `.agent` mode (the app): the image's agent-init takes a fresh boot secret and the guest
/// config over hvc0, then agentd serves each lane over an authenticated vsock connection.
/// `.console` mode (the image builder only): a stock initramfs with a shell on each console.
public final class LinuxMachine: @unchecked Sendable {
    public enum BootMode: Sendable { case agent, console }

    /// A host folder shared with the guest (VirtioFS) and where lanes see it.
    public struct Share: Sendable, Equatable {
        public var tag: String
        public var hostURL: URL
        public var guestPath: String
        public var readOnly: Bool

        public init(tag: String, hostURL: URL, guestPath: String, readOnly: Bool) {
            self.tag = tag
            self.hostURL = hostURL
            self.guestPath = guestPath
            self.readOnly = readOnly
        }
    }

    public struct Configuration: Sendable {
        public var kernel: URL
        public var initialRamdisk: URL
        public var bootMode: BootMode = .agent
        public var cpuCount: Int = 2
        public var memoryBytes: UInt64 = 1 << 30
        public var laneCount: Int = 4
        /// Agent mode: the shares, each at its own guest path. When empty, derived from
        /// `sharedFolders` (`mountAtHostPaths` and `readOnlyShares` apply).
        public var shares: [Share] = []
        public var sharedFolders: [String: URL] = [:]  // tag -> host folder (VirtioFS)
        public var readOnlyShares: Bool = true
        /// NAT networking. Used to build the guest image; lanes get no network by default.
        public var networkEnabled: Bool = false
        /// Mount each share at its host path (same absolute paths inside the guest), else
        /// at /mac/<tag>.
        public var mountAtHostPaths: Bool = false
        /// The unprivileged lane user's uid.
        public var laneUID: Int = 1000
        /// The app's run workspaces (APFS clones), shared read-write as `ws`: an edit run
        /// binds its clone over a granted folder's path (agentd checks both ends).
        public var workspacesFolder: URL? = nil
        /// The persistent environment disk (Phase D, /dev/vda): the overlay's upper layer, so
        /// what the agent installs survives restarts. nil: a tmpfs (nothing persists).
        public var environmentDisk: URL? = nil

        public init(kernel: URL, initialRamdisk: URL) {
            self.kernel = kernel
            self.initialRamdisk = initialRamdisk
        }

        /// The shares lanes see, validated (tags and guest paths).
        public func resolvedShares() throws -> [Share] {
            let list = shares.isEmpty
                ? sharedFolders.sorted { $0.key < $1.key }.map { tag, url in
                    Share(tag: tag, hostURL: url,
                          guestPath: mountAtHostPaths ? LaneProtocol.realPath(url.path) : "/mac/\(tag)",
                          readOnly: readOnlyShares)
                }
                : shares
            for share in list {
                guard LaneProtocol.isValidShareTag(share.tag) else {
                    throw AgentVMError.invalidConfiguration("invalid share tag \(share.tag)")
                }
                guard LaneProtocol.isValidMountPoint(share.guestPath) else {
                    throw AgentVMError.invalidConfiguration("invalid guest path \(share.guestPath)")
                }
            }
            guard Set(list.map(\.tag)).count == list.count, Set(list.map(\.guestPath)).count == list.count else {
                throw AgentVMError.invalidConfiguration("duplicate share tag or guest path")
            }
            return list
        }
    }

    public let configuration: Configuration
    public static let workspacesTag = "ws"
    private var workspaceShare: Share?
    /// Routes each lane's proxy tunnels (vsock 9000) to its run's egress proxy.
    public let egress = EgressRelay()
    /// The Mac side of the `mac` bridge (vsock 9100): set `bridge.setHandler`.
    public let bridge = BridgeRelay()
    private var bridgeListener: VZVirtioSocketListener?
    /// The Mac ports runs opened with `mac port N` (vsock 9200), each closed with its run.
    public let services = ServiceRelay()
    private var serviceListener: VZVirtioSocketListener?
    private var socketListener: VZVirtioSocketListener?
    private var vm: VZVirtualMachine?
    private var consoleLanes: [LaneChannel] = []
    private var lanes: [VsockLane] = []
    private var bootConsole: BootConsole?
    private let queue = DispatchQueue(label: "agentvm.machine")
    private let pool = LanePool()
    private var timeoutForPhases: Double = 20
    public private(set) var bootSeconds: Double = 0
    /// Seconds from start until agent-init asked for the boot data (agent mode).
    public private(set) var readySeconds: Double = 0
    /// Boot phases and when each ended, in seconds from start (diagnostics).
    public private(set) var bootPhases: [(String, Double)] = []
    private let phaseLock = NSLock()

    func phase(_ name: String, since started: Date) {
        phaseLock.lock()
        bootPhases.append((name, Date().timeIntervalSince(started)))
        phaseLock.unlock()
    }

    public init(_ configuration: Configuration) {
        self.configuration = configuration
    }

    public var laneCount: Int { configuration.bootMode == .agent ? lanes.count : consoleLanes.count }

    /// What the kernel, agent-init and agentd printed on the boot console (diagnostics).
    public var bootLog: String { bootConsole?.log ?? "" }

    func makeConfiguration(shares: [Share]) throws -> VZVirtualMachineConfiguration {
        let boot = VZLinuxBootLoader(kernelURL: configuration.kernel)
        boot.initialRamdiskURL = configuration.initialRamdisk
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
        switch configuration.bootMode {
        case .console:
            boot.commandLine = "console=hvc0 rdinit=/bin/sh quiet"
            consoleLanes = (0..<max(1, configuration.laneCount)).map { _ in LaneChannel() }
            config.serialPorts = consoleLanes.map { serialPort(reading: $0.toGuest, writing: $0.fromGuest) }
        case .agent:
            boot.commandLine = "console=hvc0 rdinit=/sbin/agent-init quiet"
            let console = BootConsole()
            bootConsole = console
            config.serialPorts = [serialPort(reading: console.toGuest, writing: console.fromGuest)]
            config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        }
        if configuration.bootMode == .agent, let disk = configuration.environmentDisk {
            do {
                let attachment = try VZDiskImageStorageDeviceAttachment(
                    url: disk, readOnly: false, cachingMode: .automatic, synchronizationMode: .full)
                config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: attachment)]
            } catch {
                throw AgentVMError.invalidConfiguration("environment disk: \(error)")
            }
        }
        config.directorySharingDevices = shares.map { share in
            let device = VZVirtioFileSystemDeviceConfiguration(tag: share.tag)
            device.share = VZSingleDirectoryShare(directory: VZSharedDirectory(
                url: share.hostURL, readOnly: share.readOnly))
            return device
        }
        do { try config.validate() } catch {
            throw AgentVMError.invalidConfiguration(String(describing: error))
        }
        return config
    }

    private func serialPort(reading: Pipe, writing: Pipe) -> VZVirtioConsoleDeviceSerialPortConfiguration {
        let port = VZVirtioConsoleDeviceSerialPortConfiguration()
        port.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: reading.fileHandleForReading,
            fileHandleForWriting: writing.fileHandleForWriting)
        return port
    }

    /// Boots the VM and opens every lane. Returns once all lanes answer.
    public func start(timeout: Double = 20) async throws {
        let started = Date()
        timeoutForPhases = timeout
        let shares: [Share]
        switch configuration.bootMode {
        case .console: shares = configuration.sharedFolders.sorted { $0.key < $1.key }.map {
            Share(tag: $0.key, hostURL: $0.value, guestPath: "/mac/\($0.key)", readOnly: configuration.readOnlyShares)
        }
        case .agent:
            shares = try configuration.resolvedShares()
            if let workspaces = configuration.workspacesFolder {
                guard !shares.contains(where: { $0.tag == Self.workspacesTag }) else {
                    throw AgentVMError.invalidConfiguration("share tag \(Self.workspacesTag) is reserved")
                }
                // Never a lane mount point: only a bind source inside agentd.
                workspaceShare = Share(tag: Self.workspacesTag, hostURL: workspaces, guestPath: "/ws",
                                       readOnly: false)
            }
        }
        let config = try makeConfiguration(shares: shares + (workspaceShare.map { [$0] } ?? []))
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
        do {
            switch configuration.bootMode {
            case .console: try await openConsoleLanes(started: started, timeout: timeout)
            case .agent: try await openAgentLanes(shares: shares, started: started, timeout: timeout)
            }
        } catch {
            await stop()
            throw error
        }
        bootSeconds = Date().timeIntervalSince(started)
    }

    private func openAgentLanes(shares: [Share], started: Date, timeout: Double) async throws {
        guard let console = bootConsole else { throw AgentVMError.notRunning }
        try await console.waitFor("AGENT-INIT-READY", timeout: timeout)
        readySeconds = Date().timeIntervalSince(started)
        let secret = AgentdProtocol.randomBytes(AgentdProtocol.secretBytes)
        bridge.setSecret(secret)
        services.setSecret(secret)
        var guestConfig: [String: Any] = [
            "lanes": max(1, configuration.laneCount), "lane_uid": max(1, configuration.laneUID),
            "time": Date().timeIntervalSince1970,
            "mounts": shares.map { ["tag": $0.tag, "path": $0.guestPath, "ro": $0.readOnly] as [String: Any] },
        ]
        if workspaceShare != nil { guestConfig["workspaces_tag"] = Self.workspacesTag }
        if configuration.environmentDisk != nil { guestConfig["env_disk"] = true }
        let configLine = String(decoding: try AgentdProtocol.canonicalJSON(guestConfig), as: UTF8.self)
        console.write(AgentdProtocol.hex(secret) + "\n" + configLine + "\n")
        let deadline = started.addingTimeInterval(timeout)
        phase("boot data sent", since: started)
        // Connecting before agentd listens can hang for seconds; agentd says when it does.
        try? await console.waitFor("agentd: ready on", timeout: max(0.5, deadline.timeIntervalSinceNow))
        phase("agentd ready", since: started)
        lanes = try await withThrowingTaskGroup(of: VsockLane.self) { group in
            for index in 0..<max(1, configuration.laneCount) {
                group.addTask { try await self.openLane(index, secret: secret, deadline: deadline) }
            }
            var opened: [VsockLane] = []
            for try await lane in group { opened.append(lane) }
            return opened.sorted { $0.index < $1.index }
        }
        await pool.reset(count: lanes.count)
        try await listenForTunnels()
    }

    private func listenForTunnels() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let device = vm?.socketDevices.first as? VZVirtioSocketDevice else {
                    cont.resume(throwing: AgentVMError.notRunning)
                    return
                }
                let listener = VZVirtioSocketListener()
                listener.delegate = egress
                device.setSocketListener(listener, forPort: EgressRelay.port)
                socketListener = listener
                let bridgeSide = VZVirtioSocketListener()
                bridgeSide.delegate = bridge
                device.setSocketListener(bridgeSide, forPort: BridgeRelay.port)
                bridgeListener = bridgeSide
                let serviceSide = VZVirtioSocketListener()
                serviceSide.delegate = services
                device.setSocketListener(serviceSide, forPort: ServiceRelay.port)
                serviceListener = serviceSide
                cont.resume()
            }
        }
    }

    private func openLane(_ index: Int, secret: Data, deadline: Date) async throws -> VsockLane {
        let port = AgentdProtocol.lanePortBase + UInt32(index)
        var lastError: Error = AgentVMError.startFailed("agentd never listened on port \(port)")
        while Date() < deadline {
            do {
                let connection = try await connect(port: port)
                phase("lane \(index) connected", since: deadline.addingTimeInterval(-timeoutForPhases))
                let lane = VsockLane(index: index, connection: connection)
                try await Task.detached {
                    try lane.authenticate(secret: secret, timeout: max(1, deadline.timeIntervalSinceNow))
                }.value
                lane.startReading()
                phase("lane \(index) authenticated", since: deadline.addingTimeInterval(-timeoutForPhases))
                return lane
            } catch let error as AgentVMError {
                throw error  // reached agentd but it refused us: never retry blindly
            } catch {
                phase("lane \(index) connect failed: \(error)", since: deadline.addingTimeInterval(-timeoutForPhases))
                lastError = error  // agentd isn't listening yet
                try await Task.sleep(nanoseconds: 30_000_000)
            }
        }
        throw AgentVMError.startFailed("lane \(index): \(lastError); console: "
                                       + String(bootLog.suffix(600)).debugDescription)
    }

    private func connect(port: UInt32) async throws -> VZVirtioSocketConnection {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let device = self?.vm?.socketDevices.first as? VZVirtioSocketDevice else {
                    cont.resume(throwing: AgentVMError.notRunning)
                    return
                }
                device.connect(toPort: port) { result in cont.resume(with: result) }
            }
        }
    }

    private func openConsoleLanes(started: Date, timeout: Double) async throws {
        // Lane 0's shell appears once the kernel hands over: probe (idempotent) until it
        // answers, then bootstrap exactly once (twice would start two shells on a port).
        let probeNonce = LaneProtocol.newNonce()
        var answered = false
        while !answered, Date().timeIntervalSince(started) < timeout {
            answered = (try? await consoleLanes[0].exchange(
                LaneProtocol.probe(nonce: probeNonce), nonce: probeNonce, timeout: 0.5)) != nil
        }
        guard answered else {
            throw AgentVMError.timedOut(lane: 0, seconds: timeout,
                                        tail: String(consoleLanes[0].recentOutput.suffix(600)))
        }
        let nonce = LaneProtocol.newNonce()
        _ = try await consoleLanes[0].exchange(
            LaneProtocol.bootstrap(lanes: consoleLanes.count, nonce: nonce,
                                   shares: Dictionary(uniqueKeysWithValues: configuration.sharedFolders.keys.map {
                                       ($0, "/mac/\($0)")
                                   }),
                                   readOnlyShares: configuration.readOnlyShares,
                                   network: configuration.networkEnabled,
                                   laneUID: configuration.laneUID),
            nonce: nonce,
            timeout: max(1, timeout - Date().timeIntervalSince(started)))
        for index in 1..<consoleLanes.count {
            var ready = false
            while !ready, Date().timeIntervalSince(started) < timeout {
                ready = (try? await runConsole("true", lane: index, timeout: 0.75, isolate: false)) != nil
            }
            guard ready else { throw AgentVMError.timedOut(lane: index, seconds: timeout) }
        }
        await pool.reset(count: consoleLanes.count)
    }

    /// A free lane, waiting for one if all are busy. Pair with `releaseLane`.
    public func acquireLane() async -> Int { await pool.acquire() }
    public func releaseLane(_ lane: Int) async { await pool.release(lane) }

    /// Runs `command` in `lane` through agentd (agent mode). Output streams to `onOutput`
    /// as it arrives; a timeout returns the result with `timedOut` set.
    public func run(_ command: String, lane: Int, cwd: String = "/", env: [String: String] = [:],
                    user: LaneUser = .lane, timeout: Double = 60, tickets: [Data] = [],
                    binds: [LaneBind] = [], proxy: LaneProxy? = nil, visible: [String]? = nil,
                    runId: String = UUID().uuidString.lowercased(),
                    onOutput: (@Sendable (LaneStream, Data) -> Void)? = nil) async throws -> CommandResult {
        guard vm != nil, configuration.bootMode == .agent else { throw AgentVMError.notRunning }
        guard lanes.indices.contains(lane) else { throw AgentVMError.laneOutOfRange(lane) }
        // The lane's tunnels reach this run's proxy, and only for the length of the run.
        egress.setTarget(lane: lane, port: proxy?.hostPort)
        services.begin(runId: runId)
        defer {
            egress.setTarget(lane: lane, port: nil)
            services.close(runId: runId)  // the Mac ports it opened end with it
        }
        return try await lanes[lane].run(command, cwd: cwd, env: env, user: user, timeout: timeout,
                                         tickets: tickets, binds: binds, proxy: proxy, visible: visible,
                                         runId: runId, onOutput: onOutput)
    }

    /// The governor's share for the VM (agent environment, I3): at most `lanes` commands
    /// at once, and the balloon gives the rest of the memory back to the Mac.
    public func applyGovernor(limit: Double) async {
        guard configuration.bootMode == .agent, !lanes.isEmpty else { return }
        await pool.setLimit(GovernorMapping.lanes(limit: limit, laneCount: lanes.count))
        setMemoryTarget(GovernorMapping.memory(limit: limit, laneCount: lanes.count,
                                               configured: configuration.memoryBytes))
    }

    /// Asks the guest to give memory back (or take it again) through the balloon.
    public func setMemoryTarget(_ bytes: UInt64) {
        let configured = max(configuration.memoryBytes, VZVirtualMachineConfiguration.minimumAllowedMemorySize)
        let floor = VZVirtualMachineConfiguration.minimumAllowedMemorySize
        let target = min(configured, max(floor, bytes)) / (1 << 20) * (1 << 20)
        queue.async { [weak self] in
            guard let balloon = self?.vm?.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice
            else { return }
            balloon.targetVirtualMachineMemorySize = target
        }
    }

    /// The balloon's current target (nil when the VM isn't running).
    public func memoryTarget() async -> UInt64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                let balloon = self?.vm?.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice
                cont.resume(returning: balloon?.targetVirtualMachineMemorySize)
            }
        }
    }

    /// Flushes the guest's writes (before the host snapshots the environment disk).
    public func sync(lane: Int = 0, timeout: Double = 30) async throws {
        guard vm != nil, lanes.indices.contains(lane) else { throw AgentVMError.notRunning }
        try await lanes[lane].sync(timeout: timeout)
    }

    /// INT/TERM to the lane's running command; KILL ends its namespace (agent mode).
    public func signal(lane: Int, _ sig: LaneSignal) {
        guard lanes.indices.contains(lane) else { return }
        lanes[lane].signal(sig)
    }

    /// Ctrl-C to the lane's foreground command (owner Stop, or a timed-out command).
    public func interrupt(lane: Int) {
        if configuration.bootMode == .agent {
            signal(lane: lane, .int)
        } else if consoleLanes.indices.contains(lane) {
            consoleLanes[lane].toGuest.fileHandleForWriting.write(Data([0x03]))
        }
    }

    /// Whether every lane's connection is still open (agent mode).
    public var isHealthy: Bool { vm != nil && !lanes.isEmpty && lanes.allSatisfy { !$0.isClosed } }

    /// Runs `command` on a console lane (console mode: the image builder).
    public func runConsole(_ command: String, lane: Int, timeout: Double = 60,
                           isolate: Bool = true, privileged: Bool = false) async throws -> CommandResult {
        guard vm != nil, configuration.bootMode == .console else { throw AgentVMError.notRunning }
        guard consoleLanes.indices.contains(lane) else { throw AgentVMError.laneOutOfRange(lane) }
        let nonce = LaneProtocol.newNonce()
        let started = Date()
        do {
            let (output, code) = try await consoleLanes[lane].exchange(
                LaneProtocol.frame(command, nonce: nonce, isolate: isolate, privileged: privileged),
                nonce: nonce, timeout: timeout)
            return CommandResult(exitCode: code, output: output, seconds: Date().timeIntervalSince(started))
        } catch AgentVMError.timedOut(_, _, let tail) {
            interrupt(lane: lane)  // free the lane for the next command
            throw AgentVMError.timedOut(lane: lane, seconds: timeout, tail: tail)
        }
    }

    /// A routine stop: the guest flushes its writes (the environment disk) first, then the
    /// VM stops. Use `stop()` for the kill switch (at once, no flush).
    public func shutdown(syncTimeout: Double = 5) async {
        if configuration.bootMode == .agent, let lane = lanes.firstIndex(where: { !$0.isBusy && !$0.isClosed }) {
            try? await sync(lane: lane, timeout: syncTimeout)
        }
        await stop()
    }

    /// Stops the VM at once (the kill switch path).
    public func stop() async {
        services.closeAll()
        for lane in lanes { lane.close() }
        bootConsole?.stopReading()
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
