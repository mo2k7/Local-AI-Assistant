import Foundation
import Virtualization

/// The hidden macOS VM (agent environment, Phase H): Mac-only tools (Xcode, `sw_vers`,
/// macOS-only CLIs) for the agent below Full Access, away from the owner's Mac.
///
/// A machine lives in one folder: its disk, auxiliary storage, and the hardware model and
/// machine identifier it was installed with (a macOS VM must keep these to boot again).
/// `install` makes one from a restore image (IPSW); `start` boots it headless, with folders
/// shared through VirtioFS (`VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag`:
/// they appear under /Volumes/My Shared Files) and a vsock device for the guest agent.
public final class MacMachine: @unchecked Sendable {
    public struct Folder: Sendable {
        public let url: URL
        public var disk: URL { url.appendingPathComponent("disk.img") }
        public var auxiliary: URL { url.appendingPathComponent("auxiliary.img") }
        public var hardwareModel: URL { url.appendingPathComponent("hardware-model.bin") }
        public var machineIdentifier: URL { url.appendingPathComponent("machine-identifier.bin") }
        /// Written last: a machine without it never finished installing.
        public var installedMarker: URL { url.appendingPathComponent("installed") }

        public init(_ url: URL) { self.url = url }

        public var isInstalled: Bool { FileManager.default.fileExists(atPath: installedMarker.path) }
    }

    public struct Share: Sendable {
        public let name: String
        public let hostURL: URL
        public let readOnly: Bool

        public init(name: String, hostURL: URL, readOnly: Bool) {
            self.name = name
            self.hostURL = hostURL
            self.readOnly = readOnly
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

    /// The vsock port the guest agent (AgentdMac) listens on.
    public static let agentPort: UInt32 = 10_100
    /// At most two macOS VMs may run at once (Apple's licence).
    public static let maxRunning = 2

    public let folder: Folder
    public let cpuCount: Int
    public let memoryBytes: UInt64
    public let shares: [Share]
    private let queue = DispatchQueue(label: "agentvm.mac")
    private var vm: VZVirtualMachine?

    public init(folder: Folder, cpuCount: Int = 4, memoryBytes: UInt64 = 8 << 30, shares: [Share] = []) {
        self.folder = folder
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.shares = shares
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
        if !shares.isEmpty {
            var directories: [String: VZSharedDirectory] = [:]
            for share in shares {
                directories[share.name] = VZSharedDirectory(url: share.hostURL, readOnly: share.readOnly)
            }
            let fs = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
            fs.share = VZMultipleDirectoryShare(directories: directories)
            config.directorySharingDevices = [fs]
        }
        try config.validate()
        return config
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
        queue.sync { vm?.state }
    }

    /// A stream to the guest agent (fails until AgentdMac is installed and listening).
    public func connectAgent() async throws -> VZVirtioSocketConnection {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                guard let device = vm?.socketDevices.first as? VZVirtioSocketDevice else {
                    return cont.resume(throwing: MacVMError.failed("not running"))
                }
                device.connect(toPort: Self.agentPort) { cont.resume(with: $0) }
            }
        }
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
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard let vm, vm.canStop else { return cont.resume() }
                vm.stop { _ in cont.resume() }
                self.vm = nil
            }
        }
    }
}
