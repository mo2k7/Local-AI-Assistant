import AgentVM
import Foundation

/// Builds the agent's guest image (see GuestImageRecipe). Package installs go through apk,
/// which verifies Alpine's signatures; the downloads were checked against pinned SHA-256
/// values by build-guest-image.sh first.
enum GuestImageBuilder {
    static func build(kernel: URL, bootInitramfs: URL, minirootfs: URL, modloop: URL, guestDir: URL,
                      outDir: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        // The guest gets a fresh, empty staging folder, never the folder holding the
        // verified artifacts; only the packed image comes back, after checks.
        let staging = fm.temporaryDirectory.appendingPathComponent("agentvm-build-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: minirootfs, to: staging.appendingPathComponent("minirootfs.tar.gz"))
        try fm.copyItem(at: modloop, to: staging.appendingPathComponent("modloop-virt"))
        let guest = staging.appendingPathComponent("guest")
        try fm.createDirectory(at: guest, withIntermediateDirectories: false)
        for name in GuestImageRecipe.guestFiles {
            try fm.copyItem(at: guestDir.appendingPathComponent(name), to: guest.appendingPathComponent(name))
        }

        // The stock initramfs's console shell sometimes never answers the first probe; a
        // fresh boot does. Three attempts, then give up with what the console printed.
        var machine = LinuxMachine(GuestImageRecipe.builderConfiguration(
            kernel: kernel, initramfs: bootInitramfs, staging: staging))
        for attempt in 1...3 {
            do {
                try await machine.start(timeout: 30)
                break
            } catch {
                await machine.stop()
                print("[boot] attempt \(attempt) failed: \(error)")
                guard attempt < 3 else { throw error }
                machine = LinuxMachine(GuestImageRecipe.builderConfiguration(
                    kernel: kernel, initramfs: bootInitramfs, staging: staging))
            }
        }
        do {
            try await runSteps(machine)
        } catch {
            await machine.stop()
            throw error
        }
        await machine.stop()
        try copyOutImage(from: staging, to: outDir)
    }

    /// Copies the packed image out only if it is a single-link regular file (no symlink).
    static func copyOutImage(from staging: URL, to outDir: URL) throws {
        let source = staging.appendingPathComponent("agent-rootfs.cpio.gz")
        var info = stat()
        guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            throw AgentVMError.startFailed("the built image is not a regular file")
        }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw AgentVMError.startFailed("the built image could not be opened") }
        let data = FileHandle(fileDescriptor: fd, closeOnDealloc: true).readDataToEndOfFile()
        let destination = outDir.appendingPathComponent("agent-rootfs.cpio.gz")
        try? FileManager.default.removeItem(at: destination)
        try data.write(to: destination, options: .withoutOverwriting)
    }

    static func runSteps(_ machine: LinuxMachine) async throws {
        for step in GuestImageRecipe.steps() {
            let started = Date()
            let result = try await machine.runConsole(step.command, lane: 0, timeout: step.timeout,
                                                      isolate: false, privileged: true)
            let tail = result.output.split(separator: "\n").suffix(6).joined(separator: "\n  ")
            print(String(format: "[%@] exit %d in %.1f s\n  %@", step.name, result.exitCode,
                         Date().timeIntervalSince(started), tail))
            guard result.exitCode == 0 else { throw AgentVMError.startFailed("image step \(step.name) failed") }
        }
    }
}
