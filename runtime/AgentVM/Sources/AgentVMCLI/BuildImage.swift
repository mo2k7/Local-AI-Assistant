import AgentVM
import Foundation

/// Builds the agent's guest image: Alpine minirootfs + developer tools + kernel modules,
/// packed as one initramfs. Package installs go through apk, which verifies Alpine's
/// signatures; the minirootfs tarball is checked against its published SHA-256 first.
enum GuestImageBuilder {
    static let packages = ["python3", "py3-pip", "nodejs", "npm", "git", "ripgrep", "bash",
                           "coreutils", "findutils", "grep", "sed", "curl", "ca-certificates",
                           "make", "file", "jq", "openssh-client"]

    static func build(kernel: URL, bootInitramfs: URL, minirootfs: URL, outDir: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        // The guest gets a fresh, empty staging folder, never the folder holding the
        // verified artifacts; only the packed image comes back, after checks.
        let staging = fm.temporaryDirectory.appendingPathComponent("agentvm-build-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: minirootfs, to: staging.appendingPathComponent("minirootfs.tar.gz"))

        var config = LinuxMachine.Configuration(kernel: kernel, initialRamdisk: bootInitramfs)
        config.cpuCount = 4
        config.memoryBytes = 3 << 30
        config.laneCount = 1
        config.networkEnabled = true
        config.readOnlyShares = false
        config.sharedFolders = ["build": staging]
        let machine = LinuxMachine(config)
        try await machine.start(timeout: 30)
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

        let steps: [(String, String, Double)] = [
            ("network", "ip -4 addr show eth0 | grep -q inet && wget -q -T 15 -O /dev/null "
                + "https://dl-cdn.alpinelinux.org/alpine/ && echo NET-OK", 60),
            ("unpack", "rm -rf /build && mkdir -p /build/root && tar -xzf /mac/build/minirootfs.tar.gz "
                + "-C /build/root && cp /etc/resolv.conf /build/root/etc/resolv.conf && echo UNPACKED", 120),
            ("install", "mount -t proc proc /build/root/proc && /build/root/bin/busybox chroot /build/root /sbin/apk add "
                + "--no-cache \(packages.joined(separator: " ")) && umount /build/root/proc", 900),
            ("modules", "mkdir -p /build/root/lib/modules && cp -a /lib/modules/. /build/root/lib/modules/ "
                + "&& echo MODULES", 120),
            ("versions", "/build/root/bin/busybox chroot /build/root sh -c 'python3 --version; node --version; git --version; "
                + "rg --version | head -1; bash --version | head -1'", 60),
            ("pack", "cd /build/root && find . | /build/root/bin/busybox cpio -o -H newc 2>/dev/null | gzip -1 > "
                + "/mac/build/agent-rootfs.cpio.gz && ls -la /mac/build/agent-rootfs.cpio.gz", 600),
        ]
        for (name, command, timeout) in steps {
            let started = Date()
            let result = try await machine.run(command, lane: 0, timeout: timeout,
                                               isolate: false, privileged: true)
            let tail = result.output.split(separator: "\n").suffix(6).joined(separator: "\n  ")
            print(String(format: "[%@] exit %d in %.1f s\n  %@", name, result.exitCode,
                         Date().timeIntervalSince(started), tail))
            guard result.exitCode == 0 else { throw AgentVMError.startFailed("image step \(name) failed") }
        }
    }
}
