#if os(macOS)
import AgentVM
import AppKit
import Foundation
import Observation
import SwiftUI
import Virtualization

/// The hidden Mac's one-time setup (agent environment H2): writes the kit, boots the hidden
/// Mac with its screen in a window and only the kit shared, and checks that the guest
/// agent the owner installed proves it holds this app's secret before calling it ready.
@MainActor
@Observable
final class HiddenMacSetup {
    enum Phase: Equatable {
        case idle, starting
        case waitingForOwner(note: String?)
        case checking, done
        case failed(String)
    }

    static let missingAgentMessage = "This build of the app doesn't include the hidden Mac's guest agent."
    static let busyMessage = "The hidden Mac is running a command; try again in a moment."
    static let notAnsweringNote = "The hidden Mac's agent isn't answering yet. Check that the command ended with "
        + "\u{201C}The hidden Mac is set up.\u{201D}, then click Done again."
    static let wrongSecretNote = "An agent answered but doesn't hold this app's secret. Run the command again, "
        + "then click Done."

    private(set) var phase: Phase = .idle
    /// The running machine (a `MacMachine` on the main queue in the app), for the window.
    private(set) var machine: (any HiddenMacMachine)?
    let hiddenMac: HiddenMac
    private let agentBinary: URL?
    private let makeMachine: @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine

    init(hiddenMac: HiddenMac = .shared,
         agentBinary: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agentd-mac"),
         makeMachine: @escaping @MainActor (MacMachine.Folder, [MacMachine.Share]) -> any HiddenMacMachine = {
             MacMachine(folder: $0, cpuCount: 4, memoryBytes: 8 << 30, shares: $1, queue: .main)
         }) {
        self.hiddenMac = hiddenMac
        self.agentBinary = agentBinary
        self.makeMachine = makeMachine
    }

    var folder: MacMachine.Folder { hiddenMac.folder }

    /// The VM for the window's screen.
    var display: VZVirtualMachine? { (machine as? MacMachine)?.virtualMachine }

    func begin() async {
        switch phase {
        case .idle, .done, .failed: break
        default: return
        }
        guard let agentBinary, FileManager.default.isExecutableFile(atPath: agentBinary.path) else {
            phase = .failed(Self.missingAgentMessage)
            return
        }
        guard await hiddenMac.claimForSetup() else {
            phase = .failed(Self.busyMessage)
            return
        }
        phase = .starting
        do {
            let secret = try SecretFile.loadOrCreate(path: folder.agentSecret.path)
            let developer = hiddenMac.developer
            try MacSetupKit.write(to: folder.setupKit, agentBinary: agentBinary, secret: secret,
                                  developerDir: developer?.developerDir)
            let kit = MacMachine.Share(name: MacSetupKit.shareName, hostURL: folder.setupKit, readOnly: true)
            // The host's Xcode too, so the installer can accept its licence once.
            let started = makeMachine(folder, [kit] + (developer.map { [$0.share] } ?? []))
            try await started.start()
            machine = started
            phase = .waitingForOwner(note: nil)
        } catch {
            try? FileManager.default.removeItem(at: folder.setupKit)
            hiddenMac.releaseFromSetup()
            phase = .failed("The hidden Mac didn't start: \(error)")
        }
    }

    /// The owner says the command ran: the agent must answer and prove the secret.
    func finish() async {
        guard case .waitingForOwner = phase, let machine else { return }
        phase = .checking
        do {
            let secret = try SecretFile.load(path: folder.agentSecret.path, owner: getuid())
            try await machine.connectLanes(secret: secret, timeout: 20)
        } catch let error as AgentVMError {
            if case .authenticationFailed = error {
                phase = .waitingForOwner(note: Self.wrongSecretNote)
            } else {
                phase = .waitingForOwner(note: Self.notAnsweringNote)
            }
            return
        } catch {
            phase = .waitingForOwner(note: Self.notAnsweringNote)
            return
        }
        do {
            try Data().write(to: folder.agentReadyMarker, options: .atomic)
        } catch {
            phase = .failed("The hidden Mac is set up, but the app couldn't record it: \(error)")
            return
        }
        await close()
        phase = .done
    }

    func cancel() async {
        await close()
        phase = .idle
    }

    private func close() async {
        if let machine { await machine.stop() }
        machine = nil
        try? FileManager.default.removeItem(at: folder.setupKit)  // with the secret's copy
        hiddenMac.releaseFromSetup()
    }
}

/// Installs macOS into the hidden Mac from the app: the latest restore image this Mac
/// supports, downloaded next to the machine and removed once installed.
@MainActor
@Observable
final class HiddenMacInstaller {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case installing(Double)
        case done
        case failed(String)
    }

    struct Steps {
        var latestImage: @MainActor () async throws -> URL
        var download: @MainActor (_ remote: URL, _ local: URL,
                                  _ progress: @escaping @MainActor (Double) -> Void) async throws -> Void
        var install: @MainActor (_ image: URL, _ folder: MacMachine.Folder,
                                 _ progress: @escaping @MainActor (Double) -> Void) async throws -> Void
        var remove: @MainActor (URL) -> Void
    }

    private(set) var phase: Phase = .idle {
        didSet { onPhase?(phase) }
    }
    var onPhase: ((Phase) -> Void)?
    let folder: MacMachine.Folder
    private let steps: Steps

    init(folder: MacMachine.Folder = .standard, steps: Steps = .live) {
        self.folder = folder
        self.steps = steps
    }

    var isWorking: Bool {
        switch phase {
        case .downloading, .installing: return true
        default: return false
        }
    }

    func install() async {
        guard !isWorking else { return }
        let image = folder.url.deletingLastPathComponent().appendingPathComponent("restore.ipsw")
        phase = .downloading(0)
        do {
            let remote = try await steps.latestImage()
            try await steps.download(remote, image) { [weak self] fraction in self?.phase = .downloading(fraction) }
        } catch {
            phase = .failed("The download didn't finish: \(error)")
            return
        }
        phase = .installing(0)
        do {
            try await steps.install(image, folder) { [weak self] fraction in self?.phase = .installing(fraction) }
        } catch {
            phase = .failed("macOS didn't install: \(error)")
            return
        }
        steps.remove(image)
        phase = .done
    }
}

