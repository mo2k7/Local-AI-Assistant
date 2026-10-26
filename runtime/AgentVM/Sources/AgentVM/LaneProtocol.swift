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
    /// mount, UTS and IPC namespaces with its own /proc (the lane primitive).
    public static func frame(_ command: String, nonce: String, isolate: Bool = true) -> String {
        let body = isolate
            ? "unshare -p -f -m -u -i --mount-proc sh -c \(shellQuote(command))"
            : "sh -c \(shellQuote(command))"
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
    public static func bootstrap(lanes: Int, nonce: String) -> String {
        var script = "printf '%s%s\\n' '__AIA_' 'BEGIN_\(nonce)'; "
            + "/bin/busybox --install -s 2>/dev/null; mkdir -p /proc /dev /tmp; "
            + "mount -t proc proc /proc 2>/dev/null; mount -t devtmpfs dev /dev 2>/dev/null; "
        for lane in 1..<max(1, lanes) {
            script += "setsid sh -c 'exec sh -i </dev/hvc\(lane) >/dev/hvc\(lane) 2>&1' & "
        }
        return script + "printf '%s%s 0\\n' '__AIA_' 'END_\(nonce)'\n"
    }

    /// A harmless framed no-op: safe to type again and again until a shell answers.
    public static func probe(nonce: String) -> String {
        "printf '%s%s\\n' '__AIA_' 'BEGIN_\(nonce)'; printf '%s%s 0\\n' '__AIA_' 'END_\(nonce)'\n"
    }
}
