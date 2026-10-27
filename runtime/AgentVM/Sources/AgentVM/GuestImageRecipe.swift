import Foundation

/// How the agent's guest image is built: Alpine minirootfs + developer tools + the full
/// kernel module set (from the pinned modloop) + agentd and agent-init, packed as one
/// initramfs. The builder VM (a stock Alpine initramfs in console mode, with NAT) only ever
/// sees a fresh staging folder holding copies of the verified inputs.
public enum GuestImageRecipe {
    public static let packages = ["python3", "py3-pip", "nodejs", "npm", "git", "ripgrep", "bash",
                                  "coreutils", "findutils", "grep", "sed", "curl", "ca-certificates",
                                  "make", "file", "jq", "openssh-client", "e2fsprogs"]
    /// Files copied from runtime/AgentVM/guest into the staging folder's `guest/`.
    public static let guestFiles = ["agentd.py", "agentd_protocol.py", "agent-init", "mac"]
    /// Modules agent-init loads; each must be in the image (or built into the kernel).
    public static let requiredModules = ["virtio_rng", "virtio_balloon", "virtio_blk", "vsock", "vmw_vsock_virtio_transport",
                                         "virtiofs", "overlay", "ext4"]

    public struct Step: Sendable, Equatable {
        public let name: String
        public let command: String
        public let timeout: Double
    }

    public static func steps() -> [Step] {
        let root = "/build/root"
        let chroot = "\(root)/bin/busybox chroot \(root)"
        // Module names treat '_' and '-' alike (virtio_rng ships as virtio-rng.ko). One short
        // loop: the console line must stay well under the tty's 4 KiB line limit.
        let checks = "for m in \(requiredModules.joined(separator: " ")); do a=$(echo $m | tr _ -); "
            + "grep -qE \"/($m|$a)[.]ko\" \(root)/lib/modules/$K/modules.builtin 2>/dev/null "
            + "|| find \(root)/lib/modules/$K -name \"$m.ko*\" -o -name \"$a.ko*\" | grep -q . "
            + "|| { echo \"missing module $m\"; exit 1; }; done"
        return [
            Step(name: "network", command: "ip -4 addr show eth0 | grep -q inet && wget -q -T 15 -O /dev/null "
                 + "https://dl-cdn.alpinelinux.org/alpine/ && echo NET-OK", timeout: 60),
            Step(name: "unpack", command: "rm -rf /build && mkdir -p \(root) && tar -xzf /mac/build/minirootfs.tar.gz "
                 + "-C \(root) && cp /etc/resolv.conf \(root)/etc/resolv.conf && echo UNPACKED", timeout: 120),
            Step(name: "install", command: "mount -t proc proc \(root)/proc && \(chroot) /sbin/apk add "
                 + "--no-cache \(packages.joined(separator: " ")) && umount \(root)/proc", timeout: 900),
            // Every module of the kernel, from the pinned modloop squashfs (the stock
            // initramfs only carries a boot subset: no vsock, no ext4).
            Step(name: "modloop", command: "modprobe -q loop; modprobe -q squashfs; mkdir -p /mnt/modloop && "
                 + "mount -t squashfs -o loop,ro /mac/build/modloop-virt /mnt/modloop && K=$(uname -r) && "
                 + "test -d /mnt/modloop/modules/$K && rm -rf \(root)/lib/modules && mkdir -p \(root)/lib/modules && "
                 + "cp -a /mnt/modloop/modules/$K \(root)/lib/modules/ && umount /mnt/modloop && \(checks) && "
                 + "echo MODLOOP $(find \(root)/lib/modules/$K -name '*.ko*' | wc -l) modules", timeout: 300),
            Step(name: "agentd", command: "mkdir -p \(root)/usr/local/sbin && "
                 + "install -m 0755 -o root -g root /mac/build/guest/agentd.py \(root)/usr/local/sbin/agentd.py && "
                 + "install -m 0644 -o root -g root /mac/build/guest/agentd_protocol.py "
                 + "\(root)/usr/local/sbin/agentd_protocol.py && echo AGENTD", timeout: 60),
            // Also at /init: busybox switch_root (agent-init's stage 1) insists on it.
            Step(name: "mac", command: "install -m 0755 -o root -g root /mac/build/guest/mac "
                 + "\(root)/usr/local/bin/mac && echo MAC", timeout: 60),
            Step(name: "init", command: "install -m 0755 -o root -g root /mac/build/guest/agent-init "
                 + "\(root)/sbin/agent-init && install -m 0755 -o root -g root /mac/build/guest/agent-init "
                 + "\(root)/init && echo INIT", timeout: 60),
            Step(name: "verify", command: "\(chroot) /usr/bin/python3 -I -S -c "
                 + "'import ast,sys; [ast.parse(open(p).read(), p) for p in sys.argv[1:]]; print(\"AGENTD-PARSES\")' "
                 + "/usr/local/sbin/agentd.py /usr/local/sbin/agentd_protocol.py && "
                 + "\(chroot) sh -n /sbin/agent-init && \(chroot) sh -c 'python3 --version; node --version; "
                 + "git --version; rg --version | head -1; bash --version | head -1; mkfs.ext4 -V 2>&1 | head -1'",
                 timeout: 60),
            Step(name: "pack", command: "chmod 755 \(root) && cd \(root) && find . | \(root)/bin/busybox cpio -o -H newc "
                 + "2>/dev/null | gzip -1 > /mac/build/agent-rootfs.cpio.gz && ls -la /mac/build/agent-rootfs.cpio.gz",
                 timeout: 600),
        ]
    }

    /// The builder VM: console mode, NAT, read-write access to `staging` only.
    public static func builderConfiguration(kernel: URL, initramfs: URL, staging: URL) -> LinuxMachine.Configuration {
        var config = LinuxMachine.Configuration(kernel: kernel, initialRamdisk: initramfs)
        config.bootMode = .console
        config.cpuCount = 4
        config.memoryBytes = 3 << 30
        config.laneCount = 1
        config.networkEnabled = true
        config.readOnlyShares = false
        config.sharedFolders = ["build": staging]
        return config
    }
}