extension HiddenMacInstaller.Steps {
    static var live: Self {
        Self(
            latestImage: {
                try await withCheckedThrowingContinuation { continuation in
                    VZMacOSRestoreImage.fetchLatestSupported { result in
                        continuation.resume(with: result.map(\.url))
                    }
                }
            },
            download: { remote, local, progress in
                try FileManager.default.createDirectory(at: local.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let downloader = Downloader(progress: progress)
                try await downloader.fetch(remote, to: local)
            },
            install: { image, folder, progress in
                try await MacMachine.install(ipsw: image, into: folder) { fraction in
                    Task { @MainActor in progress(fraction) }
                }
            },
            remove: { try? FileManager.default.removeItem(at: $0) })
    }
}

/// One large download with progress (the restore image is about 15 GB).
private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @MainActor (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL?
    private var lastReported = -1.0

    init(progress: @escaping @MainActor (Double) -> Void) { self.progress = progress }

    func fetch(_ remote: URL, to local: URL) async throws {
        destination = local
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            session.downloadTask(with: remote).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        guard fraction - lastReported >= 0.005 else { return }
        lastReported = fraction
        let report = progress
        Task { @MainActor in report(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume()
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

// MARK: - The setup window

/// The hidden Mac's screen beside the three steps (Cancel / Done, equal weight).
struct HiddenMacSetupView: View {
    @Bindable var setup: HiddenMacSetup
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black)
                if let vm = setup.display {
                    VirtualMachineScreen(machine: vm)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(minWidth: 640, minHeight: 400)
            VStack(alignment: .leading, spacing: 14) {
                Text("Set Up the Hidden Mac")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                step(1, "Finish this Mac's Setup Assistant. It has no internet: continue without it. Any "
                     + "account works; it stays inside the hidden Mac.")
                step(2, "Open Terminal in it and type:")
                Text(MacSetupKit.guestInstallCommand)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.fg1)
                    .textSelection(.enabled)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.cardBackground))
                step(3, "When it says \u{201C}The hidden Mac is set up.\u{201D}, click Done.")
                Text("The agent's Mac commands then run there as a standard user, never as an administrator, "
                     + "and see your folders read-only.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.fg2)
                status
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button("Cancel") { close() }  // the window's delegate cancels the setup
                    .keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity)
                    Button("Done") {
                        Task {
                            await setup.finish()
                            if setup.phase == .done { close() }
                        }
                    }
                    .disabled(!canFinish)
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 280)
        }
        .padding(18)
        .task { await setup.begin() }
    }

    private var canFinish: Bool {
        if case .waitingForOwner = setup.phase { return true }
        return false
    }

    @ViewBuilder private var status: some View {
        switch setup.phase {
        case .starting:
            Label("Starting the hidden Mac…", systemImage: "hourglass").font(.system(size: 12))
        case .checking:
            Label("Checking its agent…", systemImage: "hourglass").font(.system(size: 12))
        case .waitingForOwner(let note?):
            Text(note).font(.system(size: 12)).foregroundStyle(Theme.warning)
        case .failed(let why):
            Text(why).font(.system(size: 12)).foregroundStyle(Theme.warning)
        default:
            EmptyView()
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.fg2)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.fg1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `VZVirtualMachineView` for SwiftUI.
private struct VirtualMachineScreen: NSViewRepresentable {
    let machine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = true
        view.virtualMachine = machine
        return view
    }

    func updateNSView(_ view: VZVirtualMachineView, context: Context) {
        if view.virtualMachine !== machine { view.virtualMachine = machine }
    }
}

/// Opens (or brings back) the setup window. Closing it any way before Done cancels the
/// setup (the machine stops and the kit, with its copy of the secret, is removed).
@MainActor
enum HiddenMacSetupWindow {
    private static var window: NSWindow?
    private static var closer: Closer?

    static func show(onClose: @escaping @MainActor () -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let setup = HiddenMacSetup()
        let host = NSHostingController(rootView: HiddenMacSetupView(setup: setup) { window?.close() })
        let created = NSWindow(contentViewController: host)
        created.title = "Hidden Mac Setup"
        created.styleMask = [.titled, .closable, .resizable]
        created.isReleasedWhenClosed = false
        created.setContentSize(NSSize(width: 1000, height: 640))
        created.center()
        let delegate = Closer(setup: setup) {
            window = nil
            closer = nil
            onClose()
        }
        created.delegate = delegate
        closer = delegate
        window = created
        created.makeKeyAndOrderFront(nil)
    }

    private final class Closer: NSObject, NSWindowDelegate {
        let setup: HiddenMacSetup
        let closed: @MainActor () -> Void

        init(setup: HiddenMacSetup, closed: @escaping @MainActor () -> Void) {
            self.setup = setup
            self.closed = closed
        }

        func windowWillClose(_ notification: Notification) {
            let setup = setup
            let closed = closed
            Task { @MainActor in
                if setup.phase != .done { await setup.cancel() }
                closed()
            }
        }
    }
}
#endif
