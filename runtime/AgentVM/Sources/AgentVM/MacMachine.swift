import CryptoKit
import Foundation
import Virtualization

/// The hidden macOS VM (agent environment, Phase H): Mac-only tools (Xcode, `sw_vers`,
/// macOS-only CLIs) for the agent below Full Access, away from the owner's Mac.
///
/// A machine lives in one folder: its disk, auxiliary storage, and the hardware model and
/// machine identifier it was installed with (a macOS VM must keep these to boot again).
/// `install` makes one from a restore image (IPSW); `start` boots it headless, with folders
/// shared read-only through VirtioFS (`VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag`:
/// they appear under /Volumes/My Shared Files) and a vsock device for the guest agent
/// (`agentd-mac`, one port per lane from 10100), which the one-time setup installs.
public final class MacMachine: @unchecked Sendable {
    public struct Folder: Sendable {
        public let url: URL
        public var disk: URL { url.appendingPathComponent("disk.img") }
        public var auxiliary: URL { url.appendingPathComponent("auxiliary.img") }
        public var hardwareModel: URL { url.appendingPathComponent("hardware-model.bin") }
        public var machineIdentifier: URL { url.appendingPathComponent("machine-identifier.bin") }
        /// Written last: a machine without it never finished installing.
        public var installedMarker: URL { url.appendingPathComponent("installed") }
        /// The app's copy of the guest agent's secret (0600; setup installs the other copy).
        public var agentSecret: URL { url.appendingPathComponent("agent-secret") }
        /// Written once the guest agent first proved it holds the secret: setup is done.
        public var agentReadyMarker: URL { url.appendingPathComponent("agent-ready") }
        /// What the one-time setup shares with the guest (removed once the agent answers).
        public var setupKit: URL { url.appendingPathComponent("setup-kit", isDirectory: true) }

        public init(_ url: URL) { self.url = url }

        public var isInstalled: Bool { FileManager.default.fileExists(atPath: installedMarker.path) }
        public var isAgentReady: Bool { FileManager.default.fileExists(atPath: agentReadyMarker.path) }

        /// Where the app keeps the hidden Mac.
        public static var standard: Folder {
            Folder(FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/AIAgent/macvm/base", isDirectory: true))
        }
    }

    public struct Share: Sendable, Equatable {
        public let name: String
        /// What the guest sees: the owner's folder, or an edit run's clone of it.
        public let hostURL: URL
        public let readOnly: Bool
        /// The owner's folder this share stands for (paths in it map into the share).
        public let path: String

        public init(name: String, hostURL: URL, readOnly: Bool, path: String? = nil) {
            self.name = name
            self.hostURL = hostURL
            self.readOnly = readOnly
            self.path = path ?? hostURL.path
        }
    }

    public enum MacVMError: Error, CustomStringConvertible {
        case unsupported(String), notInstalled, damaged(String), failed(String)

        public var description: String {
            switch self {
            case .unsupported(let why): return "this Mac can't run that macOS: \(why)"
            case .notInstalled: return "the hidden Mac isn't installed"
            case .damaged(let why): return "the hidden Mac's files are damaged: \(why)"
            case .failed(let why): return "the hidden Mac failed: \(why)"
            }
        }
    }

    /// The vsock port of the guest agent's lane 0 (lane n listens on agentPort + n).
    public static let agentPort: UInt32 = 10_100
    /// Lanes the guest agent serves (process groups as the guest user).
    public static let lanes = 2
    /// At most two macOS VMs may run at once (Apple's licence).
    public static let maxRunning = 2
    /// Where the guest sees the shared folders (the automount tag's mount point).
    public static let guestSharesRoot = "/Volumes/My Shared Files"

    public let folder: Folder
    public let cpuCount: Int
    public let memoryBytes: UInt64
    private let queue: DispatchQueue
    private var vm: VZVirtualMachine?
    private let lock = NSLock()
    private var currentShares: [Share]
    private var openLanes: [Int: VsockLane] = [:]

    /// `queue`: the VM's queue; a VM shown in a `VZVirtualMachineView` must use `.main`.
    public init(folder: Folder, cpuCount: Int = 4, memoryBytes: UInt64 = 8 << 30, shares: [Share] = [],
                queue: DispatchQueue? = nil) {
        self.folder = folder
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        currentShares = shares
        self.queue = queue ?? DispatchQueue(label: "agentvm.mac")
    }

