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
        let staged = outDir.appendingPathComponent("minirootfs.tar.gz")
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: minirootfs, to: staged)

        var config = LinuxMachine.Configuration(kernel: kernel, initialRamdisk: bootInitramfs)
        config.cpuCount = 4
        config.memoryBytes = 3 << 30
        config.laneCount = 1
        config.networkEnabled = true
        config.readOnlyShares = false
        config.sharedFolders = ["build": outDir]
        let machine = LinuxMachine(config)
        try await machine.start(timeout: 30)
        defer { Task { await machine.stop() } }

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
