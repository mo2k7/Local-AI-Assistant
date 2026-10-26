import Darwin
import Foundation

/// The result of one command run in a lane.
public struct CommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let output: String
    public let seconds: Double
}

/// How a command travels over a lane's console and how its result is found again.
///
/// The console echoes what we type, so the markers are printed with `printf` from two
/// pieces: the echoed input contains `'__AIA_' 'END_<nonce>'`, never the joined marker.
/// The nonce is fresh per command, so stale or forged output can't end another command.
public enum LaneProtocol {
    public static func newNonce() -> String {
        (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Single-quote `text` for a POSIX shell.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The line typed into the lane's shell. `isolate` runs the command in fresh PID,
    /// mount, UTS and IPC namespaces with its own /proc and a private /tmp (the lane
    /// primitive), as the unprivileged `lane` user: it can't open the root-only consoles,
    /// so it can't read another lane's input or learn a nonce. `privileged` keeps guest
    /// root for package installs, which the scheduler's environment lock serializes.
    public static func frame(_ command: String, nonce: String, isolate: Bool = true,
                             privileged: Bool = false) -> String {
        let body: String
        if !isolate {
            body = "sh -c \(shellQuote(command))"
        } else if privileged {
            body = "unshare -p -f -m -u -i --mount-proc sh -c \(shellQuote(command))"
        } else {
            // $0 carries the command, so it is quoted exactly once.
            let drop = "mount -t tmpfs -o mode=1777,size=512m lanetmp /tmp && "
                + "exec su -s /bin/sh lane -c \"$0\""
            body = "unshare -p -f -m -u -i --mount-proc sh -c \(shellQuote(drop)) "
                + shellQuote(command)
        }
        return "printf '%s%s\\n' '__AIA_' 'BEGIN_\(nonce)'; \(body) </dev/null 2>&1; "
            + "printf '%s%s %d\\n' '__AIA_' 'END_\(nonce)' $?\n"
    }

    /// The command's output and exit status once the end marker has arrived, else nil.
    public static func parse(_ buffer: String, nonce: String) -> (output: String, exitCode: Int32)? {
        let text = buffer.replacingOccurrences(of: "\r", with: "")
        let begin = "__AIA_BEGIN_\(nonce)\n", end = "__AIA_END_\(nonce) "
        guard let b = text.range(of: begin),
              let e = text.range(of: end, range: b.upperBound..<text.endIndex),
              let lineEnd = text[e.upperBound...].firstIndex(of: "\n"),
              let code = Int32(text[e.upperBound..<lineEnd].trimmingCharacters(in: .whitespaces))
        else { return nil }
        return (String(text[b.upperBound..<e.lowerBound]), code)
    }

    /// Guest setup typed into lane 0 once: tools, /proc, /dev, then a shell on every
    /// other console port so each lane runs commands independently and in parallel.
    /// `shares` maps a share tag to where it is mounted in the guest (an absolute path).
    /// `laneUID` is the unprivileged lane user's uid (the host owner's, so mounted files
    /// read as their own; never 0).
    public static func bootstrap(lanes: Int, nonce: String, shares: [String: String] = [:],
                                 readOnlyShares: Bool = true, network: Bool = false,
                                 laneUID: Int = 1000) -> String {
        let uid = laneUID > 0 ? laneUID : 1000
        var script = "printf '%s%s\\n' '__AIA_' 'BEGIN_\(nonce)'; "
            + "/bin/busybox --install -s 2>/dev/null; mkdir -p /proc /dev /tmp /sys; "
            + "mount -t proc proc /proc 2>/dev/null; mount -t devtmpfs dev /dev 2>/dev/null; "
            + "mount -t sysfs sys /sys 2>/dev/null; modprobe virtiofs 2>/dev/null; "
            + "modprobe overlay 2>/dev/null; "
            // Unprivileged lane user; consoles readable and writable by root only.
            + "grep -q '^lane:' /etc/passwd || { echo 'lane:x:\(uid):\(uid):lane:/tmp:/bin/sh' >> /etc/passwd; "
            + "echo 'lane:x:\(uid):' >> /etc/group; }; chmod 600 /dev/hvc* 2>/dev/null; "
            // The initramfs ships its directories root-only; lanes need to run programs.
            + "chmod 755 / /bin /sbin /usr /usr/bin /usr/sbin /lib /etc 2>/dev/null; "
            + "chmod 1777 /tmp; mkdir -p /mac; chmod 755 /mac; "
        // Granted folders appear at /mac/<tag>. Tags are validated by isValidShareTag.
        for (tag, path) in shares.sorted(by: { $0.key < $1.key })
        where isValidShareTag(tag) && isValidMountPoint(path) {
            let point = shellQuote(path)
            script += "mkdir -p \(point); mount -t virtiofs \(readOnlyShares ? "-o ro " : "")"
                + "\(tag) \(point); "
        }
        if network {
            script += "modprobe virtio_net 2>/dev/null; ip link set lo up; ip link set eth0 up; "
                + "udhcpc -i eth0 -q -n -t 10 >/dev/null 2>&1; "
        }
        for lane in 1..<max(1, lanes) {
            script += "setsid sh -c 'exec sh -i </dev/hvc\(lane) >/dev/hvc\(lane) 2>&1' & "
        }
        return script + "printf '%s%s 0\\n' '__AIA_' 'END_\(nonce)'\n"
    }

    /// Share tags become guest paths and mount arguments: letters, digits, '-' and '_' only.
    public static func isValidShareTag(_ tag: String) -> Bool {
        !tag.isEmpty && tag.count <= 36 && tag.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// An absolute guest path without control characters, never the guest's own system
    /// folders (a share must not hide /bin, /etc, /dev, /proc, …).
    public static func isValidMountPoint(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1, !path.contains("/../"), !path.hasSuffix("/.."),
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        let top = path.split(separator: "/").first.map(String.init) ?? ""
        return !["bin", "sbin", "etc", "dev", "proc", "sys", "lib", "usr", "tmp", "root", "var", "run"].contains(top)
    }

    /// The real path (symlinks resolved, like the kernel sees it). Unlike Foundation's
    /// `resolvingSymlinksInPath`, it never strips a leading /private.
    public static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A harmless framed no-op: safe to type again and again until a shell answers.
    public static func probe(nonce: String) -> String {
        "printf '%s%s\\n' '__AIA_' 'BEGIN_\(nonce)'; printf '%s%s 0\\n' '__AIA_' 'END_\(nonce)'\n"
    }
}