    public var shares: [Share] {
        lock.lock(); defer { lock.unlock() }
        return currentShares
    }

    // MARK: Install

    /// Installs macOS from `ipsw` into `folder` (tens of minutes). `progress` gets 0...1.
    public static func install(ipsw: URL, into folder: Folder, diskBytes: UInt64 = 80 << 30,
                               cpuCount: Int = 4, memoryBytes: UInt64 = 8 << 30,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        let image = try await VZMacOSRestoreImage.image(from: ipsw)
        guard let requirements = image.mostFeaturefulSupportedConfiguration else {
            throw MacVMError.unsupported("no supported configuration in \(ipsw.lastPathComponent)")
        }
        guard requirements.hardwareModel.isSupported else {
            throw MacVMError.unsupported("hardware model")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: folder.url, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: folder.installedMarker)
        try requirements.hardwareModel.dataRepresentation.write(to: folder.hardwareModel, options: .atomic)
        try VZMacMachineIdentifier().dataRepresentation.write(to: folder.machineIdentifier, options: .atomic)
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: folder.auxiliary, hardwareModel: requirements.hardwareModel,
                                      options: [.allowOverwrite])
        try createSparseDisk(at: folder.disk, bytes: diskBytes)
        let machine = MacMachine(folder: folder,
                                 cpuCount: max(cpuCount, requirements.minimumSupportedCPUCount),
                                 memoryBytes: max(memoryBytes, requirements.minimumSupportedMemorySize))
        let config = try machine.makeConfiguration()
        try await machine.runInstaller(config: config, image: ipsw, progress: progress)
        try Data().write(to: folder.installedMarker, options: .atomic)
    }

    static func createSparseDisk(at url: URL, bytes: UInt64) throws {
        let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw MacVMError.failed("couldn't create the disk") }
        defer { close(fd) }
        guard ftruncate(fd, off_t(bytes)) == 0 else { throw MacVMError.failed("couldn't size the disk") }
    }

    private func runInstaller(config: VZVirtualMachineConfiguration, image: URL,
                              progress: @escaping @Sendable (Double) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                let machine = VZVirtualMachine(configuration: config, queue: queue)
                let installer = VZMacOSInstaller(virtualMachine: machine, restoringFromImageAt: image)
                let observation = installer.progress.observe(\.fractionCompleted, options: [.new]) { p, _ in
                    progress(p.fractionCompleted)
                }
                installer.install { result in
                    observation.invalidate()
                    cont.resume(with: result)
                }
            }
        }
    }

    // MARK: Configuration

    func makeConfiguration() throws -> VZVirtualMachineConfiguration {
        let platform = VZMacPlatformConfiguration()
        guard let modelData = try? Data(contentsOf: folder.hardwareModel),
              let model = VZMacHardwareModel(dataRepresentation: modelData) else {
            throw MacVMError.damaged("hardware model")
        }
        guard model.isSupported else { throw MacVMError.unsupported("this Mac can't run that hardware model") }
        guard let idData = try? Data(contentsOf: folder.machineIdentifier),
              let identifier = VZMacMachineIdentifier(dataRepresentation: idData) else {
            throw MacVMError.damaged("machine identifier")
        }
        platform.hardwareModel = model
        platform.machineIdentifier = identifier
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: folder.auxiliary)

        let config = VZVirtualMachineConfiguration()
        config.platform = platform
        config.bootLoader = VZMacOSBootLoader()
        config.cpuCount = max(VZVirtualMachineConfiguration.minimumAllowedCPUCount,
                              min(cpuCount, VZVirtualMachineConfiguration.maximumAllowedCPUCount))
        config.memorySize = max(VZVirtualMachineConfiguration.minimumAllowedMemorySize,
                                min(memoryBytes, VZVirtualMachineConfiguration.maximumAllowedMemorySize))
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1920, heightInPixels: 1200,
                                                               pixelsPerInch: 80)]
        config.graphicsDevices = [graphics]
        let disk = try VZDiskImageStorageDeviceAttachment(url: folder.disk, readOnly: false)
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        config.keyboards = [VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        // Always present, so the folders can change while the machine runs (`setShares`).
        let fs = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
        fs.share = Self.directoryShare(shares)
        config.directorySharingDevices = [fs]
        try config.validate()
        return config
    }

    private static func directoryShare(_ shares: [Share]) -> VZMultipleDirectoryShare {
        var directories: [String: VZSharedDirectory] = [:]
        for share in shares {
            directories[share.name] = VZSharedDirectory(url: share.hostURL, readOnly: share.readOnly)
        }
        return VZMultipleDirectoryShare(directories: directories)
    }

    /// One share per folder: its edit run's writable clone (`clones[folder]`) when it has
    /// one, else the folder itself, read-only. A name is the folder's name (made safe) and a
    /// short hash of what is shared, so names never collide and never change while other
    /// calls run ("site-1a2b3c4d", "site-edit-5e6f7a8b").
    public static func shares(forRoots roots: [String], clones: [String: String] = [:]) -> [Share] {
        var seen: Set<String> = []
        return roots.compactMap { root in
            let clone = clones[root]
            let source = clone ?? root
            let digest = SHA256.hash(data: Data(source.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
            let base = URL(fileURLWithPath: root).lastPathComponent
            var safe = String(base.unicodeScalars.map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar)
                    ? Character(scalar) : "-"
            }.prefix(48))
            if safe.isEmpty || safe.hasPrefix(".") { safe = "folder" + safe }
            let name = "\(safe)-\(clone == nil ? "" : "edit-")\(digest)"
            guard seen.insert(name).inserted else { return nil }  // the same folder twice
            return Share(name: name, hostURL: URL(fileURLWithPath: source), readOnly: clone == nil, path: root)
        }
    }

    /// The owner's granted folders as read-only shares.
    public static func readOnlyShares(forRoots roots: [String]) -> [Share] { shares(forRoots: roots) }

    /// The share name of the host's developer tools in the guest.
    public static let developerShareName = "xcode"

    /// The host's Xcode (or Command Line Tools), shared read-only so the hidden Mac needs no
    /// copy of its own, and where its developer folder appears in the guest (DEVELOPER_DIR).
    /// Only a toolchain: an app's Contents/Developer (the whole app is shared) or the
    /// Command Line Tools folder; nothing else, and never a path with `..`.
    public static func developerShare(developerDir: String) -> (share: Share, developerDir: String)? {
        guard developerDir.hasPrefix("/"), !developerDir.split(separator: "/").contains("..") else { return nil }
        let path = URL(fileURLWithPath: developerDir).standardizedFileURL.path
        let root = "\(guestSharesRoot)/\(developerShareName)"
        if path == "/Library/Developer/CommandLineTools" {
            return (Share(name: developerShareName, hostURL: URL(fileURLWithPath: path), readOnly: true), root)
        }
        guard path.hasSuffix(".app/Contents/Developer") else { return nil }
        let app = String(path.dropLast("/Contents/Developer".count))
        guard app.count > ".app".count + 1 else { return nil }
        return (Share(name: developerShareName, hostURL: URL(fileURLWithPath: app), readOnly: true),
                root + "/Contents/Developer")
    }

    /// Where a host path appears in the guest: inside a share, under /Volumes/My Shared
    /// Files/<name>; nil when no share holds it.
    public static func guestPath(forHostPath path: String, shares: [Share]) -> String? {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        for share in shares {
            let root = URL(fileURLWithPath: share.path).standardizedFileURL.path
            if target == root { return "\(guestSharesRoot)/\(share.name)" }
            if target.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                return "\(guestSharesRoot)/\(share.name)/" + target.dropFirst(root.count).drop(while: { $0 == "/" })
            }
        }
        return nil
    }

    // MARK: Run

    public func start() async throws {
        guard folder.isInstalled else { throw MacVMError.notInstalled }
        let config = try makeConfiguration()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                let machine = VZVirtualMachine(configuration: config, queue: queue)
                vm = machine
                machine.start { cont.resume(with: $0) }
            }
        }
    }

    public var state: VZVirtualMachine.State? {
        if queue === DispatchQueue.main, Thread.isMainThread { return vm?.state }
        return queue.sync { vm?.state }
    }

    /// The running machine, for a `VZVirtualMachineView` (only on a machine made with `.main`).
    @MainActor
    public var virtualMachine: VZVirtualMachine? { queue === DispatchQueue.main ? vm : nil }

    /// Replaces the shared folders while the machine runs (and for its next start).
    public func setShares(_ shares: [Share]) async {
        lock.withLock { currentShares = shares }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if let device = vm?.directorySharingDevices.first as? VZVirtioFileSystemDevice {
                    device.share = Self.directoryShare(shares)
                }
                cont.resume()
            }
        }
    }

    /// A stream to the guest agent's lane 0 (fails until `agentd-mac` is installed and listening).
    public func connectAgent() async throws -> VZVirtioSocketConnection {
        try await connect(port: Self.agentPort)
    }

    private func connect(port: UInt32) async throws -> VZVirtioSocketConnection {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                guard let device = vm?.socketDevices.first as? VZVirtioSocketDevice else {
                    return cont.resume(throwing: MacVMError.failed("not running"))
                }
                device.connect(toPort: port) { cont.resume(with: $0) }
            }
        }
    }

    /// Connects and authenticates every lane, retrying while the guest boots (the agent
    /// starts with it). An agent that answers but fails the handshake is never retried.
    public func connectLanes(secret: Data, timeout: Double) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        for index in 0..<Self.lanes {
            let existing = lock.withLock { openLanes[index] }
            if let existing, !existing.isClosed { continue }
            let lane = try await openLane(index, secret: secret, deadline: deadline)
            lock.withLock { openLanes[index] = lane }
        }
    }

    private func openLane(_ index: Int, secret: Data, deadline: Date) async throws -> VsockLane {
        var lastError: Error = MacVMError.failed("the guest agent never listened")
        while Date() < deadline {
            do {
                let connection = try await connect(port: Self.agentPort + UInt32(index))
                let lane = VsockLane(index: index, connection: connection)
                try await Task.detached {
                    try lane.authenticate(secret: secret, timeout: max(1, deadline.timeIntervalSinceNow))
                }.value
                lane.startReading()
                return lane
            } catch let error as AgentVMError {
                throw error  // reached an agent but it refused us: never retry blindly
            } catch {
                lastError = error  // not listening yet
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        throw MacVMError.failed("lane \(index): \(lastError)")
    }

    /// Runs `command` (`/bin/sh -c` as the guest user) on `lane`.
    public func run(_ command: String, lane: Int, cwd: String, env: [String: String] = [:], timeout: Double,
                    runId: String = UUID().uuidString.lowercased(),
                    onOutput: (@Sendable (LaneStream, Data) -> Void)? = nil) async throws -> CommandResult {
        let target = lock.withLock { openLanes[lane] }
        guard let target, !target.isClosed else { throw AgentVMError.laneClosed(lane: lane) }
        return try await target.run(command, cwd: cwd, env: env, user: .lane, timeout: timeout, tickets: [],
                                    runId: runId, onOutput: onOutput)
    }

    /// Ends every process of the guest user (no lane may be running a command): before the
    /// machine shows other folders, nothing an earlier call left behind can reach them.
    public func sweep() async throws {
        let lane = lock.withLock { openLanes.values.filter { !$0.isClosed }.min { $0.index < $1.index } }
        guard let lane else { throw AgentVMError.laneClosed(lane: 0) }
        try await lane.sweep(timeout: 30)
    }

    public func signal(lane: Int, _ sig: LaneSignal) {
        lock.lock()
        let target = openLanes[lane]
        lock.unlock()
        target?.signal(sig)
    }

    /// The lanes free to take a command now.
    public var idleLanes: [Int] {
        lock.lock(); defer { lock.unlock() }
        return openLanes.filter { !$0.value.isClosed && !$0.value.isBusy }.map(\.key).sorted()
    }

    /// Suspends to `file` (resumed with `restore`), for the idle timeout.
    public func save(to file: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let vm else { return cont.resume(throwing: MacVMError.failed("not running")) }
                vm.pause { paused in
                    if case .failure(let error) = paused { return cont.resume(throwing: error) }
                    vm.saveMachineStateTo(url: file) { error in
                        if let error { cont.resume(throwing: error) } else { cont.resume() }
                    }
                }
            }
        }
    }

    public func stop() async {
        let lanes = lock.withLock {
            defer { openLanes.removeAll() }
            return Array(openLanes.values)
        }
        for lane in lanes { lane.close() }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard let vm, vm.canStop else { return cont.resume() }
                vm.stop { _ in cont.resume() }
                self.vm = nil
            }
        }
    }
}
